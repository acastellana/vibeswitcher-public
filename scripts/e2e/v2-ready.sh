#!/bin/bash
# "Are we there" as one command (the v2 readiness report's section 5): one line per line of the bar
# (pass, fail, not built, untested, deferred, dropped, skip), in the bar's order, then the count. The bar's lines, their
# states and the tests each reuses are the manifest, scripts/e2e/v2-ready.tsv (V2ReadyManifestTests holds every filter to
# a test that exists). One run of scripts/test.sh with every line's filters joined (one build; NodeAcceptanceTests with
# VIBESWITCHER_ACCEPTANCE=1, each case on a scratch node of its own: ScratchNode, FakeClaude), the web client's tests in
# the same run, under vs-heavy; then scripts/e2e/v2-ready.cjs folds Swift Testing's event stream and the web tests'
# results into the lines. The speed lines take the web bench's verdicts (scripts/web-bench.sh writes
# .build/web-bench/verdicts.tsv): this times nothing itself.
#
# It never touches ~/.vibeswitcher, the user's node, a real session or account, the Keychain or the network beyond
# loopback: everything runs on scratch nodes and a scratch home (scripts/test.sh). The page on the real node stays the
# user's step: --page takes the URL the user's own `vibeswitcher web` printed; this never runs `vibeswitcher web`.
#
# scripts/e2e/v2-ready.sh --linux          on Linux (a check lane): the Linux lines
# scripts/e2e/v2-ready.sh --mac            on the Mac: the Mac lines; those the Mac walk (B7) must cover print
#                                          `not built` until MacAcceptanceWalkTests has their test (b04New for B04)
#   --only B03,B11      those lines alone
#   --page URL          adds scripts/e2e/real-page-check.sh URL's table (read-only, headless Chrome); else one skip line
#   --bench FILE        the web bench's verdicts (default .build/web-bench/verdicts.tsv)
#   --fold EVENTS CONSOLE   folds an earlier run's event stream and console, running nothing
#   --check             only the manifest's check (what V2ReadyManifestTests runs)
# Exit 0 only when every line is pass, deferred or dropped; 1 otherwise; 64 for a usage error.
set -uo pipefail
cd "$(dirname "$0")/../.."

usage() { awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; }
platform=""
only=""
page=""
bench=.build/web-bench/verdicts.tsv
events=""
console=""
check_only=""
while (($#)); do
    case $1 in
        --linux) platform=linux; shift ;;
        --mac) platform=mac; shift ;;
        --only) only=${2:-}; shift 2 || { usage >&2; exit 64; } ;;
        --page) page=${2:-}; shift 2 || { usage >&2; exit 64; } ;;
        --bench) bench=${2:-}; shift 2 || { usage >&2; exit 64; } ;;
        --fold) events=${2:-}; console=${3:-}; shift 3 || { usage >&2; exit 64; } ;;
        --check) check_only=1; shift ;;
        -h | --help) usage; exit 0 ;;
        *) echo "v2-ready.sh: unknown argument $1" >&2; usage >&2; exit 64 ;;
    esac
done
manifest=scripts/e2e/v2-ready.tsv
reader=scripts/e2e/v2-ready.cjs
command -v node > /dev/null || { echo "v2-ready.sh: node isn't on PATH" >&2; exit 69; }
if [[ -n $check_only ]]; then
    exec node "$reader" check "$manifest" .
fi
[[ -n $platform ]] || { echo "v2-ready.sh: say --linux or --mac" >&2; usage >&2; exit 64; }
[[ -z $only || $only =~ ^[BPS][0-9]{2}[a-z]?(,[BPS][0-9]{2}[a-z]?)*$ ]] || { echo "v2-ready.sh: --only takes ids, B03,B11" >&2; exit 64; }
here=mac
[[ $(uname -s) == Linux ]] && here=linux
if [[ -z $events && $platform != "$here" ]]; then
    where=Linux
    [[ $platform == mac ]] && where="the Mac"
    echo "v2-ready.sh: --$platform runs on $where, where its suites run; this machine runs --$here (--fold reads a run made there)" >&2
    exit 64
fi
[[ -z $page || $page =~ ^http://[0-9a-zA-Z.:-]+/#pair=[A-Za-z0-9_-]+$ ]] || { echo "v2-ready.sh: --page takes the URL vibeswitcher web printed" >&2; exit 64; }
for id in ${only//,/ }; do
    grep -q "^$id"$'\t' "$manifest" || { echo "v2-ready.sh: --only $id: no line of the manifest has that id" >&2; exit 64; }
done
export V2_READY_ONLY=$only
node "$reader" check "$manifest" . > /dev/null || { node "$reader" check "$manifest" .; echo "v2-ready.sh: the manifest is unsound (above): nothing ran" >&2; exit 1; }

out=.build/v2-ready/$platform
if [[ -z $events ]]; then
    mkdir -p "$out" && rm -f "$out/events.jsonl" "$out/console.log"
    events=$PWD/$out/events.jsonl
    console=$PWD/$out/console.log
    filter=$(node "$reader" plan "$manifest" "$platform" . | head -1)
    export VIBESWITCHER_ACCEPTANCE=1
    if [[ -n $filter ]]; then
        echo "v2-ready: one run of scripts/test.sh with the bar's filters (its output in $out/console.log)"
        Resources/bin/vs-heavy bash scripts/test.sh --filter "$filter" --event-stream-output-path "$events" --experimental-event-stream-version 0 > "$console" 2>&1
    else
        echo "v2-ready: no Swift test among these lines: the web client's tests alone"
        bash scripts/test.sh --web WebApp/tests > "$console" 2>&1
    fi
    echo "v2-ready: scripts/test.sh exited $? ($(tail -1 "$console" | cut -c1-120))"
fi
commit=$(git rev-parse --short=8 HEAD 2> /dev/null)
node "$reader" fold "$manifest" "$platform" . "$events" "$console" "$bench" "$commit"
status=$?
if [[ -n $page ]]; then
    echo "page rows on the user's node (scripts/e2e/real-page-check.sh):"
    bash scripts/e2e/real-page-check.sh "$page" .build/v2-ready/real-page || status=1
else
    echo "page rows on the user's node: skip (needs the user's pairing: --page with the URL their own vibeswitcher web printed)"
fi
exit $status
