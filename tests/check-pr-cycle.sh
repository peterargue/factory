#!/usr/bin/env bash
# Fixture-test pr-cycle.sh's refusals and verdicts against a throwaway repo.
#
# gh is replaced by a stub that serves fixture JSON per REST path and runs every
# `--jq` filter through REAL jq, so the filters the script ships are the ones
# tested (the lesson of check-review-queries.sh). The stub also makes `gh pr
# ready` fail with the cloud's GraphQL 403, so the ccr fallback is exercised.
#
# What must hold, because each is a "no" that could quietly become a "yes":
#   - ready refuses with no gate stamp, and passes once `gate` is green
#   - a failing gate writes no stamp
#   - a re-run that passed supersedes the earlier failed run of the same check
#   - wait/status exit 1, 1, then 6 on distinct repeated failures, a red result
#     read twice counts once, and green resets the count
#   - status never waits on CI: not-settled is exit 7 with a backstop time; merged or
#     closed is exit 8
#   - ship returns after marking ready and attended; ship --wait still blocks
#   - merge refuses a missing required check and unanswered findings
#   - merge refuses a spec PR, on any branch name, without the owner's OK; and with
#     one given before the last push
#
#   tests/check-pr-cycle.sh

set -uo pipefail

here=$(cd -- "$(dirname -- "$0")/../plugins/factory/scripts" && pwd -P)
script="$here/pr-cycle.sh"
[ -x "$script" ] || { echo "check-pr-cycle: $script is missing or not executable" >&2; exit 2; }

work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT
fix="$work/fix"; mkdir -p "$fix" "$work/bin"
fails=0

# --- stub gh ---------------------------------------------------------------
cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
fix=$FIXDIR
if [ "$1" = pr ]; then echo "$*" >>"$fix/calls"; echo "HTTP 403: GitHub GraphQL is not available" >&2; exit 1; fi
[ "$1" = api ] || exit 2
shift
method=GET path='' jqf=''
while [ $# -gt 0 ]; do
  case $1 in
    -X) method=$2; shift 2 ;;
    -f|-F) echo "  $2" >>"$fix/calls"; shift 2 ;;
    --jq) jqf=$2; shift 2 ;;
    --paginate) shift ;;
    *) path=$1; shift ;;
  esac
done
key=$(printf '%s' "$path" | tr '/?&=:' '_____')
if [ "$method" != GET ]; then echo "$method $path" >>"$fix/calls"; fi
f="$fix/$method-$key.json"; [ -f "$f" ] || f="$fix/$key.json"
[ -f "$f" ] || { [ "$method" != GET ] && { echo '{}'; exit 0; }; echo "stub: no fixture $f" >&2; exit 1; }
# A fixture starting STUBFAIL: is an API error with the rest as its message.
if [ "$(head -c9 "$f")" = STUBFAIL: ]; then tail -c +10 "$f" >&2; exit 1; fi
if [ -n "$jqf" ]; then jq -r "$jqf" "$f"; else cat "$f"; fi
STUB
chmod +x "$work/bin/gh"
# Isolate from the caller's git config (push negotiation, hooks, signing).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export PR_CYCLE_GH="$work/bin/gh" FIXDIR="$fix" PR_CYCLE_INTERVAL=0 PR_CYCLE_TIMEOUT=5

# --- throwaway repo with an origin -------------------------------------------
git init -q --bare "$work/origin.git"
repo="$work/repo"
git init -q -b main "$repo"
cd "$repo" || exit 2
git config user.email t@example.com; git config user.name t
cat >FACTORY.md <<'EOF'
repo:
  github: acme/widget
  default_branch: main
  ai_attribution: deny
specs:
  spec_branch: spec/<change-name>
commands:
  cwd: .
  gate: test ! -e GATE_FAILS   # a comment the parser must drop
EOF
cp FACTORY.md "$work/FACTORY.base"
git add -A && git commit -qm init
git remote add origin "$work/origin.git" && git push -q origin main
git switch -qc work && echo x >x && git add x && git commit -qm x && git push -q -u origin work 2>/dev/null
sha=$(git rev-parse HEAD)

run() { "$script" "$@" >"$work/out" 2>&1; echo $?; }
expect() { # label want got
  if [ "$2" != "$3" ]; then echo "FAIL [$1] exit $3, want $2"; sed 's/^/    /' "$work/out"; fails=$((fails + 1)); else echo "ok   [$1]"; fi
}
pr_fixture() { # draft head_ref [labels-json] [base]
  jq -n --arg s "$sha" --argjson d "$1" --arg h "$2" --argjson l "${3:-[]}" --arg b "${4:-main}" \
    '{number:7,state:"open",draft:$d,head:{sha:$s,ref:$h},base:{ref:$b},labels:[$l[] | {name:.}]}' >"$fix/repos_acme_widget_pulls_7.json"
}
runs() { printf '{"check_runs":%s}' "$1" >"$fix/repos_acme_widget_commits_${sha}_check-runs_per_page_100.json"; }
files() { printf '%s' "$1" >"$fix/repos_acme_widget_pulls_7_files_per_page_100.json"; }
files '[{"status":"modified","filename":"src/a.go"}]'
wfruns() { printf '{"workflow_runs":%s}' "$1" >"$fix/repos_acme_widget_actions_runs_head_sha_${sha}_per_page_100.json"; }
echo '{"statuses":[]}' >"$fix/repos_acme_widget_commits_${sha}_status_per_page_100.json"
echo '[{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"Go"},{"context":"Claude review"}]}}]' \
  >"$fix/repos_acme_widget_rules_branches_main.json"
