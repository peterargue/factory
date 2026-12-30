#!/usr/bin/env bash
# The factory's pull-request cycle as one script: gate, open a draft, mark ready,
# wait for CI, read the review verdict, merge. The skills call its subcommands
# instead of spelling out the gh steps, so the order and the guards live in one
# place and cannot drift between execute-issue and implement-feature.
#
#   pr-cycle.sh gate                                   run FACTORY.md's gate, stamp HEAD on green
#   pr-cycle.sh open  [--base B] --title T --body-file F   push, open a DRAFT PR, print its number
#   pr-cycle.sh ready <n>                              mark ready (needs a gate stamp for HEAD)
#   pr-cycle.sh ship  <n>                              ready, mark attended, then hand off to events
#   pr-cycle.sh status <n>                             one read of CI, on every wake; exit code is the verdict
#   pr-cycle.sh ship  <n> --wait                       ready, then wait (no event channel; backgrounded)
#   pr-cycle.sh wait  <n>                              block until CI settles (polls; local CLI only)
#   pr-cycle.sh handoff <n>                            stop attending; the GitHub-triggered tender takes over
#   pr-cycle.sh unready <n>                            back to draft (and out of the merge queue), to push fixes
#   pr-cycle.sh unqueue <n>                            out of the merge queue only; run it before any push to a queued PR
#   pr-cycle.sh merge <n> [--dispositioned] [--delete-branch]
#                                                      merge (or queue) once required checks are green and reviewed
#   pr-cycle.sh merge <n> --owner-approved-at <UTC time> --owner-words "<message>"
#                                                      the same for a spec PR, on the owner's explicit OK
#
# SPEC PRS. A spec PR (on specs.spec_branch, or on any branch when it adds an
# OpenSpec change and touches nothing outside openspec/) lands only on the owner's
# word. `merge` refuses one unless the caller passes the owner's own message and when
# it was sent. It then refuses if the head was pushed after that time, runs every
# usual check, and records the words, the time and the commit in a PR comment before
# it merges or queues. The script cannot tell whether the owner said it; the comment
# is there so the owner can. A relayed or paraphrased OK is not one.
#
# MERGE QUEUE. When FACTORY.md sets `ci.merge_queue: { label: <l>, pre_queue: <cmd> }`,
# `merge` runs every check it always ran, then `<cmd> <n>` (with GH_REPO set; any
# non-zero exit stops it), then adds label <l> instead of merging: Mergify tests the
# PR in a batch on the latest base and lands it. `status` on a PR the queue holds
# reports queued (exit 7), merged / merged-stale, or dequeued: <reason> (exit 1, a
# fix round like red CI). Every post-merge step waits for `merged`. Mergify puts a
# dequeued PR back by itself only after a new commit, so `merge` on a PR its queue
# dropped also asks Mergify's API to queue it again (a flaky failure: nothing to push).
# The API key never passes through here: a network secret for api.mergify.com adds
# it, or MERGIFY_API_KEY outside the cloud. `open` and
# `ready` stop refusing a branch merely behind its base and refuse only a conflict
# with it, or a review workflow that differs from the default branch's. Without the
# key (or with `none`), every subcommand behaves as it always has.
#
# WHY REST ONLY. Cloud sessions get HTTP 403 on GitHub GraphQL, and `gh pr view`,
# `gh pr checks`, `gh pr create` and `gh pr ready` are all GraphQL. Every read and
# write here is `gh api` REST, so the same script works on the Mac and in the cloud.
# The one write REST has no route for, draft <-> ready, tries `gh pr ready` first
# and falls back to the cloud proxy's `ccr/ready_for_review` / `ccr/convert_to_draft`.
#
# WHY THE HOOKS ARE CALLED BY HAND. PreToolUse hooks see only the outer command,
# `pr-cycle.sh open ...`, never the PR creation inside it. So `open` pipes the same
# payloads to deny-stale-pr.sh and deny-ai-attribution.sh itself and stops on a deny.
# The ready-gate hook (deny-unverified-ready.sh, if present) matches `pr-cycle.sh
# ready|ship` directly; `ready` also refuses on its own without a gate stamp, so the
# rule holds whichever of the two is installed.
#
# GATE STAMP. `ready` requires a green gate for exactly the tree that is pushed,
# checked rather than remembered. The stamp belongs to gate-stamp.sh, beside this
# script: `gate` calls `gate-stamp.sh --record` after a green run and `ready` calls
# `gate-stamp.sh --check`. If it is missing, both refuse. No stamp, no ready.
#
# EVENTS, NOT POLLING. A cloud session or project thread ships, subscribes to the
# PR's activity, sets one backstop reminder (BACKSTOP, below) and ends its turn;
# each CI or review event, or the reminder, wakes it, and it runs `status` once.
# Nothing sleeps. A PR nobody is attending is picked up by the
# GitHub-triggered scheduled task (skills/tend-pr) when the repo's signal workflow
# labels it. `wait` remains only for a local session with no event channel.
#
# FIX ROUNDS. `status` and `wait` record each distinct red result per PR in
# `<git-dir>/factory/pr-<n>-ci-fails` and reset on green. Up to
# PR_CYCLE_MAX_FIX_ROUNDS (default FACTORY.md ci.max_fix_rounds, else 2) failures
# exit 1: root-cause, fix, `unready`, push, `ship` again. The next failure exits 6
# and labels the PR factory:needs-human: stop and ask the user, with what failed and
# what was tried.
#
# Exit codes (every subcommand):
#   0  done / green
#   1  CI failed, or the queue dequeued the PR (or landed it without its head:
#      merged-stale); a fix round is still allowed
#   2  usage or environment problem
#   3  status could not be determined (API error) — never treat as green
#   4  timed out with checks still pending
#   5  refused: a precondition failed (no gate stamp, dirty tree, behind base or, with a
#      merge queue, conflicting with it; unreviewed, spec PR without the owner's OK, pre-queue check, hook
#      deny) — the message says what to do
#   6  CI failed and the fix-round cap is reached: ask the user
#   7  status only: CI has not settled yet; set the backstop it names, end the turn
#   8  status/wait: the PR is already merged or closed; nothing left to wait on.
#      With a merge queue, `merged:` here is the signal the post-merge steps wait for
#
# BACKSTOP. An event is not guaranteed: a green CI result can arrive with no wake at
# all (2026-12-05: platform#1545 went green at 17:42 and its thread heard nothing
# until the owner asked at 17:51). So every exit 7 prints `recheck-in: <minutes>`,
# from FACTORY.md ci.expected_minutes and how long the run has been going, and the
# caller sets ONE reminder (send_later) for then. That is a backstop, not a poll: the
# event usually wins and the reminder finds nothing to do. When every check is done
# but the workflow run has not flipped to completed yet (GitHub lags a second or two
# behind its last check), status re-reads once after PR_CYCLE_SETTLE_GRACE seconds.
#
# Tunables: PR_CYCLE_INTERVAL (wait's poll seconds, 30), PR_CYCLE_TIMEOUT (seconds, 2700),
# PR_CYCLE_MAX_FIX_ROUNDS (2), PR_CYCLE_SETTLE_GRACE (15), PR_CYCLE_EXPECTED_MINUTES
# (FACTORY.md ci.expected_minutes, else 30). PR_CYCLE_GH overrides the gh binary (tests only).

