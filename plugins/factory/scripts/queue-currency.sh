#!/usr/bin/env bash
# Is a head fit to open or mark ready when the repo lands PRs through a merge queue?
# Behind its base is fine there: the queue tests it on the latest base. Two things
# are not (design D5 of platform's land-prs-through-merge-queue):
#
#   1. It conflicts with origin/<base> (`git merge-tree --write-tree` exits 1). The
#      queue would only dequeue it after a wasted batch run.
#   2. Its review workflow differs from origin/<default>'s because <default> changed
#      it since the branch left. The review action refuses to run then, so the PR
#      would never be reviewed. A branch that edits the file itself, on an unchanged
#      <default> copy, is let through: that PR is a person's to merge either way.
#
#   queue-currency.sh <worktree> <head-rev> <head-label> <base> <default-branch> <review-workflow-path|none>
#
# Reads only refs already fetched; the caller fetches origin/<base> and
# origin/<default> first (pr-cycle.sh does; the hook, which never fetches, names the
# fetch in its refusal). Exit 0: fit. Exit 1: refused, the reason and remedy on
# stdout. Exit 2: cannot tell, the reason on stdout; callers fail closed on it.
# Shared by pr-cycle.sh (open, ready) and hooks/deny-stale-pr.sh, so the two
# cannot drift.

set -uo pipefail

[ $# -eq 6 ] || { echo "usage: queue-currency.sh <worktree> <head-rev> <head-label> <base> <default-branch> <review-workflow|none>"; exit 2; }
dir=$1 head=$2 label=$3 base=$4 main=$5 wf=$6

ref() { git -C "$dir" rev-parse --verify --quiet "refs/remotes/origin/$1^{commit}" 2>/dev/null; }
base_rev=$(ref "$base") || { echo "origin/$base is not a known ref in $dir. Fetch it first: git fetch origin $base"; exit 2; }
main_rev=$(ref "$main") || { echo "origin/$main is not a known ref in $dir, so the review workflow cannot be compared with it. Fetch it first: git fetch origin $main"; exit 2; }

rc=0
git -C "$dir" merge-tree --write-tree "$head" "$base_rev" >/dev/null 2>&1 || rc=$?
case $rc in
  0) ;;
  1) echo "$label conflicts with origin/$base, the branch this PR targets. Merge the base and resolve the conflict:

  git fetch origin $base
  git merge origin/$base
  # resolve, re-run the gate, then push

Being behind is fine here (the merge queue tests the PR on the latest base); a conflict is not."
     exit 1 ;;
  *) echo "cannot test $label against origin/$base for a conflict (git merge-tree exited $rc; it needs git 2.38 or later)."; exit 2 ;;
esac

[ -n "$wf" ] && [ "$wf" != none ] || exit 0
rc=0
git -C "$dir" diff --quiet "$head" "$main_rev" -- "$wf" 2>/dev/null || rc=$?
case $rc in
  0) exit 0 ;;
  1) ;;
  *) echo "cannot compare $wf between $label and origin/$main (git diff exited $rc)."; exit 2 ;;
esac

# A deliberate edit is not a stale copy: when origin/<default>'s file is unchanged
# since this branch left it, the difference is this branch's own change. The review
# refuses to run on such a PR whatever we do, so it is never reviewed automatically
# and `pr-cycle.sh merge` refuses it; a person merges it. Refusing it here as well
# would leave no way to open a fix to the review workflow at all.
fork=$(git -C "$dir" merge-base "$head" "$main_rev" 2>/dev/null) \
  && git -C "$dir" diff --quiet "$fork" "$main_rev" -- "$wf" 2>/dev/null && exit 0

if [ "$base" = "$main" ]; then
  echo "$label's $wf differs from origin/$main's, and the review does not run on a PR whose review workflow is out of date. Merge $main:

  git fetch origin $main
  git merge origin/$main
  # re-run the gate, then push"
elif git -C "$dir" diff --quiet "$base_rev" "$main_rev" -- "$wf" 2>/dev/null; then
  echo "$label's $wf differs from origin/$main's, and the review does not run on a PR whose review workflow is out of date. origin/$base already has $main's copy, so merge origin/$base into this branch:

  git fetch origin $base
  git merge origin/$base
  # re-run the gate, then push"
else
  echo "$label's $wf differs from origin/$main's, and the review does not run on a PR whose review workflow is out of date. Merge origin/$main into $base first (in its worktree: git merge origin/$main, push), then $base into this branch:

  git fetch origin $base
  git merge origin/$base
  # re-run the gate, then push

Merging $main straight into this branch would put $base's missing commits in this PR's diff."
fi
exit 1