review() { printf '[{"user":{"login":"claude[bot]","type":"Bot"},"body":"summary\\n<!-- claude-review v1 outcome=%s sha=%s -->\\n"}]' "$1" "$sha" \
  >"$fix/repos_acme_widget_issues_7_comments_per_page_100.json"; }

# --- ready / gate ------------------------------------------------------------
pr_fixture true work
expect "ready refuses without a gate stamp" 5 "$(run ready 7)"
touch GATE_FAILS
expect "gate refuses a dirty tree" 5 "$(run gate)"
git add GATE_FAILS && git commit -qm f && git push -q
sha=$(git rev-parse HEAD); pr_fixture true work
expect "a failing gate exits 1" 1 "$(run gate)"
expect "a failing gate leaves no stamp" 5 "$(run ready 7)"
git rm -q GATE_FAILS && git commit -qm g && git push -q
sha=$(git rev-parse HEAD); pr_fixture true work
echo '{"statuses":[]}' >"$fix/repos_acme_widget_commits_${sha}_status_per_page_100.json"
expect "gate green" 0 "$(run gate)"
expect "ready after a green gate" 0 "$(run ready 7)"
grep -q "POST repos/acme/widget/pulls/7/ccr/ready_for_review" "$fix/calls" \
  && echo "ok   [ready falls back to the ccr route]" || { echo "FAIL [ready falls back to the ccr route]"; fails=$((fails + 1)); }
echo y >y && git add y && git commit -qm y && git push -q
pr_fixture true work; sha_old=$sha; sha=$(git rev-parse HEAD); pr_fixture true work
expect "a new commit needs a new gate" 5 "$(run ready 7)"
git reset -q --hard "$sha_old"; sha=$sha_old; git push -qf origin work

# --- wait -----------------------------------------------------------------------
pr_fixture true work
expect "wait refuses a draft" 5 "$(run wait 7)"
pr_fixture false work
# The window right after ready: only the draft-time run exists, all skipped.
wfruns '[{"status":"completed","conclusion":"skipped"}]'
runs '[{"id":1,"name":"Go","status":"completed","conclusion":"skipped","html_url":"u"}]'
expect "draft-time skips alone are not green" 3 "$(run wait 7)"
# The same window in a repo whose CI reads the live draft state: that one job ran.
wfruns '[{"status":"completed","conclusion":"success"}]'
runs '[{"id":1,"name":"Go","status":"completed","conclusion":"skipped","html_url":"u"},
       {"id":2,"name":"Read draft state","status":"completed","conclusion":"success","html_url":"u"}]'
expect "a draft-state read alone is not green" 3 "$(run wait 7)"
expect "a draft-state read alone is not settled" 7 "$(run status 7)"
wfruns '[{"status":"completed","conclusion":"skipped"},{"status":"in_progress","conclusion":null}]'
expect "a ready run still going is not green" 4 "$(PR_CYCLE_TIMEOUT=0 run wait 7)"
wfruns '[{"status":"completed","conclusion":"skipped"},{"status":"completed","conclusion":"success"}]'
runs '[{"id":1,"name":"Go","status":"completed","conclusion":"failure","html_url":"u"},
       {"id":2,"name":"Go","status":"completed","conclusion":"success","html_url":"u"},
       {"id":3,"name":"Claude review","status":"completed","conclusion":"success","html_url":"u"}]'
review clean
expect "a passing re-run supersedes the failed run" 0 "$(run wait 7)"
# Linux caps one argument at 128 KB, so the checks must never travel as one.
big="$fix/repos_acme_widget_commits_${sha}_check-runs_per_page_100.json"
cp "$big" "$work/small.json"
head -c 200000 /dev/zero | tr '\0' x >"$work/pad"
jq --rawfile pad "$work/pad" '.check_runs[0].output = {text: $pad}' "$work/small.json" >"$big"
expect "a check-runs answer over 128 KB is still read" 0 "$(run wait 7)"
cp "$work/small.json" "$big"
fail_run() { runs "[{\"id\":$1,\"name\":\"Go\",\"status\":\"completed\",\"conclusion\":\"failure\",\"html_url\":\"run/$1\"}]"; }
fail_run 4
expect "first CI failure: fix round allowed" 1 "$(run wait 7)"
expect "the same red result read again is the same round" 1 "$(run status 7)"
expect "...and again" 1 "$(run status 7)"
fail_run 40
: >"$fix/calls"
expect "second CI failure: fix round allowed" 1 "$(run status 7)"
grep -q "labels" "$fix/calls" && { echo "FAIL [no label before the cap]"; fails=$((fails + 1)); } || echo "ok   [no label before the cap]"
fail_run 41
expect "third CI failure: ask the user" 6 "$(run wait 7)"
grep -q "POST repos/acme/widget/issues/7/labels" "$fix/calls" \
  && echo "ok   [the cap labels the PR needs-human]" || { echo "FAIL [the cap labels the PR needs-human]"; fails=$((fails + 1)); }
