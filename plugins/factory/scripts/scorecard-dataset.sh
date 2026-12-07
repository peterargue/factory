#!/usr/bin/env bash
# Turn saved scorecard.sh outputs into the two files the scorecard dashboard reads.
#
#   scorecard-dataset.sh weeks <week.json>...   one row per week, oldest first
#   scorecard-dataset.sh prs   <week.json>...   one row per merged PR, newest first
#
# Each file is one `scorecard.sh` output, or a file this script made before (the
# dashboard's current file): its rows are kept for every week no scorecard.sh output
# given here covers, so a run that can only see the dashboard still keeps the history.
# Prints `{rows, meta}` JSON: `meta` says which script made the rows, so a reader of
# the dashboard can trace the numbers. scorecard.sh marks a week under 7 days partial.
set -euo pipefail
mode=${1-}; shift || true
case $mode in weeks|prs) ;; *) echo "usage: scorecard-dataset.sh weeks|prs <week.json>..." >&2; exit 2 ;; esac
[ $# -gt 0 ] || { echo "scorecard-dataset: no week files given" >&2; exit 2; }

jq -s --arg mode "$mode" '
  def wk: .since[0:10];
  (map(select(has("rows")) | .rows[]) ) as $kept
  | map(select(has("rows") | not)) as $runs
  | ($runs | map(wk)) as $fresh
  | ($kept | map(select(.week as $w | $fresh | index($w) | not)))  as $old
  | $runs |
  if $mode == "weeks" then
    { rows: ($old + (sort_by(.since) | map(.metrics as $m | {
        week: wk, week_end: .until[0:10], partial: (.partial // false), repo,
        prs_merged: $m.prs_merged, into_default: $m.into_default,
        first_pass_rate: $m.first_pass_ci.rate, first_pass_passed: $m.first_pass_ci.passed, first_pass_of: $m.first_pass_ci.of,
        findings_total: $m.review_findings.total, findings_per_pr: $m.review_findings.per_pr,
        prs_with_findings: $m.review_findings.prs_with_findings,
        rework_total: $m.rework_pushes.total, rework_per_pr: $m.rework_pushes.per_pr,
        prs_with_rework: $m.rework_pushes.prs_with_rework,
        asks: $m.asks_of_owner.asks, ask_median_wait_hours: $m.asks_of_owner.median_wait_hours,
        threads_read: $m.asks_of_owner.threads_read,
        usage_hits: $m.usage_window_hits.total,
        sessions: $m.tokens.sessions, sessions_started_before: $m.tokens.sessions_started_before,
        tokens_input: $m.tokens.input, tokens_output: $m.tokens.output,
        tokens_cache_read: $m.tokens.cache_read, tokens_cache_write: $m.tokens.cache_write,
        cache_hit_rate: $m.tokens.cache_hit_rate, cost_usd_list: $m.tokens.cost_usd_list,
        peak_window_utilization: $m.tokens.peak_window_utilization,
        # Which sessions the token numbers cover, and the cost of each project in them.
        token_scope: (if $m.tokens == null then null
                      elif ($m.tokens.sources // [] | index("usage-service")) != null then "all projects"
                      else "one project, saved threads" end),
        cost_usd_by_project: (if $m.tokens.by_project == null then null else
          [$m.tokens.by_project | to_entries | sort_by(-.value.cost_usd_list)[]
           | "\(.key) $\(.value.cost_usd_list | round)"] | join(", ") end),
        parked_owner_hours: $m.waits_on_owner.parked_owner_hours,
        longest_park_hours: $m.waits_on_owner.longest_park_hours,
        parks_mid_build: $m.waits_on_owner.parks, prep_questions: $m.waits_on_owner.prep_questions,
        defaults_taken: $m.waits_on_owner.defaults, defaults_vetoed: $m.waits_on_owner.vetoes,
        idle_hours_queue_empty: $m.waits_on_owner.idle_hours.queue_empty,
        idle_hours_all_parked: $m.waits_on_owner.idle_hours.all_parked })) | sort_by(.week)),
      meta: [{label: "Made by", value: "peterargue/factory plugins/factory/scripts/scorecard.sh, one run per week"},
             {label: "Definitions", value: "scorecard.sh --help"}] }
  else
    { rows: ($old + [.[] | wk as $w | .prs[] | {
        week: $w, number, title, base, merged_at,
        first_pass, failed_first: (.failed_first | join(", ")), rework_pushes, findings, findings_rounds }]
        | sort_by(.merged_at) | reverse),
      meta: [{label: "Made by", value: "peterargue/factory plugins/factory/scripts/scorecard.sh, one run per week"}] }
  end' "$@"
