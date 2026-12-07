#!/usr/bin/env bash
# Fixture-test hooks/deny-stale-pr.sh in a throwaway repo with its own origin: what it
# refuses without a merge queue (a head behind its base) and with one (FACTORY.md
# ci.merge_queue: only a conflict with the base, or a review workflow that differs
# from the default branch's). Real git and jq; nothing else.
#
# What must hold, because each is a "no" that could quietly become a "yes":
#   - without a queue, a head behind its base is denied and a current one allowed
#   - with a queue, behind-but-clean is allowed, a conflict with the base is denied,
#     a stale review workflow is denied with the default branch named (and the
#     feature branch, when the base is one), and an unknown origin/<default> denies
#   - no FACTORY.md: the hook stays out of the way
#
#   tests/check-deny-stale-pr.sh

set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../plugins/factory" && pwd)"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0

# The hook finds its scripts beside it, as in the installed plugin.
plugin="$work/plugin"
mkdir -p "$plugin/hooks" "$plugin/scripts"
cp "$here/hooks/deny-stale-pr.sh" "$plugin/hooks/"
cp "$here/scripts/"*.sh "$plugin/scripts/"
hook="$plugin/hooks/deny-stale-pr.sh"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
git init -q --bare "$work/origin.git"
repo="$work/repo"
git init -q -b main "$repo"
export CLAUDE_PROJECT_DIR="$repo"
cd "$repo" || exit 2
cat >"$work/FACTORY.base" <<'EOF'
repo:
  github: acme/widget
  default_branch: main
ci:
  review_workflow: .github/workflows/claude-review.yml   # the thin caller
EOF
cp "$work/FACTORY.base" FACTORY.md
mkdir -p .github/workflows
echo 'review: v1' >.github/workflows/claude-review.yml
echo shared >shared.txt
git add -A && git commit -qm init
git remote add origin "$work/origin.git" && git push -q origin main
git switch -qc work && echo w >w.txt && git add w.txt && git commit -qm w && git push -q -u origin work 2>/dev/null

queue_key() { cp "$work/FACTORY.base" FACTORY.md; printf '  merge_queue: { label: queue, pre_queue: true }\n' >>FACTORY.md; }
no_queue_key() { cp "$work/FACTORY.base" FACTORY.md; }
on_main() { # <file> <content>: write it on main, push, come back to work
  git switch -q main && printf '%s\n' "$2" >"$1" && git add "$1" && git commit -qm "main: $1" \
    && git push -q origin main && git switch -q work
}

check() { # label command want(allow|deny) [text the reason must contain]
  local out got=allow
  out=$(jq -n --arg c "$2" --arg d "$repo" '{cwd:$d,tool_input:{command:$c}}' | "$hook" 2>&1)
  printf '%s' "$out" | grep -q '"permissionDecision":"deny"' && got=deny
  if [ "$got" != "$3" ]; then
    echo "FAIL [$1] $got, want $3"; printf '    %s\n' "$out"; fails=$((fails + 1)); return
  fi
  if [ -n "${4-}" ] && ! printf '%s' "$out" | jq -r .hookSpecificOutput.permissionDecisionReason | grep -q -- "$4"; then
    echo "FAIL [$1] the reason does not say '$4'"; printf '    %s\n' "$out"; fails=$((fails + 1)); return
  fi
  echo "ok   [$1]"
}
create="gh pr create --base main --head work --title t --body b"

# --- without a queue: behind is stale ------------------------------------------
check "current with its base" "$create" allow
on_main shared.txt more
git fetch -q origin
check "behind its base, no queue" "$create" deny "behind origin/main"

# --- with a queue: behind is fine; conflicts and a stale review file are not -----
queue_key
check "behind but clean, with a queue" "$create" allow
echo w2 >>w.txt && git commit -qm w2 w.txt && git push -q
on_main w.txt main
git fetch -q origin
check "a conflict with the base, with a queue" "$create" deny "conflicts with origin/main"
check "...and the remedy merges the base" "$create" deny "git merge origin/main"
no_queue_key
check "the same conflict without a queue is still 'behind'" "$create" deny "behind origin/main"
queue_key
git merge -q -X theirs --no-edit origin/main >/dev/null && git push -q
check "a resolved conflict, with a queue" "$create" allow
on_main .github/workflows/claude-review.yml 'review: v2'
git fetch -q origin
check "a review workflow older than main's, with a queue" "$create" deny "claude-review.yml"
check "...names merging main" "$create" deny "git merge origin/main"
# A feature base: the remedy goes through the feature branch.
git push -q origin work:feature/x
check "a stale review workflow, onto a feature branch" "gh pr create --base feature/x --head work" deny "into feature/x"
git update-ref -d refs/remotes/origin/main
check "an unknown origin/main fails closed, with a queue" "gh pr create --base feature/x --head work" deny "git fetch origin main"
git fetch -q origin
git merge -q --no-edit origin/main && git push -q
check "current review workflow, with a queue" "$create" allow
# The branch edits the review workflow itself: a fix to the reviewer, not a stale copy.
printf 'review: v2\nbranch: edit\n' >.github/workflows/claude-review.yml && git commit -qam "edit the reviewer" && git push -q
check "a branch that edits the review workflow itself, with a queue" "$create" allow
# ...but not once main has changed it again since: then the copy is stale as well
# (main edits the other end of the file, so the two do not conflict).
on_main .github/workflows/claude-review.yml "$(printf 'main: edit\nreview: v2')"
git fetch -q origin
check "an edited review workflow that main has since changed" "$create" deny "claude-review.yml"
git merge -q --no-edit origin/main && git push -q
check "...and allowed again once main is merged in" "$create" allow

# --- not a factory repo -----------------------------------------------------------
mv FACTORY.md "$work/FACTORY.away"
check "no FACTORY.md" "gh pr create --base nope" allow

if [ "$fails" -gt 0 ]; then echo "check-deny-stale-pr: $fails failure(s)" >&2; exit 1; fi
echo "check-deny-stale-pr: all checks passed"