runs '[{"id":5,"name":"Go","status":"completed","conclusion":"success","html_url":"u"}]'
expect "green resets the count" 0 "$(run wait 7)"
runs '[{"id":6,"name":"Go","status":"completed","conclusion":"failure","html_url":"u"}]'
expect "after a reset, a failure is round 1 again" 1 "$(run wait 7)"
runs '[{"id":7,"name":"Go","status":"in_progress","conclusion":null,"html_url":"u"}]'
expect "pending past the deadline times out" 4 "$(PR_CYCLE_TIMEOUT=0 run wait 7)"
runs '[]'
expect "no checks at all is not green" 3 "$(run wait 7)"

# --- status: one read per event, never a sleep -----------------------------------
runs '[{"id":7,"name":"Go","status":"in_progress","conclusion":null,"html_url":"u"}]'
expect "status while a check is pending says not yet" 7 "$(PR_CYCLE_INTERVAL=999 run status 7)"
wfruns '[{"status":"completed","conclusion":"skipped"},{"status":"in_progress","conclusion":null}]'
expect "status while a run is going says not yet" 7 "$(PR_CYCLE_INTERVAL=999 run status 7)"
wfruns '[{"status":"completed","conclusion":"skipped"}]'
expect "status before the ready run registers says not yet" 7 "$(PR_CYCLE_INTERVAL=999 run status 7)"
wfruns '[{"status":"completed","conclusion":"skipped"},{"status":"completed","conclusion":"success"}]'
runs '[{"id":10,"name":"Go","status":"completed","conclusion":"success","html_url":"u"}]'
expect "status on green" 0 "$(run status 7)"
pr_fixture true work
expect "status refuses a draft" 5 "$(run status 7)"
pr_fixture false work
# Every check done but the workflow run not flipped yet: one grace re-read, then 7.
runs '[{"id":11,"name":"Go","status":"completed","conclusion":"success","html_url":"u"}]'
wfruns '[{"status":"in_progress","conclusion":null,"run_started_at":"2020-01-01T00:00:00Z"}]'
expect "status with only the run's own status lagging says not yet" 7 "$(PR_CYCLE_SETTLE_GRACE=0 run status 7)"
grep -q "recheck-in: 10" "$work/out" \
  && echo "ok   [an overdue run asks for a backstop in 10 minutes]" || { echo "FAIL [an overdue run asks for a backstop in 10 minutes]"; sed 's/^/    /' "$work/out"; fails=$((fails + 1)); }
grep -q "send_later" "$work/out" \
  && echo "ok   [not settled names the backstop reminder]" || { echo "FAIL [not settled names the backstop reminder]"; fails=$((fails + 1)); }
wfruns "[{\"status\":\"in_progress\",\"conclusion\":null,\"run_started_at\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}]"
runs '[{"id":12,"name":"Go","status":"in_progress","conclusion":null,"html_url":"u"}]'
expect "status on a fresh run says not yet" 7 "$(PR_CYCLE_EXPECTED_MINUTES=25 run status 7)"
grep -Eq "recheck-in: 2[45]" "$work/out" \
  && echo "ok   [a fresh run's backstop is the rest of the expected time]" || { echo "FAIL [a fresh run's backstop is the rest of the expected time]"; sed 's/^/    /' "$work/out"; fails=$((fails + 1)); }
wfruns '[{"status":"completed","conclusion":"skipped"},{"status":"completed","conclusion":"success"}]'
runs '[{"id":10,"name":"Go","status":"completed","conclusion":"success","html_url":"u"}]'
# Already merged or closed: nothing to wait on, whatever CI says.
jq -n --arg s "$sha" '{number:7,state:"closed",merged_at:"2026-12-05T17:52:10Z",draft:false,head:{sha:$s,ref:"work"},base:{ref:"main"}}' \
  >"$fix/repos_acme_widget_pulls_7.json"
expect "status on a merged PR says so" 8 "$(run status 7)"
grep -q "MERGED" "$work/out" && echo "ok   [merged is named]" || { echo "FAIL [merged is named]"; fails=$((fails + 1)); }
jq -n --arg s "$sha" '{number:7,state:"closed",merged_at:null,draft:false,head:{sha:$s,ref:"work"},base:{ref:"main"}}' \
  >"$fix/repos_acme_widget_pulls_7.json"
expect "status on a closed PR says so" 8 "$(run status 7)"
pr_fixture false work

# --- ship hands off to events; handoff gives the PR to the tender ------------------
pr_fixture true work
: >"$fix/calls"
expect "ship marks ready and returns at once" 0 "$(PR_CYCLE_INTERVAL=999 run ship 7)"
grep -q "POST repos/acme/widget/issues/7/labels" "$fix/calls" \
  && echo "ok   [ship marks the PR attended]" || { echo "FAIL [ship marks the PR attended]"; fails=$((fails + 1)); }
grep -q "subscribe_pr_activity" "$work/out" \
  && echo "ok   [ship says to subscribe and end the turn]" || { echo "FAIL [ship says to subscribe and end the turn]"; fails=$((fails + 1)); }
