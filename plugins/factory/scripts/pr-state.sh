#!/usr/bin/env bash
# One read-only line describing where a pull request really stands, for a session
# that has no checkout of the repo: the stall watcher (skills/watch-threads) uses it
# to check what a quiet thread says it is waiting on.
#
#   pr-state.sh <owner>/<repo> <n>
#
# Prints one line of key=value pairs and exits 0 when it could read the PR:
#
#   state=<merged|closed|draft|ci-none|ci-running|ci-red|ci-green> sha=<8> since=<ISO>
#     review=<clean|findings|stale|none> labels=<comma list>
#
#   merged / closed   the PR is over; `since` is when
#   draft             CI skips drafts; nothing is running
#   ci-none           ready, but no workflow run has actually run on the head yet
#   ci-running        a run on the head is still going; `since` is when it started
#   ci-red / ci-green every run on the head finished; `since` is when the last one did
#   review            the last claude-review marker: clean, findings, stale (it names
#                     another commit) or none
#
# Exit 2 on usage, 3 when GitHub could not be read (never treat that as settled).
# REST only (`gh api`): cloud sessions get 403 on GraphQL. PR_STATE_GH overrides gh
# (tests only). It writes nothing and never sleeps.

set -uo pipefail
gh_bin=${PR_STATE_GH:-gh}
die() { local c=$1; shift; echo "pr-state: $*" >&2; exit "$c"; }

slug=${1-}; n=${2-}
case $slug in */*) ;; *) die 2 "usage: pr-state.sh <owner>/<repo> <pr-number>" ;; esac
case $n in ''|*[!0-9]*) die 2 "usage: pr-state.sh <owner>/<repo> <pr-number>" ;; esac
command -v jq >/dev/null 2>&1 || die 2 "jq is not on PATH."

api() { "$gh_bin" api "$@"; }

pr=$(api "repos/$slug/pulls/$n" 2>/dev/null) || die 3 "cannot read $slug#$n."
printf '%s' "$pr" | jq -e .number >/dev/null 2>&1 || die 3 "unexpected response for $slug#$n."
sha=$(printf '%s' "$pr" | jq -r .head.sha)
labels=$(printf '%s' "$pr" | jq -r '[.labels[]?.name] | join(",")')

out() { # <state> <since>
  local review marker m_sha m_out
  marker=$(api "repos/$slug/issues/$n/comments?per_page=100" --paginate \
             --jq '.[] | select(.user.type? == "Bot") | .body | select(contains("<!-- claude-review v1"))' 2>/dev/null \
           | grep -o '<!-- claude-review v1[^>]*' | tail -1)
  if [ -z "$marker" ]; then review=none
  else
    m_sha=$(printf '%s' "$marker" | sed -n 's/.*sha=\([0-9a-f]*\).*/\1/p')
    m_out=$(printf '%s' "$marker" | sed -n 's/.*outcome=\([a-z-]*\).*/\1/p')
    if [ -n "$m_sha" ] && [ "${sha#"$m_sha"}" = "$sha" ]; then review=stale
    elif [ "$m_out" = clean ]; then review=clean
    else review=findings; fi
  fi
  echo "state=$1 sha=${sha:0:8} since=${2:-unknown} review=$review labels=${labels:-none}"
  exit 0
}

if [ "$(printf '%s' "$pr" | jq -r .state)" = closed ]; then
  merged=$(printf '%s' "$pr" | jq -r '.merged_at // empty')
  [ -n "$merged" ] && out merged "$merged"
  out closed "$(printf '%s' "$pr" | jq -r '.closed_at // empty')"
fi
[ "$(printf '%s' "$pr" | jq -r .draft)" = true ] && out draft "$(printf '%s' "$pr" | jq -r '.updated_at // empty')"

runs=$(api "repos/$slug/actions/runs?head_sha=$sha&per_page=100" 2>/dev/null) || die 3 "cannot read workflow runs for ${sha:0:8}."
checks=$(api "repos/$slug/commits/$sha/check-runs?per_page=100" 2>/dev/null) || die 3 "cannot read checks for ${sha:0:8}."

# Same rules as pr-cycle.sh: draft-time skips do not count, the latest run of each
# check name wins, and settled means every real run completed.
real=$(printf '%s' "$runs" | jq '[.workflow_runs[] | select(.conclusion != "skipped")]')
[ "$(printf '%s' "$real" | jq length)" -eq 0 ] && out ci-none ""
# A draft-time run whose one real job read the draft state is not CI either.
if printf '%s' "$checks" | jq -e '[.check_runs[]] | group_by(.name) | map(max_by(.id))
  | any(.[]; .name == "Read draft state" and .conclusion == "success")
    and all(.[]; .name == "Read draft state" or .conclusion == "skipped")' >/dev/null \
  && printf '%s' "$real" | jq -e 'all(.[]; .status == "completed")' >/dev/null; then
  out ci-none ""
fi
going=$(printf '%s' "$real" | jq '[.[] | select(.status != "completed")]')
if [ "$(printf '%s' "$going" | jq length)" -gt 0 ]; then
  out ci-running "$(printf '%s' "$going" | jq -r '[.[] | (.run_started_at // .created_at)] | min')"
fi
pending=$(printf '%s' "$checks" | jq '[.check_runs[]] | group_by(.name) | map(max_by(.id)) | [.[] | select(.status != "completed")] | length')
[ "$pending" -gt 0 ] && out ci-running "$(printf '%s' "$real" | jq -r '[.[] | (.run_started_at // .created_at)] | min')"
red=$(printf '%s' "$checks" | jq '[.check_runs[]] | group_by(.name) | map(max_by(.id))
  | [.[] | select(.conclusion != "success" and .conclusion != "neutral" and .conclusion != "skipped")] | length')
last=$(printf '%s' "$real" | jq -r '[.[] | .updated_at] | max')
[ "$red" -gt 0 ] && out ci-red "$last"
out ci-green "$last"