set -uo pipefail

gh_bin=${PR_CYCLE_GH:-gh}

die() {
  local code=$1; shift
  for line in "$@"; do echo "pr-cycle: $line" >&2; done
  exit "$code"
}
say() { echo "pr-cycle: $*"; }

command -v jq >/dev/null 2>&1 || die 2 "jq is not on PATH."
command -v "$gh_bin" >/dev/null 2>&1 || die 2 "gh is not on PATH."

# The repo is the caller's git toplevel, not this script's location, so the same
# script works when it ships in a plugin.
root=$(git rev-parse --show-toplevel 2>/dev/null) || die 2 "not inside a git work tree."
# Sibling scripts and hooks are this plugin's own, found beside this script.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || die 2 "cannot resolve the script's directory."
hooks_dir=$(cd "$here/../hooks" && pwd) || die 2 "cannot find the plugin's hooks beside $here."
git_dir=$(git rev-parse --absolute-git-dir) || die 2 "cannot resolve the git dir."
state_dir="$git_dir/factory"
stamp_tool="$here/gate-stamp.sh"
factory_md="$root/FACTORY.md"
[ -f "$factory_md" ] || die 2 "$factory_md is missing; the factory needs this repo's contract."

# factory_value <key> — the first `key: value` in FACTORY.md's contract, with any
# trailing `# comment` removed. Values in this file never contain ' #'.
factory_value() {
  sed -n "s/^[[:space:]]*$1:[[:space:]]*//p" "$factory_md" | head -1 | sed 's/[[:space:]]\{1,\}#.*$//; s/[[:space:]]*$//'
}

repo_slug=$(factory_value github)
default_branch=$(factory_value default_branch)
spec_prefix=$(factory_value spec_branch | sed 's/<.*//')
[ -n "$repo_slug" ] && [ -n "$default_branch" ] || die 2 "FACTORY.md has no repo.github or repo.default_branch."
max_rounds=${PR_CYCLE_MAX_FIX_ROUNDS:-$(factory_value max_fix_rounds)}
max_rounds=${max_rounds:-2}
case $max_rounds in ''|*[!0-9]*) die 2 "PR_CYCLE_MAX_FIX_ROUNDS (or FACTORY.md ci.max_fix_rounds) must be a whole number." ;; esac
expected_minutes=${PR_CYCLE_EXPECTED_MINUTES:-$(factory_value expected_minutes)}
expected_minutes=${expected_minutes:-30}
case $expected_minutes in ''|*[!0-9]*) die 2 "PR_CYCLE_EXPECTED_MINUTES (or FACTORY.md ci.expected_minutes) must be a whole number." ;; esac

api() { "$gh_bin" api "$@"; }

# ci.merge_queue — `{ label: queue, pre_queue: <command> }` on one line, or absent /
# `none` for direct merges. Commands in this file contain no `,` or `}`.
mq_raw=$(factory_value merge_queue)
mq_label='' mq_pre=''
case $mq_raw in
  ''|none) ;;
  '{'*'}')
    mq_field() { printf '%s' "$mq_raw" | sed -n "s/.*[{,][[:space:]]*$1:[[:space:]]*\([^,}]*\).*/\1/p" | sed 's/[[:space:]]*$//'; }
    mq_label=$(mq_field label); mq_pre=$(mq_field pre_queue)
    [ -n "$mq_label" ] || die 2 "FACTORY.md ci.merge_queue names no label. Write it as { label: queue, pre_queue: <command> }."
    ;;
  *) die 2 "FACTORY.md ci.merge_queue must be none or { label: <name>, pre_queue: <command> }, not '$mq_raw'." ;;
esac
queue_on() { [ -n "$mq_label" ]; }
# Mergify's check run on a PR head: name and app as seen on platform (design D5).
queue_check='Mergify Merge Queue'
queue_app=mergify
mergify_url=${PR_CYCLE_MERGIFY_API:-https://api.mergify.com/v1}
curl_bin=${PR_CYCLE_CURL:-curl}

# queue_run <sha> — the newest Mergify queue check run on a commit, or {}.
queue_run() {
  local run
  run=$(api "repos/$repo_slug/commits/$1/check-runs?per_page=100" 2>/dev/null \
        | jq -c --arg c "$queue_check" --arg a "$queue_app" \
            '[.check_runs[] | select(.name == $c and .app.slug == $a)] | max_by(.id) // empty' 2>/dev/null) \
    || return 1
  [ -n "$run" ] || run='{}'
  printf '%s' "$run"
}

need_pr() {
  case ${1-} in
    ''|*[!0-9]*) die 2 "usage: pr-cycle.sh $sub <pr-number>" ;;
  esac
}

# pr_json <n> — the pull request object over REST.
pr_json() {
  local out
  out=$(api "repos/$repo_slug/pulls/$1" 2>&1) || die 3 "cannot read PR #$1: $out"
  printf '%s' "$out" | jq -e '.number' >/dev/null 2>&1 || die 3 "unexpected response for PR #$1."
  printf '%s' "$out"
}

stamp_record() { [ -x "$stamp_tool" ] || die 2 "$stamp_tool is missing; the plugin is incomplete."; "$stamp_tool" --record --dir "$root"; }
# stamp_check — 0 when a green gate is stamped for HEAD's tree and the tree is clean.
stamp_check() { [ -x "$stamp_tool" ] || die 2 "$stamp_tool is missing; the plugin is incomplete."; "$stamp_tool" --check --dir "$root"; }

tree_clean() { [ -z "$(git -C "$root" status --porcelain 2>/dev/null)" ]; }

# --- labels ----------------------------------------------------------------
# The PR's labels are the factory's only shared state between a session and the
# GitHub-triggered tender: a session that ships a PR marks it attended, so the
# signal workflow (templates/factory-signal.yml) leaves it alone; a PR past its
# fix-round cap is marked needs-human, so nothing automatic touches it again.
# Labels are best effort: a failure is reported and never changes a verdict.
label_attended='factory:attended'
label_needs_human='factory:needs-human'
label_enc() { printf '%s' "$1" | sed 's/:/%3A/g'; }
label_add() { # <n> <label>
  api -X POST "repos/$repo_slug/issues/$1/labels" -f "labels[]=$2" >/dev/null 2>&1 \
    || say "WARNING: could not add label $2 to PR #$1; add it by hand."
}
label_rm() { # <n> <label>
  api -X DELETE "repos/$repo_slug/issues/$1/labels/$(label_enc "$2")" >/dev/null 2>&1 \
    || say "note: PR #$1 had no $2 label to remove."
}