pr_fixture false work   # the stub cannot flip draft; ready on a ready PR is a no-op
expect "ship --wait still blocks to a verdict" 0 "$(run ship 7 --wait)"
expect "ship refuses an unknown flag" 2 "$(run ship 7 --poll)"
: >"$fix/calls"
expect "handoff" 0 "$(run handoff 7)"
grep -q "DELETE repos/acme/widget/issues/7/labels/factory%3Aattended" "$fix/calls" \
  && echo "ok   [handoff removes the attended label]" || { echo "FAIL [handoff removes the attended label]"; fails=$((fails + 1)); }

# --- merge ---------------------------------------------------------------------
runs '[{"id":8,"name":"Go","status":"completed","conclusion":"success","html_url":"u"},
       {"id":9,"name":"Claude review","status":"completed","conclusion":"success","html_url":"u"}]'
has() { # label pattern file
  if grep -qF -- "$2" "$3"; then echo "ok   [$1]"; else echo "FAIL [$1]"; sed 's/^/    /' "$3"; fails=$((fails + 1)); fi
}
hasnt() { if grep -qE -- "$2" "$3"; then echo "FAIL [$1]"; sed 's/^/    /' "$3"; fails=$((fails + 1)); else echo "ok   [$1]"; fi; }
comments="$fix/repos_acme_widget_issues_7_comments_per_page_100.json"
pushed() { # branch time [sha] — the branch's push history, newest first
  printf '[{"activity_type":"push","timestamp":"%s","after":"%s"},{"activity_type":"branch_creation","timestamp":"2020-01-01T00:00:00Z","after":"old"}]' \
    "$2" "${3:-$sha}" >"$fix/$(printf 'repos/acme/widget/activity?ref=refs/heads/%s&per_page=100' "$1" | tr '/?&=:' '_____').json"
}
spec_files='[{"status":"added","filename":"openspec/changes/add-thing/proposal.md"},{"status":"added","filename":"openspec/changes/add-thing/design.md"}]'
ok_at=2026-01-02T10:00:00Z
review clean
pr_fixture false spec/add-thing
expect "merge refuses a spec PR" 5 "$(run merge 7)"
pr_fixture false work; files "$spec_files"
expect "merge refuses a spec PR on a branch named anything else" 5 "$(run merge 7)"
has "...naming the option" "--owner-approved-at" "$work/out"
files '[{"status":"renamed","filename":"openspec/changes/archive/2026-01-01-add-thing/proposal.md"},{"status":"added","filename":"openspec/changes/archive/2026-01-01-b/proposal.md"},{"status":"modified","filename":"openspec/specs/a/spec.md"}]'
expect "an archive PR is not a spec PR" 0 "$(run merge 7)"
expect "the owner's OK is only for spec PRs" 2 "$(run merge 7 --owner-approved-at $ok_at --owner-words ok)"
echo 'STUBFAIL:HTTP 502' >"$fix/repos_acme_widget_pulls_7_files_per_page_100.json"
expect "unreadable files never pass as not-a-spec" 3 "$(run merge 7)"
files "$spec_files"; pushed work 2026-01-02T09:00:00Z
expect "an OK needs the owner's words" 2 "$(run merge 7 --owner-approved-at $ok_at)"
expect "...that are not blank" 2 "$(run merge 7 --owner-approved-at $ok_at --owner-words '  ')"
expect "...and a time" 2 "$(run merge 7 --owner-words ok)"
expect "...in UTC" 2 "$(run merge 7 --owner-approved-at 'today 10:00' --owner-words ok)"
expect "...that has passed" 2 "$(run merge 7 --owner-approved-at 2999-01-01T00:00:00Z --owner-words ok)"
: >"$fix/calls"
pushed work 2026-01-02T10:00:01Z
expect "a push after the OK cancels it" 5 "$(run merge 7 --owner-approved-at $ok_at --owner-words ok)"
pushed work 2026-01-02T09:00:00Z 1111111111111111111111111111111111111111
expect "an unknown push time is not an OK" 3 "$(run merge 7 --owner-approved-at $ok_at --owner-words ok)"
pushed work 2026-01-02T09:00:00Z
review findings
expect "an OK does not skip the review findings" 5 "$(run merge 7 --owner-approved-at $ok_at --owner-words ok)"
hasnt "a refused OK records and merges nothing" "POST|PUT" "$fix/calls"
review clean
echo 'STUBFAIL:HTTP 403' >"$fix/POST-repos_acme_widget_issues_7_comments.json"
expect "an OK that cannot be recorded does not merge" 3 "$(run merge 7 --owner-approved-at $ok_at --owner-words ok)"
hasnt "...at all" "PUT" "$fix/calls"
rm "$fix/POST-repos_acme_widget_issues_7_comments.json"; : >"$fix/calls"
expect "merge a spec PR on the owner's OK" 0 "$(run merge 7 --owner-approved-at $ok_at --owner-words 'both look good.
please queue')"
has "...quoting the owner" "> both look good." "$fix/calls"
has "...every line" "> please queue" "$fix/calls"
has "...with the commit it covers" "$sha" "$fix/calls"
has "...then merging" "PUT repos/acme/widget/pulls/7/merge" "$fix/calls"
jq --arg b "<!-- spec-approval v1 sha=$sha at=$ok_at -->" '. + [{user:{type:"User"},body:$b}]' "$comments" >"$work/c" && cp "$work/c" "$comments"
: >"$fix/calls"
expect "the same OK used again" 0 "$(run merge 7 --owner-approved-at $ok_at --owner-words ok)"
hasnt "...is recorded once" "POST repos/acme/widget/issues/7/comments" "$fix/calls"
files '[{"status":"modified","filename":"src/a.go"}]'
pr_fixture true work
expect "merge refuses a draft" 5 "$(run merge 7)"
pr_fixture false work
runs '[{"id":8,"name":"Go","status":"completed","conclusion":"success","html_url":"u"}]'
expect "merge refuses a missing required check" 5 "$(run merge 7)"
runs '[{"id":8,"name":"Go","status":"completed","conclusion":"success","html_url":"u"},
       {"id":9,"name":"Claude review","status":"completed","conclusion":"success","html_url":"u"}]'
