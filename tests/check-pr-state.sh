#!/usr/bin/env bash
# Fixture-test pr-state.sh, the stall watcher's one read of a PR.
#
# gh is a stub serving fixture JSON per REST path, with every `--jq` filter run
# through real jq. What must hold: a merged or closed PR says so before anything
# else, draft-time skips are not CI, a run still going is ci-running, a passing
# re-run supersedes a failed one, and an unreadable PR is exit 3, never a state.
#
#   tests/check-pr-state.sh

set -uo pipefail
script=$(cd -- "$(dirname -- "$0")/../plugins/factory/scripts" && pwd -P)/pr-state.sh
[ -x "$script" ] || { echo "check-pr-state: $script is missing or not executable" >&2; exit 2; }
work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT
fix="$work/fix"; mkdir -p "$fix" "$work/bin"
fails=0

cat >"$work/bin/gh" <<'STUB'
#!/usr/bin/env bash
[ "$1" = api ] || exit 2
shift
path='' jqf=''
while [ $# -gt 0 ]; do
  case $1 in --jq) jqf=$2; shift 2 ;; --paginate) shift ;; -*) shift 2 ;; *) path=$1; shift ;; esac
done
f="$FIXDIR/$(printf '%s' "$path" | tr '/?&=:' '_____').json"
[ -f "$f" ] || { echo "stub: no fixture $f" >&2; exit 1; }
if [ -n "$jqf" ]; then jq -r "$jqf" "$f"; else cat "$f"; fi
STUB
chmod +x "$work/bin/gh"
export PR_STATE_GH="$work/bin/gh" FIXDIR="$fix"

sha=abcdef0123456789
p="$fix/repos_acme_widget_pulls_7.json"
pr() { # state draft merged_at labels
  jq -n --arg s "$sha" --arg st "$1" --argjson d "$2" --arg m "$3" --argjson l "$4" \
    '{number:7,state:$st,draft:$d,merged_at:(if $m=="" then null else $m end),closed_at:"2026-12-05T10:00:00Z",
      updated_at:"2026-12-05T09:00:00Z",head:{sha:$s},labels:$l}' >"$p"
}
wf() { printf '{"workflow_runs":%s}' "$1" >"$fix/repos_acme_widget_actions_runs_head_sha_${sha}_per_page_100.json"; }
cr() { printf '{"check_runs":%s}' "$1" >"$fix/repos_acme_widget_commits_${sha}_check-runs_per_page_100.json"; }
marker() { printf '[{"user":{"login":"claude[bot]","type":"Bot"},"body":"x\\n<!-- claude-review v1 outcome=%s sha=%s -->"}]' "$1" "$2" \
  >"$fix/repos_acme_widget_issues_7_comments_per_page_100.json"; }

expect() { # label want-substring want-exit
  local out rc; out=$("$script" acme/widget 7 2>&1); rc=$?
  if [ "$rc" = "$3" ] && [[ $out == *"$2"* ]]; then echo "ok   [$1]"
  else echo "FAIL [$1] exit $rc, got: $out (want '$2', exit $3)"; fails=$((fails + 1)); fi
}

echo '[]' >"$fix/repos_acme_widget_issues_7_comments_per_page_100.json"
pr closed false 2026-12-05T11:00:00Z '[{"name":"factory:attended"}]'
expect "merged first" "state=merged sha=abcdef01 since=2026-12-05T11:00:00Z review=none labels=factory:attended" 0
pr closed false "" '[]'
expect "closed unmerged" "state=closed" 0
pr open true "" '[]'
expect "draft" "state=draft" 0
pr open false "" '[]'
wf '[{"status":"completed","conclusion":"skipped","updated_at":"t0"}]'
cr '[]'
expect "draft-time skips are not CI" "state=ci-none" 0
wf '[{"status":"completed","conclusion":"success","updated_at":"t0"}]'
cr '[{"id":1,"name":"Go","status":"completed","conclusion":"skipped"},{"id":2,"name":"Read draft state","status":"completed","conclusion":"success"}]'
expect "a draft-state read alone is not CI" "state=ci-none" 0
cr '[]'
wf '[{"status":"completed","conclusion":"skipped","updated_at":"t0"},{"status":"in_progress","conclusion":null,"run_started_at":"2026-12-05T12:00:00Z","updated_at":"t1"}]'
expect "a run still going" "state=ci-running sha=abcdef01 since=2026-12-05T12:00:00Z" 0
wf '[{"status":"completed","conclusion":"success","run_started_at":"s","updated_at":"2026-12-05T12:30:00Z"}]'
cr '[{"id":1,"name":"Go","status":"completed","conclusion":"failure"},{"id":2,"name":"Go","status":"completed","conclusion":"success"}]'
marker clean abcdef0
expect "a passing re-run supersedes the failure" "state=ci-green sha=abcdef01 since=2026-12-05T12:30:00Z review=clean" 0
cr '[{"id":3,"name":"Go","status":"completed","conclusion":"failure"}]'
marker findings abcdef0
expect "red with findings" "state=ci-red sha=abcdef01 since=2026-12-05T12:30:00Z review=findings" 0
marker clean 9999999
cr '[{"id":4,"name":"Go","status":"completed","conclusion":"success"}]'
expect "a review of another commit is stale" "review=stale" 0
printf '[{"user":{"login":"someone","type":"User"},"body":"<!-- claude-review v1 outcome=clean sha=abcdef0 -->"}]' \
  >"$fix/repos_acme_widget_issues_7_comments_per_page_100.json"
expect "a marker a person posted is not a review" "review=none" 0
rm -f "$p"
expect "an unreadable PR is exit 3" "cannot read" 3
expect_usage() { local rc; "$script" "$@" >/dev/null 2>&1; rc=$?; [ "$rc" = 2 ] && echo "ok   [usage: $*]" || { echo "FAIL [usage: $*] exit $rc"; fails=$((fails + 1)); }; }
expect_usage acme 7
expect_usage acme/widget x

[ "$fails" -eq 0 ] && echo "check-pr-state: all checks passed" || { echo "check-pr-state: $fails failed"; exit 1; }
