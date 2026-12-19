#!/bin/bash
# scripts/ci/suite-times.sh linux|macos EVENTS: writes OS's column of scripts/ci/suite-times.txt (scripts/ci/shard.sh's
# weights) from EVENTS, the JSON event stream of a core run made one test at a time, so each test's started-to-ended is
# its own time and not its wait for a place (docs/process/v2-server-ci.md, "Reading a run's test times"):
#
#   SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=1 bash scripts/test.sh --filter 'PIECE' --skip PageCheckTests \
#       --event-stream-output-path EVENTS --experimental-event-stream-version 0
#
# in pieces of under 15 minutes each (PIECE a target, or a range of its suites), so the heavy slot isn't held long: a whole
# core run one test at a time takes about 45 minutes on a 12-core Mac. Run this once a piece; each fills its suites.
# A top-level suite's time is the sum of its tests' own times; a suite every test of which was skipped there gets `-`
# (it doesn't run on OS); the other column is kept as it was (`-` for a suite new to the file). The header is kept. Its
# order: by suite. TIMES=FILE writes another file (this script's own tests).
set -uo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
times=${TIMES:-scripts/ci/suite-times.txt}
os=${1:-} events=${2:-}
case $os in linux) column=2 ;; macos) column=3 ;; *) echo "scripts/ci/suite-times.sh linux|macos EVENTS"; exit 2 ;; esac
[[ -r $events ]] || { echo "suite-times: can't read $events"; exit 2; }
command -v jq > /dev/null || { echo "suite-times: needs jq"; exit 2; }

# "SUITE<TAB>SECONDS" (or "-" when it ran nothing), from the stream's started, ended and skipped events of test
# functions (an id with "(": Target.Suite/name(…)/File.swift:L:C).
measured=$(jq -R -r 'fromjson? | select(.kind == "event") | .payload | select(.kind == "testStarted" or .kind == "testEnded" or .kind == "testSkipped")
                  | select((.testID // "") | test("\\(")) | [.kind, .testID, (.instant.absolute | tostring)] | @tsv' "$events" | awk -F'\t' '
    { split($2, part, "/"); suite = part[1]; suites[suite] = 1 }
    $1 == "testStarted" { start[$2] = $3 }
    $1 == "testEnded" && ($2 in start) { total[suite] += $3 - start[$2]; ran[suite] = 1 }
    END { for (s in suites) if (ran[s]) printf "%s\t%.1f\n", s, total[s]; else printf "%s\t-\n", s }
') || { echo "suite-times: can't read $events as an event stream"; exit 2; }
[[ -n $measured ]] || { echo "suite-times: no test in $events"; exit 2; }

{
    [[ -r $times ]] && grep -E '^[[:space:]]*(#|$)' "$times"
    awk -v column="$column" '
        NR == FNR { split($0, f, "\t"); new[f[1]] = f[2]; next }
        /^[[:space:]]*(#|$)/ { next }
        NF == 3 { old[$1] = $0; linux[$1] = $2; macos[$1] = $3 }
        END {
            for (s in new) { if (!(s in linux)) { linux[s] = "-"; macos[s] = "-" } }
            for (s in linux) {
                l = linux[s]; m = macos[s]
                if (s in new) { if (column == 2) l = new[s]; else m = new[s] }
                printf "%s  %s  %s\n", s, l, m
            }
        }
    ' <(printf '%s\n' "$measured") <([[ -r $times ]] && cat "$times") | sort
} > "$times.new" && mv "$times.new" "$times"
echo "suite-times: $(grep -c . <<< "$measured") suites measured on $os into $times"