review findings
expect "merge refuses unanswered findings" 5 "$(run merge 7)"
printf '[{"user":{"type":"Bot"},"body":"<!-- claude-review v1 outcome=clean sha=0000000000000000000000000000000000000000 -->"}]' \
  >"$fix/repos_acme_widget_issues_7_comments_per_page_100.json"
expect "merge refuses a stale review" 5 "$(run merge 7)"
review findings
: >"$fix/calls"
expect "merge with findings dispositioned" 0 "$(run merge 7 --dispositioned --delete-branch)"
grep -q "DELETE repos/acme/widget/git/refs/heads/work" "$fix/calls" \
  && echo "ok   [merge deletes the branch when asked]" || { echo "FAIL [merge deletes the branch when asked]"; fails=$((fails + 1)); }
grep -q "PUT repos/acme/widget/pulls/7/merge" "$fix/calls" \
  && echo "ok   [merge goes through REST]" || { echo "FAIL [merge goes through REST]"; fails=$((fails + 1)); }
grep -q "labels\[\]=queue" "$fix/calls" \
  && { echo "FAIL [without a merge queue, merge never labels]"; fails=$((fails + 1)); } || echo "ok   [without a merge queue, merge never labels]"

# --- merge queue: merge labels, status reads the queue, unqueue/unready drop the label ---
# FACTORY.md ci.merge_queue switches these on; the tree's dirtiness does not matter to
# merge, status, unready or unqueue, so the key is toggled in the working copy.
ok_if() { # label command...
  local l=$1; shift
  if "$@"; then echo "ok   [$l]"; else echo "FAIL [$l]"; sed 's/^/    /' "$work/out"; fails=$((fails + 1)); fi
}
called() { grep -q -- "$1" "$fix/calls"; }
queue_key() { # [pre_queue command]
  cp "$work/FACTORY.base" FACTORY.md
  if [ -n "${1-}" ]; then printf 'ci:\n  merge_queue: { label: queue, pre_queue: %s }   # D5\n' "$1" >>FACTORY.md
  else printf 'ci:\n  merge_queue: { label: queue }\n' >>FACTORY.md; fi
}
no_queue_key() { cp "$work/FACTORY.base" FACTORY.md; }
cat >"$work/prequeue.sh" <<'PQ'
#!/usr/bin/env bash
echo "$GH_REPO $*" >"$FIXDIR/prequeue-args"
echo "00161 is held by #12; the next free number is 00163"
exit "$(cat "$FIXDIR/prequeue-rc")"
PQ
chmod +x "$work/prequeue.sh"

queue_key "$work/prequeue.sh queue-check"
pr_fixture false work
review clean
for rc in 1 2; do
  echo "$rc" >"$fix/prequeue-rc"; : >"$fix/calls"
  expect "a pre-queue check exiting $rc stops the merge" 5 "$(run merge 7)"
  ok_if "...and neither labels nor merges (exit $rc)" bash -c '! grep -q "POST\|PUT" "$1"' _ "$fix/calls"
  ok_if "...and says why (exit $rc)" grep -q "next free number is 00163" "$work/out"
done
echo 0 >"$fix/prequeue-rc"; : >"$fix/calls"
expect "merge with a queue queues" 0 "$(run merge 7 --delete-branch)"
ok_if "the pre-queue check gets GH_REPO and the PR number" grep -qx "acme/widget queue-check 7" "$fix/prequeue-args"
ok_if "queueing adds the queue label over REST" called "POST repos/acme/widget/issues/7/labels"
ok_if "...the label named in FACTORY.md" called "labels\[\]=queue"
ok_if "queueing never merges" bash -c '! grep -q "PUT" "$1"' _ "$fix/calls"
ok_if "queueing ignores --delete-branch" bash -c '! grep -q "DELETE" "$1"' _ "$fix/calls"
ok_if "...and says so" grep -q "delete-branch.*ignored" "$work/out"
ok_if "queueing says Mergify lands it" grep -q "queued #7; Mergify lands it" "$work/out"
queue_key
rm -f "$fix/prequeue-args"; : >"$fix/calls"
expect "merge with a queue and no pre-queue check" 0 "$(run merge 7)"
ok_if "...labels without running one" bash -c 'grep -q "labels\[\]=queue" "$1" && [ ! -e "$2" ]' _ "$fix/calls" "$fix/prequeue-args"
echo 'STUBFAIL:HTTP 403: Resource not accessible' >"$fix/POST-repos_acme_widget_issues_7_labels.json"
expect "a label that cannot be added is not a queued PR" 3 "$(run merge 7)"
rm "$fix/POST-repos_acme_widget_issues_7_labels.json"
# A PR the queue dropped (a flake) comes back only through Mergify's API: the label
# alone does nothing for the same head. The stub curl answers from curl-code/-body.
cat >"$work/bin/curl" <<'CURL'
#!/usr/bin/env bash
out=''
while [ $# -gt 0 ]; do
  case $1 in -o) out=$2; shift 2 ;; -w|-X) shift 2 ;; -H) echo "header $2" >>"$FIXDIR/curl-calls"; shift 2 ;;
    -*) shift ;; *) echo "url $1" >>"$FIXDIR/curl-calls"; shift ;; esac