# --- check classification -------------------------------------------------
# Both filters take the raw REST payloads and are the only place buckets are
# decided, so check-pr-cycle.sh runs them through real jq against fixtures.
#
# Latest run per check name only: a re-run leaves the old failed run in the list.
#
# "Read draft state" is the job a repo's CI runs when an event says draft, to ask
# whether the PR still is one. On a draft it is the only job that runs, so it gets
# a bucket of its own: it is never a check result, whatever it concluded.
# shellcheck disable=SC2016
runs_filter='
  [.check_runs[]] | group_by(.name) | map(max_by(.id)) | map({
    name,
    bucket: (if .status != "completed" then "pending"
             elif .name == "Read draft state" and .conclusion != "skipped" then "draft-state"
             elif (.conclusion == "success" or .conclusion == "neutral") then "pass"
             elif .conclusion == "skipped" then "skipping"
             elif .conclusion == "cancelled" then "cancel"
             else "fail" end),
    link: .html_url
  })'
# shellcheck disable=SC2016
status_filter='
  [.statuses[]] | group_by(.context) | map(max_by(.id)) | map({
    name: .context,
    bucket: (if .state == "pending" then "pending"
             elif .state == "success" then "pass"
             else "fail" end),
    link: .target_url
  })'

# none: no run on the commit has actually run (only draft-time skips, or nothing
# yet); running: a run is still going; settled: every run completed, one for real.
# shellcheck disable=SC2016
workflow_filter='
  [.workflow_runs[]] as $w
  | if ([$w[] | select(.conclusion != "skipped")] | length) == 0 then "none"
    elif ([$w[] | select(.status != "completed")] | length) > 0 then "running"
    else "settled" end'

# The earliest start among runs still going, as epoch seconds; empty when none.
# shellcheck disable=SC2016
running_since_filter='
  [.workflow_runs[] | select(.status != "completed" and .conclusion != "skipped")
   | (.run_started_at // .created_at) | select(. != null) | fromdateiso8601] | min // empty'

# checks_for <sha> — one JSON array of {name,bucket,link} for the commit.
checks_for() {
  local runs statuses
  runs=$(api "repos/$repo_slug/commits/$1/check-runs?per_page=100" 2>/dev/null) || return 1
  statuses=$(api "repos/$repo_slug/commits/$1/status?per_page=100" 2>/dev/null) || statuses='{"statuses":[]}'
  # With a queue, Mergify's check run is the queue's state, read by queue_status; a
  # dequeue there must not also count as a red CI result.
  if queue_on; then
    runs=$(printf '%s' "$runs" | jq -c --arg a "$queue_app" '.check_runs |= map(select(.app.slug != $a))') || return 1
  fi
  # On stdin, not --argjson: Linux caps one argument at 128 KB, and a commit with
  # about 40 check runs is past that.
  printf '%s\n%s\n' "$runs" "$statuses" \
    | jq -s "(.[0] | $runs_filter) + (.[1] | $status_filter)" 2>/dev/null
}

# review_marker <n> — the last claude-review marker on the PR, or empty.
review_marker() {
  api "repos/$repo_slug/issues/$1/comments?per_page=100" --paginate \
    --jq '.[] | select(.user.type? == "Bot") | .body | select(contains("<!-- claude-review v1"))' 2>/dev/null \
    | grep -o '<!-- claude-review v1[^>]*' | tail -1
}

set_draft() { # <n> ready|draft
  local n=$1 want=$2 out
  if [ "$want" = ready ]; then
    out=$("$gh_bin" pr ready "$n" 2>&1) && { say "PR #$n marked ready."; return 0; }
    out=$(api -X POST "repos/$repo_slug/pulls/$n/ccr/ready_for_review" 2>&1) && { say "PR #$n marked ready."; return 0; }
  else
    out=$("$gh_bin" pr ready --undo "$n" 2>&1) && { say "PR #$n is a draft again."; return 0; }
    out=$(api -X POST "repos/$repo_slug/pulls/$n/ccr/convert_to_draft" 2>&1) && { say "PR #$n is a draft again."; return 0; }
  fi
  die 3 "could not change PR #$n to $want: $out" \
    "Use the GitHub connector's update_pull_request (draft: $([ "$want" = ready ] && echo false || echo true)) instead."
}

# hook_check <hook> <payload> — run a repo hook as Claude Code would; a deny stops us.
hook_check() {
  local hook="$hooks_dir/$1" out
  [ -x "$hook" ] || return 0
  out=$(printf '%s' "$2" | "$hook" 2>&1)
  if printf '%s' "$out" | grep -q '"permissionDecision":"deny"'; then
    die 5 "$1 refused: $(printf '%s' "$out" | jq -r '.hookSpecificOutput.permissionDecisionReason' 2>/dev/null || printf '%s' "$out")"
  fi
}

# queue_currency <rev> <label> <base> — with a merge queue, refuse only a conflict
# with origin/<base> or a review workflow that differs from origin/<default>'s; the
# test is queue-currency.sh, shared with deny-stale-pr.sh. The caller fetched the base.
queue_currency() {
  local out rc=0 wf
  [ "$3" = "$default_branch" ] || git -C "$root" fetch -q origin "$default_branch" || die 3 "cannot fetch origin/$default_branch."
  wf=$(factory_value review_workflow)
  out=$("$here/queue-currency.sh" "$root" "$1" "$2" "$3" "$default_branch" "${wf:-.github/workflows/claude-review.yml}") || rc=$?
  case $rc in
    0) ;;
    1) die 5 "$out" ;;
    *) die 3 "$out" ;;
  esac
}

# --- subcommands -----------------------------------------------------------

cmd_gate() {
  local gate cwd head
  gate=$(factory_value gate)
  cwd=$(factory_value cwd)
  [ -n "$gate" ] || die 2 "FACTORY.md has no commands.gate."
  tree_clean || die 5 "the working tree has uncommitted changes; commit them first, so the stamp describes a commit."
  head=$(git -C "$root" rev-parse HEAD)
  say "gate on ${head:0:8}: $gate (in ${cwd:-.})"
  ( cd "$root/${cwd:-.}" && bash -c "$gate" ) || die 1 "the gate failed on ${head:0:8}. Fix it before opening or marking ready."
  [ "$(git -C "$root" rev-parse HEAD)" = "$head" ] && tree_clean \
    || die 5 "HEAD or the tree changed while the gate ran; run it again."
  stamp_record || die 3 "cannot record the gate stamp."
  say "gate green on ${head:0:8}; stamped."
}

