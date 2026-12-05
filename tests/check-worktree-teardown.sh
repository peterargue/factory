#!/usr/bin/env bash
# Fixture-test worktree-teardown.sh: it removes a factory worktree, and refuses
# everything else. Each refusal is a "no" that must not quietly become a "yes",
# since the owner pre-approves this script so auto mode stops asking.
#
#   tests/check-worktree-teardown.sh

set -uo pipefail

script=$(cd -- "$(dirname -- "$0")/../plugins/factory/scripts" && pwd -P)/worktree-teardown.sh
[ -x "$script" ] || { echo "check-worktree-teardown: $script is missing or not executable" >&2; exit 2; }

work=$(mktemp -d) || exit 2
trap 'rm -rf "$work"' EXIT
fails=0
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t

git init -q --bare "$work/origin.git"
repo=$work/repo
git init -q -b main "$repo"
cat >"$repo/FACTORY.md" <<'EOF'
worktrees:
  path: .claude/worktrees/<token>   # comment
commands:
  cwd: .
  teardown: touch "$TEARDOWN_MARK"/ran-$(basename "$PWD")
EOF
printf 'x\n' >"$repo/a.txt"
printf '.claude/\n' >"$repo/.gitignore"
git -C "$repo" add -A && git -C "$repo" commit -qm init
git -C "$repo" remote add origin "$work/origin.git"
git -c push.negotiate=false -C "$repo" push -q origin main
mkdir -p "$repo/.claude/worktrees" "$work/marks"
export TEARDOWN_MARK=$work/marks

expect() { # expect <want exit> <label> <path>
  local want=$1 label=$2 path=$3 got
  ( cd "$repo" && "$script" "$path" ) >"$work/out" 2>&1; got=$?
  if [ "$got" -ne "$want" ]; then
    echo "FAIL: $label: exit $got, want $want"; sed 's/^/  /' "$work/out"; fails=$((fails+1))
  else
    echo "ok: $label"
  fi
}

# A clean detached worktree at a pushed commit is removed, teardown ran first.
git -C "$repo" worktree add -q --detach "$repo/.claude/worktrees/tai-1" main
mkdir -p "$repo/.claude/worktrees/tai-1/node_modules"; touch "$repo/.claude/worktrees/tai-1/.DS_Store"
expect 0 "removes a clean factory worktree" "$repo/.claude/worktrees/tai-1"
[ ! -e "$repo/.claude/worktrees/tai-1" ] || { echo "FAIL: folder left behind"; fails=$((fails+1)); }
[ -e "$work/marks/ran-tai-1" ] || { echo "FAIL: teardown command did not run"; fails=$((fails+1)); }
git -C "$repo" worktree list | grep -q tai-1 && { echo "FAIL: worktree still listed"; fails=$((fails+1)); }

# Refusals.
expect 1 "refuses the main checkout" "$repo"

git -C "$repo" worktree add -q --detach "$work/elsewhere" main
expect 1 "refuses a worktree outside worktrees.path" "$work/elsewhere"
[ -d "$work/elsewhere" ] || { echo "FAIL: refused worktree was touched"; fails=$((fails+1)); }

mkdir -p "$repo/.claude/worktrees/plain"
expect 1 "refuses a folder that is not a worktree" "$repo/.claude/worktrees/plain"

git -C "$repo" worktree add -q --detach "$repo/.claude/worktrees/tai-2" main
printf 'changed\n' >"$repo/.claude/worktrees/tai-2/a.txt"
expect 1 "refuses uncommitted tracked changes" "$repo/.claude/worktrees/tai-2"

git -C "$repo" worktree add -q -b local-only "$repo/.claude/worktrees/tai-3" main
printf 'y\n' >"$repo/.claude/worktrees/tai-3/b.txt"
git -C "$repo/.claude/worktrees/tai-3" add b.txt && git -C "$repo/.claude/worktrees/tai-3" commit -qm unpushed
expect 1 "refuses unpushed commits" "$repo/.claude/worktrees/tai-3"
[ ! -e "$work/marks/ran-tai-3" ] || { echo "FAIL: teardown ran before a refusal"; fails=$((fails+1)); }

# A failing teardown leaves the worktree in place.
git -C "$repo" worktree add -q --detach "$repo/.claude/worktrees/tai-4" main
sed -i.bak 's/^  teardown: .*/  teardown: exit 4/' "$repo/FACTORY.md"
expect 3 "keeps the worktree when teardown fails" "$repo/.claude/worktrees/tai-4"
[ -d "$repo/.claude/worktrees/tai-4" ] || { echo "FAIL: worktree removed after a failed teardown"; fails=$((fails+1)); }

[ "$fails" -eq 0 ] && echo "check-worktree-teardown: all passed" || { echo "check-worktree-teardown: $fails failed"; exit 1; }