done
[ -e "$FIXDIR/curl-down" ] && { echo "curl: (6) Could not resolve host" >&2; exit 6; }
cat "$FIXDIR/curl-body" >"$out" 2>/dev/null
cat "$FIXDIR/curl-code"
CURL
chmod +x "$work/bin/curl"
export PR_CYCLE_CURL="$work/bin/curl"
dq_run=$(jq -n '{id:90,name:"Mergify Merge Queue",app:{slug:"mergify"},status:"completed",conclusion:"failure",
  started_at:"2020-01-01T00:00:00Z",html_url:"m",output:{title:"The batch failed its checks",summary:""}}')
green_runs='{"id":8,"name":"Go","status":"completed","conclusion":"success","html_url":"u"},{"id":9,"name":"Claude review","status":"completed","conclusion":"success","html_url":"u"}'
runs "[$green_runs,$dq_run]"
echo 202 >"$fix/curl-code"; echo '{}' >"$fix/curl-body"; : >"$fix/curl-calls"; : >"$fix/calls"
expect "merge on a dropped PR requeues it" 0 "$(run merge 7)"
ok_if "...through Mergify's queue endpoint" grep -qx "url https://api.mergify.com/v1/repos/acme/widget/merge-queue/pull/7/queue" "$fix/curl-calls"
ok_if "...without a key of its own (the network secret adds it)" grep -q "header Authorization: Bearer added-by-network-secret" "$fix/curl-calls"
ok_if "...and still labels it" called "labels\[\]=queue"
ok_if "...and says so" grep -q "asked Mergify to requeue #7" "$work/out"
# Mergify concludes some dequeues neutral (platform #1664): merge must still requeue.
neutral_dq=$(printf '%s' "$dq_run" | jq '.conclusion = "neutral" | .output.title = "Dequeued — checks failed"')
runs "[$green_runs,$neutral_dq]"; : >"$fix/curl-calls"
expect "merge on a PR dropped with a neutral check requeues it" 0 "$(run merge 7)"
ok_if "...through Mergify's queue endpoint" grep -q "/merge-queue/pull/7/queue" "$fix/curl-calls"
runs "[$green_runs,$dq_run]"
echo 400 >"$fix/curl-code"; echo '{"error_code":"PULL_REQUEST_ALREADY_QUEUED"}' >"$fix/curl-body"
expect "a requeue of a PR already back in the queue is fine" 0 "$(run merge 7)"
echo 403 >"$fix/curl-code"; echo '{"error_code":"APPLICATION_KEY_REFUSED"}' >"$fix/curl-body"
expect "a refused requeue asks the user" 6 "$(run merge 7)"
ok_if "...naming the key it needs" grep -q "application key (Merge Queue read & write)" "$work/out"
ok_if "...and never claims it queued" sh -c "! grep -q 'queued #7' '$work/out'"
touch "$fix/curl-down"
expect "an unreachable Mergify API asks the user" 6 "$(run merge 7)"
rm "$fix/curl-down"
runs "[$green_runs]"
: >"$fix/curl-calls"
expect "merge on a PR the queue never dropped" 0 "$(run merge 7)"
ok_if "...never calls Mergify's API" test ! -s "$fix/curl-calls"
review findings
expect "the queue keeps merge's review check" 5 "$(run merge 7)"
review clean
no_queue_key; printf 'ci:\n  merge_queue: { pre_queue: x }\n' >>FACTORY.md
expect "a merge_queue with no label is a setup error" 2 "$(run merge 7)"
queue_key

# unqueue and unready take the PR out of the queue; a 404 means it was not in it.
: >"$fix/calls"
expect "unqueue" 0 "$(run unqueue 7)"
ok_if "unqueue removes the queue label" called "DELETE repos/acme/widget/issues/7/labels/queue"
ok_if "unqueue leaves the draft state alone" bash -c '! grep -q "convert_to_draft\|pr ready" "$1"' _ "$fix/calls"
echo 'STUBFAIL:gh: Label does not exist (HTTP 404)' >"$fix/DELETE-repos_acme_widget_issues_7_labels_queue.json"
expect "unqueue on a PR that is not queued" 0 "$(run unqueue 7)"
echo 'STUBFAIL:gh: Server Error (HTTP 502)' >"$fix/DELETE-repos_acme_widget_issues_7_labels_queue.json"
expect "unqueue that cannot remove the label fails" 3 "$(run unqueue 7)"
rm "$fix/DELETE-repos_acme_widget_issues_7_labels_queue.json"
pr_fixture false work '["queue"]'; : >"$fix/calls"
expect "unready with a queue" 0 "$(run unready 7)"
ok_if "unready removes the queue label" called "DELETE repos/acme/widget/issues/7/labels/queue"
ok_if "unready still marks the PR draft" called "convert_to_draft"
no_queue_key; : >"$fix/calls"
expect "unqueue without a queue is a no-op" 0 "$(run unqueue 7)"
expect "unready without a queue" 0 "$(run unready 7)"
ok_if "without a queue, nothing touches a queue label" bash -c '! grep -q "labels/queue" "$1"' _ "$fix/calls"