cmd_open() {
  local base=$default_branch title='' body_file='' branch existing out n
  while [ $# -gt 0 ]; do
    case $1 in
      --base) base=${2-}; shift 2 ;;
      --title) title=${2-}; shift 2 ;;
      --body-file) body_file=${2-}; shift 2 ;;
      *) die 2 "open: unknown argument '$1'." ;;
    esac
  done
  [ -n "$title" ] && [ -f "$body_file" ] || die 2 "usage: pr-cycle.sh open [--base B] --title T --body-file F"
  branch=$(git -C "$root" branch --show-current)
  [ -n "$branch" ] && [ "$branch" != "$base" ] && [ "$branch" != "$default_branch" ] \
    || die 5 "open from a work branch, not '${branch:-detached HEAD}'."
  tree_clean || die 5 "uncommitted changes; commit or stash them first."

  git -C "$root" fetch -q origin "$base" || die 3 "cannot fetch origin/$base."
  if queue_on; then
    queue_currency HEAD "$branch" "$base"
  else
    git -C "$root" merge-base --is-ancestor "origin/$base" HEAD \
      || die 5 "$branch is behind origin/$base. Merge it (git merge origin/$base), re-run the gate, then open."
  fi

  hook_check deny-ai-attribution.sh "$(jq -n --arg c "gh pr create --title x --body-file $body_file" '{tool_input:{command:$c}}')"
  printf '%s\n' "$title" | grep -qiE 'generated with claude|co-?authored-by|in collaboration with claude' \
    && [ "$(factory_value ai_attribution)" = deny ] && die 5 "the title carries an AI-attribution phrase."

  git -C "$root" push -q -u origin "$branch" || die 3 "push of $branch failed; fix the push before opening anything."
  hook_check deny-stale-pr.sh "$(jq -n --arg c "gh pr create --base $base --head $branch" --arg d "$root" '{cwd:$d,tool_input:{command:$c}}')"

  existing=$(api "repos/$repo_slug/pulls?head=${repo_slug%%/*}:$branch&state=open" --jq '.[0].number // empty' 2>/dev/null)
  if [ -n "$existing" ]; then
    say "PR #$existing is already open for $branch; reusing it."
    echo "$existing"; return 0
  fi
  out=$(api -X POST "repos/$repo_slug/pulls" -f title="$title" -f head="$branch" -f base="$base" \
          -F draft=true -F body=@"$body_file" 2>&1) || die 3 "PR create failed: $out"
  n=$(printf '%s' "$out" | jq -r '.number // empty')
  [ -n "$n" ] || die 3 "PR create returned no number: $out"
  say "opened draft PR #$n ($branch -> $base): $(printf '%s' "$out" | jq -r .html_url)"
  echo "$n"
}

cmd_ready() {
  local n=$1 pr head base pr_head
  pr=$(pr_json "$n")
  [ "$(printf '%s' "$pr" | jq -r .state)" = open ] || die 5 "PR #$n is not open."
  head=$(git -C "$root" rev-parse HEAD)
  pr_head=$(printf '%s' "$pr" | jq -r .head.sha)
  base=$(printf '%s' "$pr" | jq -r .base.ref)
  tree_clean || die 5 "uncommitted changes: the gate stamp would not describe what is pushed."
  [ "$pr_head" = "$head" ] || die 5 "PR #$n's head is ${pr_head:0:8} but local HEAD is ${head:0:8}. Push (or pull) so they match."
  git -C "$root" fetch -q origin "$base" || die 3 "cannot fetch origin/$base."
  if queue_on; then
    queue_currency HEAD "PR #$n's head" "$base"
  else
    git -C "$root" merge-base --is-ancestor "origin/$base" HEAD \
      || die 5 "behind origin/$base. Mark draft, merge the base, re-run the gate, push, then ready."
  fi
  stamp_check || die 5 "no green gate for ${head:0:8}'s tree. Run: $here/pr-cycle.sh gate"
  if [ "$(printf '%s' "$pr" | jq -r .draft)" != true ]; then
    say "PR #$n is already ready."; return 0
  fi
  set_draft "$n" ready
}

cmd_unready() {
  local n=$1
  queue_on && queue_rm "$n"
  [ "$(pr_json "$n" | jq -r .draft)" = true ] && { say "PR #$n is already a draft."; return 0; }
  set_draft "$n" draft
}

# queue_rm <n> — take the PR out of the merge queue by removing its label. A 404 (no
# such label on it) is fine; any other failure stops the caller, because a push to a
# PR still queued races the batch that may be landing it.
queue_rm() {
  local out
  out=$(api -X DELETE "repos/$repo_slug/issues/$1/labels/$(label_enc "$mq_label")" 2>&1) \
    && { say "PR #$1 is out of the merge queue ($mq_label label removed)."; return 0; }
  case $out in
    *404*|*"Not Found"*|*"does not exist"*) say "PR #$1 was not queued (no $mq_label label)."; return 0 ;;
  esac
  die 3 "could not remove the $mq_label label from PR #$1: $out" "Do not push to it until the label is off; remove it by hand."
}

cmd_unqueue() {
  queue_on || { say "FACTORY.md sets no ci.merge_queue; nothing to unqueue."; return 0; }
  queue_rm "$1"
}

# ci_read <n> — one read of the PR's CI, no sleeping. Sets ci_sha, ci_checks and
# ci_total, and returns 0 when CI has settled on the head, 10 while a run is still
# going, 11 when no run has actually run yet (only draft-time skips, or nothing).
ci_read() {
  local n=$1 pr wf wf_json pending
  pr=$(pr_json "$n")
  # Already merged or closed: whatever was being waited on is over. Say so first, so
  # a session that wakes late never sits on a finished PR.
  if [ "$(printf '%s' "$pr" | jq -r .state)" = closed ]; then
    if [ "$(printf '%s' "$pr" | jq -r '.merged_at // empty')" != "" ]; then
      die 8 "PR #$n is already MERGED ($(printf '%s' "$pr" | jq -r .merged_at)). Nothing to wait on: carry on with the next step."
    fi
    die 8 "PR #$n is CLOSED without merging. Nothing to wait on: find out why before anything else."
  fi
  [ "$(printf '%s' "$pr" | jq -r .draft)" = true ] \
    && die 5 "PR #$n is a draft, and CI skips drafts. Mark it ready first: pr-cycle.sh ship $n"
  ci_sha=$(printf '%s' "$pr" | jq -r .head.sha)
  # Workflow runs first. While a PR was a draft every run on this commit
  # completed as `skipped`, and the run that marking ready starts takes a few
  # seconds to register. Reading check runs alone in that window reports the
  # draft's skips as green. So CI has settled only when at least one run actually
  # ran and every run on the commit has completed.
  wf_json=$(api "repos/$repo_slug/actions/runs?head_sha=$ci_sha&per_page=100" 2>/dev/null) \
    || die 3 "cannot read workflow runs for ${ci_sha:0:8}."
  wf=$(printf '%s' "$wf_json" | jq -r "$workflow_filter" 2>/dev/null) || die 3 "cannot read workflow runs for ${ci_sha:0:8}."
  ci_running_since=$(printf '%s' "$wf_json" | jq -r "$running_since_filter" 2>/dev/null)
  ci_checks=$(checks_for "$ci_sha") || die 3 "cannot read checks for ${ci_sha:0:8}. Do not treat this as a pass."
  ci_total=$(printf '%s' "$ci_checks" | jq length)
  pending=$(printf '%s' "$ci_checks" | jq '[.[] | select(.bucket == "pending")] | length')
  # A draft-time run that only read the draft state completed as `success`; it is
  # no more CI than a run that was skipped whole.
  if [ "$wf" = settled ] && printf '%s' "$ci_checks" | jq -e \
    'any(.[]; .bucket == "draft-state") and all(.[]; .bucket == "draft-state" or .bucket == "skipping")' >/dev/null; then
    wf=none
  fi
  case $wf in
    none) return 11 ;;
    settled) [ "$pending" -eq 0 ] && return 0 ;;
  esac
  return 10
}

