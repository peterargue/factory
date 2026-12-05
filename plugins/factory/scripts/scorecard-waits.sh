#!/usr/bin/env bash
# How long driven work waited on its owner in one week, read from project maps'
# run logs. scorecard.sh --maps calls it; it also runs alone.
#
#   scorecard-waits.sh --since ISO --until ISO [--owner NAME] MAP.md...
#
# Each MAP.md is a `Project map` document's markdown, saved by the caller (only a
# Claude session can read Linear). The `## Run log` lines it reads are the ones
# drive-project and prep-queue write (format in reference/project-map.md):
#
#   * <time> <run>: parked <issue> on <who> | <question>
#   * <time> <run>: unparked <issue> | <answer>
#   * <time> <run>: default <issue> | <question> -> <choice> (<PR>)
#   * <time> <run>: veto <issue> | <default> -> <follow-up PR>
#   * <time> <run>: queued <issue> | <n> questions answered
#   * <time> <run>: started | <action> | <outcome> | ended    (an action "idle: <why>")
#
# <time> is "2026-12-05T15:00Z", "2026-12-05T15:00:00Z" or "2026-12-05 15:00 UTC".
#
# Prints one JSON object (all hours rounded to 0.1, all counts in [since, until)):
#
#   parked_owner_hours   Issue-hours parked on the owner, overlapping the window. A park
#                        is on the owner when <who> is "owner" or contains --owner.
#                        A park with no unpark yet runs to --until.
#   parked_other_hours   The same for parks on anyone or anything else.
#   longest_park_hours   The longest single owner park overlapping the window, in full.
#   parks                Parks that started in the window (questions asked mid-build).
#   prep_questions       Questions answered in prep sessions (sum over `queued` lines).
#   queued               Issues queued by prep in the window.
#   defaults, vetoes     Defaults taken, and how many the owner vetoed.
#   idle_hours           Hours the driver sat idle, from an idle run to the next run
#                        that was not idle (or --until), split by its reason:
#                        {queue_empty, all_parked, other}.
#   maps                 How many maps were read.
#
# Exit codes: 0 printed; 2 usage problem.

set -uo pipefail

die() { echo "scorecard-waits: $*" >&2; exit 2; }
since="" until="" owner=""
files=()
while [ $# -gt 0 ]; do
  case $1 in
    --since) since=${2-}; shift 2 ;;
    --until) until=${2-}; shift 2 ;;
    --owner) owner=${2-}; shift 2 ;;
    -h|--help) sed -n '2,/^$/p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown argument '$1' (see --help)" ;;
    *) files+=("$1"); shift ;;
  esac
done
command -v jq >/dev/null 2>&1 || die "jq is not on PATH."
[ -n "$since" ] && [ -n "$until" ] || die "--since and --until are required."
for f in "${files[@]}"; do [ -f "$f" ] || die "$f is not a file."; done

# Run-log lines of every map, each prefixed with its map's index so parks pair
# within one map only.
lines() {
  local i=0 f
  for f in "${files[@]}"; do
    awk -v m="$i" '/^## /{inlog = ($0 ~ /^## Run log/); next} inlog && /^\* /{print m "\t" $0}' "$f"
    i=$((i + 1))
  done
}

lines | jq -R -s --arg s "$since" --arg u "$until" --arg owner "$owner" --argjson maps "${#files[@]}" '
  def epoch: sub("\\.[0-9]+"; "") | fromdateiso8601;
  def hours: . / 3600 | . * 10 | round / 10;
  ($s | epoch) as $S | ($u | epoch) as $U
  | [ split("\n")[] | select(length > 0)
      | capture("^(?<map>[0-9]+)\t\\* (?<d>[0-9]{4}-[0-9]{2}-[0-9]{2})[T ](?<hm>[0-9]{2}:[0-9]{2})(?<sec>:[0-9]{2})?(Z| UTC)? +(?<run>[^ :]+): (?<rest>.*)$")
      | . + {t: ("\(.d)T\(.hm)\(.sec // ":00")Z" | epoch)} ]
  | sort_by(.t) as $ev
  | def kind($k): [$ev[] | select(.rest | startswith($k + " "))];
    def issue: .rest | capture("^[a-z]+ (?<i>[^ |]+)").i;
    def inwin: .t >= $S and .t < $U;
    def overlap($a; $b): ([([$b, $U] | min) - ([$a, $S] | max), 0] | max);
    # Each park, closed by the first unpark of the same issue in the same map after it.
    [ kind("parked")[] as $p
      | ($p | issue) as $i
      | ($p.rest | capture(" on (?<w>[^|]+?) *(\\||$)").w // "") as $who
      | ([kind("unparked")[] | select(.map == $p.map and (issue) == $i and .t >= $p.t)] | first | .t) as $end
      | { start: $p.t, end: ($end // $U), started_in: ($p | inwin),
          owner: (($who | ascii_downcase) == "owner"
                  or ($owner != "" and ($who | ascii_downcase | contains($owner | ascii_downcase)))) } ] as $parks
    # Idle streaks: from the first idle run to the next run in that map that was not idle.
    | ([ $ev[] | select(.rest | test("^started \\|.*\\| *ended *$"))
        | . + {idle: (.rest | split("|")[1] | ltrimstr(" ") | startswith("idle")),
               why: (.rest | split("|")[1] | ascii_downcase)} ]
      | group_by(.map)
      | map(reduce (.[], {t: $U, idle: false, last: true}) as $r ({open: null, out: []};
          if $r.idle then (if .open == null then .open = $r else . end)
          elif .open != null then
            .out += [{ hours: overlap(.open.t; $r.t),
                       why: (if (.open.why | test("queue empty|no queued")) then "queue_empty"
                             elif (.open.why | test("parked")) then "all_parked" else "other" end) }]
            | .open = null
          else . end) | .out)
      | add // []) as $idle
    | {
        parked_owner_hours: ([$parks[] | select(.owner) | overlap(.start; .end)] | add // 0 | hours),
        parked_other_hours: ([$parks[] | select(.owner | not) | overlap(.start; .end)] | add // 0 | hours),
        longest_park_hours: ([$parks[] | select(.owner and overlap(.start; .end) > 0) | .end - .start] | max // 0 | hours),
        parks: ([$parks[] | select(.started_in)] | length),
        prep_questions: ([kind("queued")[] | select(inwin) | (.rest | capture("\\| *(?<n>[0-9]+) question").n // "0" | tonumber)] | add // 0),
        queued: ([kind("queued")[] | select(inwin)] | length),
        defaults: ([kind("default")[] | select(inwin)] | length),
        vetoes: ([kind("veto")[] | select(inwin)] | length),
        idle_hours: {
          queue_empty: ([$idle[] | select(.why == "queue_empty") | .hours] | add // 0 | hours),
          all_parked: ([$idle[] | select(.why == "all_parked") | .hours] | add // 0 | hours),
          other: ([$idle[] | select(.why == "other") | .hours] | add // 0 | hours) },
        maps: $maps
      }'