# status on a labelled PR reads Mergify's check run, not CI. Each dequeue is a fix
# round; the cap is lifted here and tested on its own below.
queue_key
export PR_CYCLE_MAX_FIX_ROUNDS=9
mq_run() { # conclusion-or-null status title [summary]
  jq -n --arg c "$1" --arg st "$2" --arg t "$3" --arg sm "${4-}" \
    '{id:90,name:"Mergify Merge Queue",app:{slug:"mergify"},status:$st,conclusion:(if $c == "null" then null else $c end),
      started_at:"2020-01-01T00:00:00Z",html_url:"m",output:{title:$t,summary:$sm}}'
}
mq_summary() { printf '<span itemprop="mergify-state">mergify.v1.%s</span>' "$(printf '{"state":"%s"}' "$1" | base64 | tr '+/' '-_' | tr -d '=')"; }
queued_summary=$(mq_summary queued)
runs "[{\"id\":10,\"name\":\"Go\",\"status\":\"completed\",\"conclusion\":\"success\",\"html_url\":\"u\"},$(mq_run null in_progress "The pull request is queued" "$queued_summary")]"
wfruns '[{"status":"completed","conclusion":"success"}]'
pr_fixture false work '["queue"]'
echo '[]' >"$fix/repos_acme_widget_issues_7_events_per_page_100.json"
expect "status on a queued PR says not yet" 7 "$(run status 7)"
ok_if "...names it queued" grep -q "queued" "$work/out"
ok_if "...with a backstop" grep -q "recheck-in:" "$work/out"
runs "[$(mq_run neutral completed "Waiting for conditions" "$queued_summary")]"
expect "a labelled PR whose queue check is neutral is still queued" 7 "$(run status 7)"
# Seen on platform 2026-12-05: labelled, every condition met, Mergify never took it.
runs "[$(mq_run neutral completed "Merge queue is ready" "$(mq_summary waiting)")]"
expect "a labelled PR Mergify has not taken is not yet settled" 7 "$(run status 7)"
ok_if "...and says it is waiting, not queued" grep -q "^pr-cycle: waiting: PR #7 carries the queue label but Mergify has not queued it" "$work/out"
ok_if "...never calling it queued" sh -c "! grep -q 'is in the merge queue' '$work/out'"
runs "[{\"id\":10,\"name\":\"Go\",\"status\":\"completed\",\"conclusion\":\"success\",\"html_url\":\"u\"},$(mq_run failure completed "The batch failed its checks")]"
expect "a failed queue check is a dequeue" 1 "$(run status 7)"
ok_if "...that names Mergify's reason" grep -q "dequeued: The batch failed its checks" "$work/out"
runs "[$(mq_run cancelled completed "Removed by a push")]"
expect "a cancelled queue check is a dequeue" 1 "$(run status 7)"
ok_if "...that names Mergify's reason" grep -q "dequeued: Removed by a push" "$work/out"
# Seen on platform #1664, 2026-12-26: a dequeue that concluded neutral, with no state
# in its summary and the queue label still on.
runs "[$(mq_run neutral completed "Dequeued — checks failed")]"
expect "a neutral check titled Dequeued is a dequeue" 1 "$(run status 7)"
ok_if "...that names Mergify's reason" grep -q "dequeued: Dequeued — checks failed" "$work/out"
# Mergify took the label off: still a dequeue, though the PR no longer carries it.
pr_fixture false work '[]'
runs "[$(mq_run neutral completed "Waiting for conditions")]"
echo '[{"event":"labeled","label":{"name":"queue"},"actor":{"login":"peterargue"}},
       {"event":"unlabeled","label":{"name":"queue"},"actor":{"login":"mergify[bot]"}}]' \
  >"$fix/repos_acme_widget_issues_7_events_per_page_100.json"
expect "a label Mergify removed is a dequeue" 1 "$(run status 7)"
ok_if "...that says so" grep -q "dequeued:" "$work/out"
# Taken out by the agent (unqueue): back to reading CI.
echo '[{"event":"labeled","label":{"name":"queue"},"actor":{"login":"peterargue"}},
       {"event":"unlabeled","label":{"name":"queue"},"actor":{"login":"peterargue"}}]' \
  >"$fix/repos_acme_widget_issues_7_events_per_page_100.json"