# ci_verdict <n> — the verdict on what ci_read saw (CI has settled): print the
# checks, count fix rounds, and exit 0, 1 or 6 the way `wait` always has.
#
# A fix round is a distinct red result: the head sha plus the ids of its failed
# runs. Reading the same red result twice (two events about one run, a status
# call after a wait) counts once; a re-run that fails again counts again.
# fix_round <n> <key> <what> — record a distinct red result and set `round` to how
# many this PR has had. Past the cap, label the PR needs-human and exit 6.
fix_round() {
  local n=$1 fail_file
  mkdir -p "$state_dir"; fail_file="$state_dir/pr-$n-ci-fails"
  # A counter file from before rounds were keyed holds a bare number; start over.
  grep -q ' ' "$fail_file" 2>/dev/null || rm -f "$fail_file"
  grep -qxF "$2" "$fail_file" 2>/dev/null || echo "$2" >>"$fail_file"
  round=$(wc -l <"$fail_file" | tr -d ' ')
  if [ "$round" -gt "$max_rounds" ]; then
    label_add "$n" "$label_needs_human"
    die 6 "$3 on PR #$n for the $round time; the cap is $max_rounds fix rounds." \
      "Stop and ask the user: name what failed, the root cause you found, and what each round tried."
  fi
}

ci_verdict() {
  local n=$1 fails key marker
  [ "$ci_total" -gt 0 ] || die 3 "every workflow run on ${ci_sha:0:8} finished but reported no checks; nothing is green."
  printf '%s' "$ci_checks" | jq -r '.[] | "  \(.bucket | ascii_upcase)\t\(.name)\t\(.link // "")"' | sort
  fails=$(printf '%s' "$ci_checks" | jq '[.[] | select(.bucket == "fail" or .bucket == "cancel")] | length')
  if [ "$fails" -gt 0 ]; then
    key="$ci_sha $(printf '%s' "$ci_checks" | jq -r '[.[] | select(.bucket == "fail" or .bucket == "cancel") | .link // .name] | sort | join(",")')"
    fix_round "$n" "$key" "CI failed"
    die 1 "CI is NOT green on PR #$n (failure $round of $max_rounds allowed fix rounds)." \
      "Root-cause it (gh run view <id> --log-failed), fix, then: pr-cycle.sh unready $n; push; pr-cycle.sh gate; pr-cycle.sh ship $n"
  fi
  rm -f "$state_dir/pr-$n-ci-fails"
  [ "$(printf '%s' "$ci_checks" | jq '[.[] | select(.bucket == "pass")] | length')" -gt 0 ] \
    || say "WARNING: every check was skipped on ${ci_sha:0:8}; nothing actually ran."
  say "all checks passed on PR #$n (${ci_sha:0:8})."
  # Advisory, as in wait-ci.sh: findings are never a gate here, but merge reads them.
  marker=$(review_marker "$n")
  "$here/review-verdict.sh" "$ci_sha" "$marker" "$n" || true
  return 0
}

# recheck_minutes — when the backstop reminder should fire: the rest of the
# expected CI time for a run that is going, at least 5 minutes; 10 once overdue.
recheck_minutes() {
  local now elapsed left
  [ -n "${ci_running_since-}" ] || { echo 5; return; }
  now=$(date +%s); elapsed=$(( (now - ci_running_since) / 60 ))
  left=$(( expected_minutes - elapsed ))
  if [ "$left" -le 0 ]; then echo 10; elif [ "$left" -lt 5 ]; then echo 5; else echo "$left"; fi
}

not_settled() { # <n> <why>
  local m; m=$(recheck_minutes)
  say "$2"
  say "recheck-in: $m"
  say "End the turn. Before you do, set ONE backstop reminder (send_later, $m min) that runs pr-cycle.sh status $1 again,"
  say "and show the wait in your status line. Events usually come first; the backstop catches a lost one."
  exit 7
}

# status <n> — the event-driven read. Called once each time anything wakes the
# session (an event, a backstop reminder, the owner); never loops. Exit 7 means "not
# settled yet": set the backstop it names and end the turn. Exit 8: already merged
# or closed.
cmd_status() {
  local n=$1 rc=0 grace=${PR_CYCLE_SETTLE_GRACE:-15} pending
  case $grace in ''|*[!0-9]*) die 2 "PR_CYCLE_SETTLE_GRACE must be a whole number." ;; esac
  queue_on && queue_status "$n"   # exits when the queue holds or held the PR
  ci_read "$n" || rc=$?
  if [ "$rc" -eq 10 ]; then
    pending=$(printf '%s' "$ci_checks" | jq '[.[] | select(.bucket == "pending")] | length')
    if [ "$pending" -eq 0 ]; then
      # Every check is done; only the workflow run's own status lags. Look once more.
      sleep "$grace"; rc=0; ci_read "$n" || rc=$?
    fi
  fi
  case $rc in
    0) ci_verdict "$n" ;;
    10) not_settled "$n" "CI is still running on PR #$n (${ci_sha:0:8}): $(printf '%s' "$ci_checks" | jq -r '[.[] | select(.bucket=="pending") | .name] | join(", ") | if . == "" then "a workflow run is finishing" else . end')" ;;
    11) not_settled "$n" "no CI run has started on PR #$n (${ci_sha:0:8}) yet." ;;
  esac
}

