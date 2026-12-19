#!/bin/bash
# The web bench (the live plan's Task G1, cut to the readiness report's S1, S2, S3 and S5; scripts/e2e/web-bench.cjs
# has what each measure times and how): the page in headless Chrome over the DevTools protocol, each measure's p50 and
# p95 against the design's budget. A --perf-style run: under vs-heavy, on a calm machine (over the load threshold the
# numbers are printed and not judged). Its verdicts go to .build/web-bench/verdicts.tsv, where
# scripts/e2e/v2-ready.sh's speed lines read them.
#
# scripts/web-bench.sh --node [RUNS]   Linux: a scratch node (Tests/VibeNodeTests/WebBenchDriver.swift: ScratchNode,
#                                      FakeClaude, a lead, a session of 10,000 rows), its real server, wire and page.
#                                      The verdicts that count for the bar. --web-root serves WebApp/ itself instead of
#                                      the files embedded in the server (a change not yet embedded).
# scripts/web-bench.sh --mock [RUNS]   Any machine: WebApp/ served over loopback by the bench, the page's ?still mock with
#                                      ?rows=10000: the page's own share of each measure, no node and no wire. Its
#                                      numbers are page-only: v2-ready.sh never takes them for a node budget's pass.
# RUNS: each measure's runs (default 20). Chrome: $CHROME, else the usual paths (Google Chrome's on the Mac too).
#
# Never the user's node, browser profile or ~/.vibeswitcher: Chrome runs on a profile of its own in the output folder,
# removed after; the node is a scratch node on a scratch home (scripts/test.sh).
set -uo pipefail
cd "$(dirname "$0")/.."

source=""
runs=20
web_root=""
while (($#)); do
    case $1 in
        --node) source=node; shift ;;
        --mock) source=mock; shift ;;
        --web-root) web_root=$PWD/WebApp; shift ;;
        -h | --help) awk 'NR > 1 && !/^#/ { exit } NR > 1 { sub(/^# ?/, ""); print }' "$0"; exit 0 ;;
        [0-9]*) runs=$1; shift ;;
        *) echo "web-bench.sh: unknown argument $1 (--help)" >&2; exit 64 ;;
    esac
done
[[ -n $source ]] || { echo "web-bench.sh: say --node (Linux, a scratch node) or --mock (the page alone)" >&2; exit 64; }
[[ $runs =~ ^[1-9][0-9]{0,3}$ ]] || { echo "web-bench.sh: RUNS is a number of runs, 1 to 9999" >&2; exit 64; }
command -v node > /dev/null || { echo "web-bench.sh: node isn't on PATH" >&2; exit 69; }
chrome=${CHROME:-}
if [[ -z $chrome ]]; then
    for candidate in /opt/google/chrome/chrome /usr/bin/google-chrome /usr/bin/google-chrome-stable /usr/bin/chromium /usr/bin/chromium-browser \
        "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"; do
        [[ -x $candidate ]] && { chrome=$candidate; break; }
    done
fi
[[ -n $chrome && -x $chrome ]] || { echo "web-bench.sh: no Chrome here (\$CHROME names one)" >&2; exit 69; }

out=$PWD/.build/web-bench
mkdir -p "$out" && rm -rf "$out/$source" && mkdir -p "$out/$source"
commit=$(git rev-parse --short=8 HEAD 2> /dev/null)
dirty=""
[[ -n $(git status --porcelain -- WebApp Sources scripts/e2e/web-bench.cjs 2> /dev/null) ]] && dirty="+changes"
if [[ $source == node ]]; then
    [[ $(uname -s) == Linux ]] || { echo "web-bench.sh: --node runs on Linux (a scratch node's host needs a connector, which the Mac has none of); --mock runs here" >&2; exit 64; }
    # The driver's folder: short (the scratch node's sockets are elsewhere, but its control files are polled here).
    export VIBESWITCHER_WEB_BENCH=$out/node VIBESWITCHER_WEB_BENCH_RUNS=$runs
    [[ -n $web_root ]] && export VIBESWITCHER_WEB_BENCH_WEB_ROOT=$web_root
    export CHROME=$chrome
    bash scripts/test.sh --filter 'WebBenchDriver/bench' > "$out/node/run.log" 2>&1
    status=$?
    report=$out/node/out/web-bench.json
    [[ -f $out/node/out/web-bench.out ]] && cat "$out/node/out/web-bench.out"
    (( status == 0 )) || echo "web-bench.sh: the scratch node's run exited $status (its log: $out/node/run.log)"
else
    Resources/bin/vs-heavy --as scripts/web-bench.sh node scripts/e2e/web-bench.cjs mock WebApp "$out/mock" "$chrome" "$runs"
    status=$?
    report=$out/mock/web-bench.json
fi
[[ -f $report ]] || { echo "web-bench.sh: no numbers were written ($report)" >&2; exit 1; }
# The verdicts, one line a measure: measure, source, p50, p95, budget, verdict, commit (v2-ready.sh's speed lines).
node -e '
const [file, source, commit] = process.argv.slice(1);
const report = JSON.parse(require("fs").readFileSync(file, "utf8"));
for (const row of report.rows.filter((r) => r.budget !== null)) {
  const verdict = row.verdict === "pass" ? "pass" : row.verdict === "OVER" ? "over" : row.verdict.replace(/\s+/g, " ");
  console.log([row.measure, source, row.p50 ?? "-", row.p95 ?? "-", row.budget, verdict, commit].join("\t"));
}' "$report" "$source" "$commit$dirty" > "$out/verdicts.tsv"
echo "verdicts: $out/verdicts.tsv (commit $commit$dirty, load $(node -e 'const r = JSON.parse(require("fs").readFileSync(process.argv[1], "utf8")); console.log(r.load.toFixed(2) + " on " + r.cores + " cores")' "$report"))"
exit $status
