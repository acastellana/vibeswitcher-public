#!/bin/bash
# scripts/ci/shard.sh: how a core job (`VibeCoreTests|VibeNodeTests`) splits into N shards, each on a runner of its own:
# one more `swift test --skip` for shard K, added to whatever the job runs anyway (a full run's filter, a selected run's
# choice, the macOS runner's skips), so selection picks suites and the shards split them.
#
# Complete and exclusive by construction, whatever scripts/ci/suite-times.txt holds: shards 2..N each run an explicit
# list of top-level suites (`--skip '^(?!(LIST)(/|$))'`, everything not in it), and shard 1 runs everything the others
# don't (`--skip '^(LIST2|…|LISTN)(/|$)'`). A pattern ends at a `/` or at the id's end: swift test matches --skip against
# a suite declared with @Suite by its own id too (Target.Suite, no `/`), and a suite it skips takes its tests with it
# (2026-11-30: `(LIST)/` alone skipped MergeRunMacSleepTests whole in the shard that listed it). A suite no list names (a new one, a renamed one, a free test function) runs in shard 1,
# with nothing to edit; a suite in a list that no longer exists matches nothing. CIShardLintTests checks it with Swift's
# own regular expressions, the ones swift test reads these with.
#
# The lists: the suites of scripts/ci/suite-times.txt with a time on OS, longest first (then by name), each to the shard
# with the least time so far (the lowest number on a tie), shard 1 among them. Deterministic: every shard of a run
# computes the same lists from the same commit. A file it can't read, or no line for OS, leaves every list empty: shard 1
# runs everything and the others nothing, unbalanced but complete.
#
#   shard.sh skip OS K N      the --skip pattern of shard K of N on OS (linux or macos)
#   shard.sh list OS K N      the suites shard K runs by name, one a line (shard 1: also every suite no list names)
#   shard.sh show OS N        each shard's suites and seconds, from the file
#
# TIMES=FILE reads another file (this script's own tests).
set -uo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
times=${TIMES:-scripts/ci/suite-times.txt}

# "SHARD<TAB>SUITE<TAB>TENTHS" for every suite with a time on $1, over $2 shards.
assign() {
    local column
    case $1 in linux) column=2 ;; macos) column=3 ;; *) return 2 ;; esac
    [[ -r $times ]] || return 0
    awk -v column="$column" '
        /^[[:space:]]*(#|$)/ { next }
        NF == 3 && $1 ~ /^[A-Za-z_][A-Za-z0-9_]*\.[A-Za-z_][A-Za-z0-9_]*$/ && $column ~ /^[0-9]+(\.[0-9]+)?$/ && !($1 in seen) {
            seen[$1] = 1
            printf "%d\t%s\n", int($column * 10 + 0.5), $1
        }
    ' "$times" | sort -t$'\t' -k1,1nr -k2,2 | awk -F'\t' -v n="$2" '
        {
            best = 1
            for (i = 2; i <= n; i++) if (total[i] < total[best]) best = i
            total[best] += $1
            print best "\t" $2 "\t" $1
        }
    '
}

# The pattern for the suites on stdin ("Target.Suite", one a line): "(T1\.(A|B)|T2\.(C))", or nothing for none.
alternation() {
    sort -u | awk -F. '
        $0 == "" { next }
        { if (!($1 in members)) order[++n] = $1; members[$1] = members[$1] (members[$1] == "" ? "" : "|") $2 }
        END {
            for (i = 1; i <= n; i++) out = out (i > 1 ? "|" : "") order[i] "\\.(" members[order[i]] ")"
            if (n) print "(" out ")"
        }
    '
}

valid() {
    [[ ${1:-} == linux || ${1:-} == macos ]] && [[ ${3:-} =~ ^[1-9][0-9]*$ && ${2:-} =~ ^[1-9][0-9]*$ ]] && (( 10#$2 <= 10#$3 ))
}

case ${1:-} in
    skip)
        valid "${2:-}" "${3:-}" "${4:-}" || { echo "shard.sh skip linux|macos K N (1 <= K <= N)" >&2; exit 2; }
        os=$2 k=$((10#$3)) n=$((10#$4))
        table=$(assign "$os" "$n") || exit 2
        if (( k == 1 )); then
            others=$(awk -F'\t' '$1 != 1 { print $2 }' <<< "$table" | alternation)
            # Nothing to leave to the others: a pattern no test's id matches (an id is never empty).
            [[ -n $others ]] && echo "^$others(/|\$)" || echo '^$'
        else
            own=$(awk -F'\t' -v k="$k" '$1 == k { print $2 }' <<< "$table" | alternation)
            # Nothing of its own: every test skipped.
            [[ -n $own ]] && echo "^(?!$own(/|\$))" || echo '^'
        fi
        ;;
    list)
        valid "${2:-}" "${3:-}" "${4:-}" || { echo "shard.sh list linux|macos K N (1 <= K <= N)" >&2; exit 2; }
        assign "$2" "$((10#$4))" | awk -F'\t' -v k="$((10#$3))" '$1 == k { print $2 }' | sort
        ;;
    show)
        [[ ${2:-} == linux || ${2:-} == macos ]] && [[ ${3:-} =~ ^[1-9][0-9]*$ ]] || { echo "shard.sh show linux|macos N" >&2; exit 2; }
        assign "$2" "$((10#$3))" | awk -F'\t' -v n="$((10#$3))" '
            { count[$1]++; total[$1] += $3 }
            END { for (i = 1; i <= n; i++) printf "shard %d: %d suites by name, %.1f s%s\n", i, count[i], total[i] / 10, (i == 1 ? ", and every suite no list names" : "") }
        '
        ;;
    *) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2 ;;
esac