# queue_check_state <check-run-json> — `<verdict>\t<mergify state>` from Mergify's
# queue check run on the PR head. The verdict is `queued` or `dequeued`.
#
# The verdict is `queued`, `waiting` or `dequeued`. Seen on platform: a labelled PR
# that Mergify has not taken into the queue keeps a neutral run whose summary state
# is "waiting" ("This pull request can be added to the merge queue"); that is
# `waiting`, not `queued`. A dequeue can conclude neutral, like a queued run, with no
# state in its summary (platform #1664, #1724); only its title, "Dequeued — <reason>",
# tells them apart. A run that concluded failure or cancelled is a dequeue too, and
# anything else is queued. The state is base64url JSON after `mergify.v1.` in
# output.summary.
queue_check_state() {
  local enc st verdict=queued
  enc=$(printf '%s' "$1" | jq -r '.output.summary // ""' | grep -o 'mergify\.v1\.[A-Za-z0-9_-]*' | head -1)
  enc=${enc#mergify.v1.}
  while [ $(( ${#enc} % 4 )) -ne 0 ]; do enc="$enc="; done
  st=$(printf '%s' "$enc" | tr '_-' '/+' | base64 -d 2>/dev/null | jq -r '.state // empty' 2>/dev/null)
  [ "$st" = waiting ] && verdict=waiting
  case $(printf '%s' "$1" | jq -r '.conclusion // ""') in failure|cancelled) verdict=dequeued ;; esac
  case $(printf '%s' "$1" | jq -r '.output.title // ""') in Dequeued*) verdict=dequeued ;; esac
  printf '%s\t%s\n' "$verdict" "$st"
}

# batch_commit <head> <base> — the commit that landed head: the first commit on the
# base's first-parent line that contains it (with merge-batch, the batch's merge
# commit, whose second parent holds the PR). Empty when it cannot be found locally.
batch_commit() {
  local c found=''
  git -C "$root" fetch -q origin "$2" 2>/dev/null || return 0
  for c in $(git -C "$root" rev-list --first-parent --max-count=300 "origin/$2" 2>/dev/null); do
    git -C "$root" merge-base --is-ancestor "$1" "$c" 2>/dev/null || break
    found=$c
  done
  printf '%s' "$found"
}

# queue_status <n> — status for a PR the merge queue holds or held: merged (exit 8),
# merged-stale or dequeued (exit 1, a fix round), queued (exit 7). Returns, without
# a verdict, for a PR the queue has nothing to do with, so status reads its CI.
queue_status() {
  local n=$1 pr sha base head_ref cmp landed run state title last
  pr=$(pr_json "$n")
  sha=$(printf '%s' "$pr" | jq -r .head.sha)
  base=$(printf '%s' "$pr" | jq -r .base.ref)
  head_ref=$(printf '%s' "$pr" | jq -r .head.ref)
  if [ "$(printf '%s' "$pr" | jq -r '.merged_at // empty')" != "" ]; then
    # merge-batch can mark a PR merged while a push that arrived as the batch landed
    # is left out. The head is in the base only if the compare says behind/identical.
    cmp=$(api "repos/$repo_slug/compare/$base...$sha" --jq .status 2>/dev/null) \
      || die 3 "cannot compare ${sha:0:8} with $base; do not assume PR #$n landed whole."
    case $cmp in
      identical|behind)
        landed=$(batch_commit "$sha" "$base")
        die 8 "merged: PR #$n is on $base${landed:+ in ${landed:0:12}}. Carry on with the steps after the merge" \
          "(Linear, deploy check against ${landed:+${landed:0:12}, }the first $base commit whose second parent contains ${sha:0:8}; teardown)." ;;
      *)
        die 1 "merged-stale: PR #$n shows merged, but its head ${sha:0:8} is not on $base: a push arrived as the batch landed." \
          "The commits in git log origin/$base..${sha:0:12} did not land: open a follow-up PR with them." ;;
    esac
  fi
  [ "$(printf '%s' "$pr" | jq -r .state)" = open ] || return 0
  run=$(queue_run "$sha") || die 3 "cannot read the queue's check run on ${sha:0:8}."
  title=$(printf '%s' "$run" | jq -r '.output.title // empty')
  if printf '%s' "$pr" | jq -e --arg l "$mq_label" '[.labels[]?.name] | index($l)' >/dev/null; then
    IFS=$'\t' read -r verdict state <<<"$(queue_check_state "$run")"
    if [ "$verdict" = queued ]; then
      ci_running_since=$(printf '%s' "$run" | jq -r '.started_at // empty | fromdateiso8601' 2>/dev/null)
      not_settled "$n" "queued: PR #$n is in the merge queue${title:+ ($title)}${state:+, Mergify state $state}; Mergify lands it. Nothing to do until it lands or leaves."
    fi
    if [ "$verdict" = waiting ]; then
      not_settled "$n" "waiting: PR #$n carries the $mq_label label but Mergify has not queued it${title:+ ($title)}. A minute or two is normal. If it lasts, the summary of the $queue_check check names the unmet queue condition; if every condition matches, the repository's Mergify setup is not acting on the label (its product switches in the dashboard). Tell the owner; do not merge by hand."
    fi
    queue_dequeued "$n" "$sha" "${title:-the queue check concluded $(printf '%s' "$run" | jq -r .conclusion)}" "run $(printf '%s' "$run" | jq -r .id)"
  fi
  # No label. If Mergify took it off last, the queue dropped the PR; if anyone else
  # did (unqueue), the PR is back to being read for CI.
  last=$(api "repos/$repo_slug/issues/$n/events?per_page=100" --paginate 2>/dev/null \
         | jq -sc --arg l "$mq_label" '[add // [] | .[] | select((.event == "labeled" or .event == "unlabeled") and .label.name == $l)] | last // empty' 2>/dev/null) \
    || die 3 "cannot read PR #$n's label events."
  [ -n "$last" ] || last='{}'
  if [ "$(printf '%s' "$last" | jq -r .event)" = unlabeled ] \
     && printf '%s' "$last" | jq -e '.actor.login | test("^mergify")' >/dev/null 2>&1; then
    [ "$(queue_check_state "$run" | cut -f1)" = dequeued ] || title=''
    queue_dequeued "$n" "$sha" "${title:-Mergify removed the $mq_label label}" "label $(printf '%s' "$last" | jq -r '.created_at // .id // ""')"
  fi
  return 0
}

# queue_dequeued <n> <sha> <reason> <round id> — the queue dropped the PR: a fix round, like red CI.
queue_dequeued() {
  fix_round "$1" "$2 dequeued $4" "Dequeued"
  die 1 "dequeued: $3" \
    "PR #$1 left the merge queue (failure $round of $max_rounds allowed fix rounds). Treat it like a red check: read the batch's CI run," \
    "root-cause it, then: pr-cycle.sh unqueue $1; pr-cycle.sh unready $1; fix and push; pr-cycle.sh gate; pr-cycle.sh ship $1; merge again once green." \
    "If the failure is not this PR's (a flaky test, or red on $default_branch too), push nothing: run pr-cycle.sh merge $1 again, which asks Mergify to requeue it."
}

# requeue <n> — ask Mergify's API to queue a PR its queue dropped. Mergify answers 202
# once it has recorded the request; the PR enters when it meets queue_conditions.
requeue() {
  local n=$1 body code
  body=$(mktemp)
  code=$("$curl_bin" -sS -o "$body" -w '%{http_code}' -X POST \
    -H "Authorization: Bearer ${MERGIFY_API_KEY:-added-by-network-secret}" \
    "$mergify_url/repos/$repo_slug/merge-queue/pull/$n/queue" 2>>"$body") || code=000
  case $code in
    2??) rm -f "$body"; say "asked Mergify to requeue #$n (HTTP $code)."; return 0 ;;
  esac
  if grep -q PULL_REQUEST_ALREADY_QUEUED "$body" 2>/dev/null; then rm -f "$body"; say "#$n is already queued."; return 0; fi
  local why; why=$(head -c 300 "$body"); rm -f "$body"
  die 6 "Mergify's API did not requeue #$n (HTTP $code): $why" \
    "The queue dropped it and only a new commit or a queue request brings it back. Ask the owner to give this environment a" \
    "Mergify application key (Merge Queue read & write) as a network secret for api.mergify.com, or to post \`@mergifyio queue\` on the PR."
}

