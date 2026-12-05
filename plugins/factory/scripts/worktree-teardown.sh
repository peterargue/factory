#!/usr/bin/env bash
# Tear down a worktree the factory made: its dev state, the worktree, any leftover folder.
#
#   ${CLAUDE_PLUGIN_ROOT}/scripts/worktree-teardown.sh <worktree path>
#
# Routine cleanup after a gate or a merge used to stall: the auto-mode guard reads
# `make db-destroy` and a folder delete as destructive and refuses them. This script
# is the one command the owner pre-approves instead (an allow rule for this script,
# listed as a standing approval in FACTORY.md), so it refuses anything that is not
# plainly a factory worktree with nothing to lose:
#
#   - the path must be a linked worktree of the repo the caller is in (never the main
#     checkout) and sit directly in the folder FACTORY.md `worktrees.path` names;
#   - tracked files must match HEAD (no uncommitted work);
#   - HEAD must be reachable from a remote branch (no unpushed commits), or be detached
#     at a commit the remote has.
#
# Then, in order: FACTORY.md `commands.teardown` from `commands.cwd` inside the worktree
# (skipped when `none`); `git worktree remove --force` (ignored build output such as
# node_modules does not block it); delete the folder if anything is left (macOS .DS_Store
# writes leave some); `git worktree prune`.
#
# Exit codes: 0 removed; 1 refused (reason on stderr); 2 usage or setup error;
# 3 the teardown command failed (the worktree is left in place).

set -uo pipefail

die() { local code=$1; shift; echo "worktree-teardown: $*" >&2; exit "$code"; }

[ $# -eq 1 ] || die 2 "usage: worktree-teardown.sh <worktree path>"
case $1 in -h|--help) sed -n '2,24p' "$0"; exit 0 ;; esac
target=$1

[ -d "$target" ] || die 1 "$target is not a directory."
target=$(cd "$target" && pwd -P) || die 2 "cannot resolve $target."

# The main checkout, from the target's own common git dir.
common=$(git -C "$target" rev-parse --path-format=absolute --git-common-dir 2>/dev/null) \
  || die 1 "$target is not a git worktree."
main=$(cd "$common/.." && pwd -P) || die 2 "cannot resolve the main checkout of $target."
[ "$target" != "$main" ] || die 1 "$target is the main checkout, not a linked worktree."

listed=$(git -C "$main" worktree list --porcelain | sed -n 's/^worktree //p' \
  | while IFS= read -r p; do [ -d "$p" ] && (cd "$p" && pwd -P); done)
printf '%s\n' "$listed" | grep -qxF "$target" || die 1 "$target is not a worktree of $main."

factory_md="$main/FACTORY.md"
[ -f "$factory_md" ] || die 2 "$factory_md is missing; this repo has not joined the factory."
factory_value() {
  sed -n "s/^[[:space:]]*$1:[[:space:]]*//p" "$factory_md" | head -1 \
    | sed 's/[[:space:]]\{1,\}#.*$//; s/[[:space:]]*$//'
}

# worktrees.path is like `.claude/worktrees/<token>`: the folder is everything before <.
pattern=$(sed -n '/^worktrees:/,/^[^[:space:]]/s/^[[:space:]]*path:[[:space:]]*//p' "$factory_md" \
  | head -1 | sed 's/[[:space:]]\{1,\}#.*$//; s/[[:space:]]*$//')
[ -n "$pattern" ] || die 2 "FACTORY.md has no worktrees.path."
case $pattern in *'<'*) ;; *) die 2 "FACTORY.md worktrees.path ($pattern) has no <token> part." ;; esac
parent_rel=${pattern%%<*}
parent_rel=${parent_rel%/}
case $parent_rel in /*) parent=$parent_rel ;; *) parent=$main/$parent_rel ;; esac
[ -d "$parent" ] || die 1 "the worktree folder $parent does not exist."
parent=$(cd "$parent" && pwd -P)
[ "$(dirname "$target")" = "$parent" ] || die 1 "$target is not directly in $parent (FACTORY.md worktrees.path)."

git -C "$target" diff --quiet HEAD -- 2>/dev/null \
  || die 1 "$target has uncommitted changes to tracked files; commit or discard them first."

head=$(git -C "$target" rev-parse HEAD) || die 2 "cannot read HEAD in $target."
if [ -z "$(git -C "$target" branch -r --contains "$head" 2>/dev/null)" ]; then
  die 1 "$target's HEAD (${head:0:8}) is on no remote branch; push it or discard it first."
fi

teardown=$(factory_value teardown)
cwd=$(sed -n '/^commands:/,/^[^[:space:]]/s/^[[:space:]]*cwd:[[:space:]]*//p' "$factory_md" \
  | head -1 | sed 's/[[:space:]]\{1,\}#.*$//; s/[[:space:]]*$//')
if [ -n "$teardown" ] && [ "$teardown" != none ]; then
  echo "worktree-teardown: $teardown (in ${cwd:-.} of $target)"
  ( cd "$target/${cwd:-.}" && bash -c "$teardown" ) || die 3 "the teardown command failed; $target is left in place."
fi

git -C "$main" worktree remove --force "$target" 2>/dev/null || true
if [ -e "$target" ]; then
  rm -rf -- "$target" || die 2 "cannot delete the leftover folder $target."
fi
git -C "$main" worktree prune
echo "worktree-teardown: removed $target"