runs '[{"id":10,"name":"Go","status":"completed","conclusion":"success","html_url":"u"}]'
expect "an unqueued PR is read for CI again" 0 "$(run status 7)"
# A queue check that failed on an unlabelled PR is the queue's state, not a CI check.
runs "[{\"id\":10,\"name\":\"Go\",\"status\":\"completed\",\"conclusion\":\"success\",\"html_url\":\"u\"},$(mq_run failure completed "x")]"
expect "Mergify's check run never turns CI red" 0 "$(run status 7)"
no_queue_key
pr_fixture false work '["queue"]'
runs "[$(mq_run failure completed "The batch failed its checks")]"
wfruns '[{"status":"completed","conclusion":"success"}]'
expect "without a queue, a labelled PR is read for CI as today" 1 "$(run status 7)"
ok_if "...and never called queued or dequeued" bash -c '! grep -q "queued" "$1"' _ "$work/out"
queue_key
pr_fixture false work '["queue"]'
runs "[$(mq_run failure completed "Batch 2 failed")]"
expect "a dequeue past the fix-round cap asks the user" 6 "$(PR_CYCLE_MAX_FIX_ROUNDS=0 run status 7)"
unset PR_CYCLE_MAX_FIX_ROUNDS
# Landed. merged when the head is in the base, merged-stale when a push missed the batch.
jq -n --arg s "$sha" '{number:7,state:"closed",merged:true,merged_at:"2026-12-06T10:00:00Z",draft:false,
  head:{sha:$s,ref:"work"},base:{ref:"main"},labels:[{name:"queue"}]}' >"$fix/repos_acme_widget_pulls_7.json"
echo '{"status":"behind"}' >"$fix/repos_acme_widget_compare_main...$sha.json"
expect "status on a landed PR" 8 "$(run status 7)"
ok_if "...says merged" grep -q "merged:" "$work/out"
echo '{"status":"identical"}' >"$fix/repos_acme_widget_compare_main...$sha.json"
expect "status on a landed PR whose head is the base" 8 "$(run status 7)"
echo '{"status":"diverged"}' >"$fix/repos_acme_widget_compare_main...$sha.json"
expect "a merged PR whose head missed the batch" 1 "$(run status 7)"
ok_if "...is merged-stale" grep -q "merged-stale" "$work/out"
no_queue_key
pr_fixture false work

# --- open ------------------------------------------------------------------------
echo body >"$work/body.md"
git switch -q main && echo m >m && git add m && git commit -qm m && git push -q origin main && git switch -q work
expect "open refuses a branch behind its base" 5 "$(run open --title t --body-file "$work/body.md")"
git merge -q --no-edit main
echo '[]' >"$fix/repos_acme_widget_pulls_head_acme_work_state_open.json"
echo '{"number":9,"html_url":"https://example.com/9"}' >"$fix/POST-repos_acme_widget_pulls.json"
: >"$fix/calls"
expect "open a draft once merged with its base" 0 "$(run open --title t --body-file "$work/body.md")"
[ "$(tail -1 "$work/out")" = 9 ] && grep -q "POST repos/acme/widget/pulls$" "$fix/calls" \
  && echo "ok   [open prints the new PR number]" || { echo "FAIL [open prints the new PR number]"; fails=$((fails + 1)); }
echo '[{"number":9}]' >"$fix/repos_acme_widget_pulls_head_acme_work_state_open.json"
expect "open reuses an existing PR" 0 "$(run open --title t --body-file "$work/body.md")"

# --- open and ready with a merge queue: behind is fine; a conflict or a stale
# review workflow is not (the full matrix is in check-deny-stale-pr.sh) ----------
on_main() { # <file> <content>: commit it on main, push, come back to work
  git switch -q main && printf '%s\n' "$2" >"$1" && git add "$1" && git commit -qm "main: $1" \
    && git push -q origin main && git switch -q work
}
gated() { # [base] — push HEAD, point PR #7 at it as a draft, stamp a green gate
  git push -q origin work; sha=$(git rev-parse HEAD); pr_fixture true work '[]' "${1:-main}"
  [ "$(run gate)" = 0 ] || { echo "FAIL [gate before ready]"; sed 's/^/    /' "$work/out"; fails=$((fails + 1)); }
}
on_main n.txt n
gated
expect "ready refuses a branch behind its base, without a queue" 5 "$(run ready 7)"
queue_key; git commit -qm "queue on" FACTORY.md
gated
expect "ready allows behind-but-clean, with a queue" 0 "$(run ready 7)"
expect "open allows behind-but-clean, with a queue" 0 "$(run open --title t --body-file "$work/body.md")"
echo work-x >x && git commit -qm "work x" x
on_main x main-x
gated
expect "ready refuses a conflict with the base, with a queue" 5 "$(run ready 7)"
ok_if "...naming the conflict" grep -q "conflicts with origin/main" "$work/out"
expect "open refuses a conflict with the base, with a queue" 5 "$(run open --title t --body-file "$work/body.md")"
git merge -q -X theirs --no-edit origin/main >/dev/null
mkdir -p .github/workflows; on_main .github/workflows/claude-review.yml 'review: v2'
gated
expect "ready refuses a stale review workflow, with a queue" 5 "$(run ready 7)"
ok_if "...saying to merge main" grep -q "git merge origin/main" "$work/out"
git push -q origin work:feature/x
gated feature/x
expect "ready onto a feature branch with a stale review workflow" 5 "$(run ready 7)"
ok_if "...goes through the feature branch" grep -q "into feature/x" "$work/out"
git merge -q --no-edit origin/main
gated
expect "ready once the review workflow is current" 0 "$(run ready 7)"

if [ "$fails" -gt 0 ]; then echo "check-pr-cycle: $fails failure(s)" >&2; exit 1; fi
echo "check-pr-cycle: all checks passed"