# wait <n> — the blocking fallback, for a session with no event channel (a local
# CLI session). It polls GitHub, so a cloud session or thread uses ship + status.
cmd_wait() {
  local n=$1 interval=${PR_CYCLE_INTERVAL:-30} timeout=${PR_CYCLE_TIMEOUT:-2700}
  local started rc sha empty=0
  case "$interval$timeout" in *[!0-9]*) die 2 "PR_CYCLE_INTERVAL and PR_CYCLE_TIMEOUT must be whole numbers." ;; esac
  started=$(date +%s)
  say "waiting on PR #$n (every ${interval}s, deadline ${timeout}s)"
  while : ; do
    rc=0; ci_read "$n" || rc=$?
    [ -n "${sha-}" ] || sha=$ci_sha
    [ "$rc" -eq 0 ] && break
    if [ "$rc" -eq 11 ]; then
      empty=$((empty + 1))
      [ "$empty" -le 4 ] || die 3 "no workflow run has actually run on ${ci_sha:0:8}. CI has not tested it; nothing is green."
    fi
    [ $(( $(date +%s) - started )) -lt "$timeout" ] \
      || die 4 "timed out with checks pending: $(printf '%s' "$ci_checks" | jq -r '[.[] | select(.bucket=="pending") | .name] | join(", ")')."
    sleep "$interval"
  done
  [ "$ci_sha" = "$sha" ] || die 3 "PR #$n's head moved to ${ci_sha:0:8} during the wait; these checks describe ${sha:0:8}. Run wait again."
  ci_verdict "$n"
}

# ship <n> [--wait] — mark ready, take the PR as attended, then hand off to events:
# the caller subscribes to the PR's activity and ends its turn. --wait blocks
# instead (wait, above), for a session that has no event channel.
cmd_ship() {
  local n=$1 mode=events
  shift
  case ${1-} in
    '') ;;
    --wait) mode=wait ;;
    *) die 2 "ship: unknown argument '$1'." ;;
  esac
  cmd_ready "$n" || return
  label_add "$n" "$label_attended"
  if [ "$mode" = wait ]; then cmd_wait "$n"; return; fi
  say "PR #$n is ready and marked $label_attended, so the PR tender leaves it to you."
  say "Next: subscribe to the PR's activity (subscribe_pr_activity $repo_slug#$n), set ONE backstop reminder"
  say "(send_later, $expected_minutes min) to run pr-cycle.sh status $n, set your status line to 'waiting on CI', and END THE TURN."
  say "On each wake (event, reminder or the owner), run: pr-cycle.sh status $n first (exit code is the verdict; 7 = not settled yet, 8 = already merged or closed)."
  say "No session to keep it? Run pr-cycle.sh handoff $n and the tender takes the next red CI or finding."
  say "No event channel (local CLI)? Run pr-cycle.sh ship $n --wait, backgrounded, instead."
}

# handoff <n> — give the PR back to the GitHub-triggered tender (factory:tend-pr).
cmd_handoff() {
  local n=$1
  label_rm "$n" "$label_attended"
  say "PR #$n is no longer attended: the next red CI or review finding labels it and starts the tender."
}

# is_spec_pr <n> <head_ref> — 0 for a spec PR, 1 for any other. By its files as well as
# its branch: platform#1637 was a spec PR on a session branch, which the name missed.
is_spec_pr() {
  local files
  if [ -n "$spec_prefix" ] && [ "${2#"$spec_prefix"}" != "$2" ]; then return 0; fi
  files=$(api "repos/$repo_slug/pulls/$1/files?per_page=100" --paginate --jq '.[] | .status + " " + .filename' 2>/dev/null) \
    || die 3 "cannot read PR #$1's files, so it may be a spec PR."
  printf '%s\n' "$files" | grep -qE '^added openspec/changes/[^/]+/proposal\.md$' || return 1
  ! printf '%s\n' "$files" | grep -qvE '^[a-z]+ openspec/'
}

# owner_ok_covers <n> <sha> <head_ref> <at> — refuse an OK older than the pushed head.
# The push time comes from GitHub's activity log: a commit's own dates are the
# author's clock, and a commit made before the OK can be pushed after it.
owner_ok_covers() {
  local pushed
  pushed=$(api "repos/$repo_slug/activity?ref=refs/heads/$3&per_page=100" 2>/dev/null \
    | jq -r --arg s "$2" '[.[] | select(.after == $s) | .timestamp] | max // empty' 2>/dev/null)
  [ -n "$pushed" ] || die 3 "cannot tell when ${2:0:8} was pushed, so cannot tell whether the owner's OK covers it."
  [[ "$pushed" > "$4" ]] && die 5 "PR #$1's head ${2:0:8} was pushed at $pushed, after the owner's OK at $4." \
    "Tell the owner what changed and get a new OK."
  return 0
}

# record_owner_ok <n> <sha> <at> <words> — one PR comment per OK and commit.
record_owner_ok() {
  local marker="<!-- spec-approval v1 sha=$2 at=$3 -->" seen owner out
  seen=$(api "repos/$repo_slug/issues/$1/comments?per_page=100" --paginate --jq '.[].body' 2>/dev/null) \
    || die 3 "cannot read PR #$1's comments."
  case $seen in *"$marker"*) return 0 ;; esac
  owner=$(factory_value owner)
  out=$(api -X POST "repos/$repo_slug/issues/$1/comments" -f "body=${owner:-The owner} approved landing this spec at $3:

$(printf '%s\n' "$4" | sed 's/^/> /')

This covers commit $2. A later push needs a new OK. Recorded by pr-cycle.sh from the message; if it is wrong, say so here.
$marker" 2>&1) || die 3 "could not record the owner's OK on PR #$1, so it is NOT merged or queued: $out"
}

cmd_merge() {
  local n=$1 dispositioned=no delete_branch=no pr sha head_ref base required checks missing verdict_rc out
  local ok_at='' ok_words='' spec=no
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      --dispositioned) dispositioned=yes ;;
      --delete-branch) delete_branch=yes ;;
      --owner-approved-at|--owner-words)
        [ $# -ge 2 ] || die 2 "merge: $1 needs a value."
        if [ "$1" = --owner-words ]; then ok_words=$2; else ok_at=$2; fi
        shift ;;
      *) die 2 "merge: unknown argument '$1'." ;;
    esac
    shift
  done
  if [ -n "$ok_at$ok_words" ]; then
    [ -n "${ok_words//[[:space:]]/}" ] || die 2 "merge: --owner-words must be the owner's own message."
    [[ "$ok_at" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]] \
      || die 2 "merge: --owner-approved-at must be when the owner wrote it, in UTC, like 2026-01-02T15:04:05Z."
    [[ "$ok_at" > "$(date -u +%Y-%m-%dT%H:%M:%SZ)" ]] && die 2 "merge: --owner-approved-at $ok_at is in the future."
  fi
  pr=$(pr_json "$n")
  sha=$(printf '%s' "$pr" | jq -r .head.sha)
  head_ref=$(printf '%s' "$pr" | jq -r .head.ref)
  base=$(printf '%s' "$pr" | jq -r .base.ref)
  [ "$(printf '%s' "$pr" | jq -r .state)" = open ] || die 5 "PR #$n is not open."
  [ "$(printf '%s' "$pr" | jq -r .draft)" = true ] && die 5 "PR #$n is a draft; ship it first."
  is_spec_pr "$n" "$head_ref" && spec=yes
  if [ "$spec" = yes ]; then
    [ -n "$ok_at" ] || die 5 "PR #$n is a spec PR ($head_ref). It lands only on the owner's explicit OK for this PR." \
      "Without one, stop and ask. With one: merge $n --owner-approved-at <when they wrote it, UTC> --owner-words \"<their message, verbatim>\"." \
      "Never add the queue label by hand instead."
    owner_ok_covers "$n" "$sha" "$head_ref" "$ok_at"
  elif [ -n "$ok_at" ]; then
    die 2 "PR #$n is not a spec PR; merge it without --owner-approved-at."
  fi

  # Required checks come from the base branch's ruleset, so this follows the
  # ruleset rather than a list copied into a script.
  required=$(api "repos/$repo_slug/rules/branches/$base" \
    --jq '[.[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context]' 2>/dev/null) \
    || die 3 "cannot read the rules for $base."
  checks=$(checks_for "$sha") || die 3 "cannot read checks for ${sha:0:8}."
  missing=$(printf '%s\n%s\n' "$required" "$checks" \
    | jq -rs '.[0] - [.[1][] | select(.bucket == "pass" or .bucket == "skipping") | .name] | join(", ")') \
    || die 3 "cannot compare the checks for ${sha:0:8} with the required ones."
  [ -z "$missing" ] || die 5 "required checks not green on ${sha:0:8}: $missing. Run: pr-cycle.sh status $n"

  verdict_rc=0
  "$here/review-verdict.sh" "$sha" "$(review_marker "$n")" "$n" >/dev/null || verdict_rc=$?
  case $verdict_rc in
    0) ;;
    1) [ "$dispositioned" = yes ] || die 5 "the review of ${sha:0:8} has findings. Read them ($here/pr-review-comments.sh $n)," \
         "reply to each (fixed with commit / not needed with evidence / question), then merge with --dispositioned." ;;
    *) die 5 "no review recorded for ${sha:0:8}. Do not merge an unreviewed head." ;;
  esac

  [ "$spec" = yes ] && record_owner_ok "$n" "$sha" "$ok_at" "$ok_words"
  if queue_on; then queue_pr "$n" "$delete_branch"; return 0; fi

  out=$(api -X PUT "repos/$repo_slug/pulls/$n/merge" -f merge_method=merge -f sha="$sha" 2>&1) \
    || die 3 "merge of PR #$n failed: $out"
  say "merged PR #$n ($head_ref -> $base) at ${sha:0:8}."
  if [ "$delete_branch" = yes ]; then
    api -X DELETE "repos/$repo_slug/git/refs/heads/$head_ref" >/dev/null 2>&1 \
      && say "deleted branch $head_ref." || say "could not delete branch $head_ref; delete it by hand."
  fi
  [ "$base" = "$default_branch" ] && say "merging to $default_branch deploys; confirm the deploy run's image tag matches the merge commit."
  return 0
}

# queue_pr <n> <delete_branch> — merge's last step with a merge queue: the pre-queue
# check, then the label. Mergify, not this script, lands the PR.
queue_pr() {
  local n=$1 out rc=0
  [ "$2" = yes ] && say "note: --delete-branch ignored with a merge queue: the repository deletes the branch when the PR lands, and deleting it now would close the PR."
  if [ -n "$mq_pre" ]; then
    # Exit 0 passes; anything else, 2 included (queue-check's "not open"), refuses.
    out=$(cd "$root" && GH_REPO=$repo_slug bash -c "$mq_pre \"\$1\"" pre_queue "$n" 2>&1) || rc=$?
    [ "$rc" -eq 0 ] || die 5 "the pre-queue check refused PR #$n (\`$mq_pre $n\` exited $rc):" "$out" \
      "Fix what it names (unqueue, unready, push, gate, ship), then merge again."
    [ -z "$out" ] || printf '%s\n' "$out"
  fi
  local sha run dropped=no
  sha=$(pr_json "$n" | jq -r .head.sha)
  run=$(queue_run "$sha") || die 3 "cannot read the queue's check run on ${sha:0:8}."
  [ "$(queue_check_state "$run" | cut -f1)" = dequeued ] && dropped=yes
  out=$(api -X POST "repos/$repo_slug/issues/$n/labels" -f "labels[]=$mq_label" 2>&1) \
    || die 3 "could not add the $mq_label label to PR #$n, so it is NOT queued: $out"
  # The queue dropped this head: the label alone does not bring it back.
  [ "$dropped" = yes ] && requeue "$n"
  say "queued #$n; Mergify lands it."
  say "Next: on each PR event (and one backstop reminder) run pr-cycle.sh status $n. Every step after the merge"
  say "(Linear, deploy check, teardown, the next action) waits until status prints merged. Before any push to this PR: pr-cycle.sh unqueue $n."
}

sub=${1-}
[ $# -gt 0 ] && shift
case $sub in
  gate)    cmd_gate ;;
  open)    cmd_open "$@" ;;
  ready)   need_pr "${1-}"; cmd_ready "$1" ;;
  unready) need_pr "${1-}"; cmd_unready "$1" ;;
  wait)    need_pr "${1-}"; cmd_wait "$1" ;;
  status)  need_pr "${1-}"; cmd_status "$1" ;;
  ship)    need_pr "${1-}"; cmd_ship "$@" ;;
  handoff) need_pr "${1-}"; cmd_handoff "$1" ;;
  merge)   need_pr "${1-}"; cmd_merge "$@" ;;
  unqueue) need_pr "${1-}"; cmd_unqueue "$1" ;;
  *) die 2 "usage: pr-cycle.sh gate | open [--base B] --title T --body-file F | ready|unready|unqueue|status|wait|handoff <n> | ship <n> [--wait] | merge <n> [--dispositioned] [--delete-branch] [--owner-approved-at T --owner-words W]" ;;
esac
