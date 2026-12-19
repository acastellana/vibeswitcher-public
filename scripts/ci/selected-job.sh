#!/bin/bash
# scripts/ci/selected-job.sh OS JOB: one job of a SELECTED run, `v2 linux selected` or `v2 macos selected` (a push to any
# branch but v2): the lints and the tests the push's changes can affect, chosen by scripts/ci/select-tests.sh from
# scripts/ci/test-map.txt. Never a full run's: `v2 linux` and `v2 macos` (a push to v2, a run by hand, nightly) run every
# suite and are the only runs scripts/install-node.sh and scripts/install-node-mac.sh accept, by those exact names;
# scripts/ci/check-workflows.sh keeps this script out of them and their names off every selected workflow.
#
# What changed: the branch's whole change, from HEAD's merge base with origin/v2 (what the last full run there covered),
# or from the join's recorded base when it's later (scripts/ci/selection-base.txt: `select-tests.sh base`), to HEAD;
# when git can't say, the job runs as a full run's. Never from the push's `before`: a push whose run was
# cancelled by the next push, or went red, would have its changes go untested by a later docs-only push that showed
# green. Its first line says which. OS: linux (jobs platform, core, pages, host) or macos (platform, core, host, app).
# SELECT_BASE=COMMIT names the base instead (a dry run on a workstation).
#
# scripts/ci/selected-job.sh linux|macos core K/N: shard K of N of the core job: what the selection chooses for core,
# with the one --skip scripts/ci/shard.sh gives shard K (selection picks suites, the shards split them, as a full run's
# core shards do: scripts/ci/core-shard.sh).
set -uo pipefail
cd "$(dirname "$0")/../.."
os=${1:-} job=${2:-} shard=${3:-}
[[ $os == linux || $os == macos ]] && [[ -n $job ]] || { echo "scripts/ci/selected-job.sh linux|macos JOB [K/N]"; exit 2; }
shard_skip=()
if [[ -n $shard ]]; then
    [[ $job == core && $shard =~ ^([0-9]+)/([0-9]+)$ ]] || { echo "scripts/ci/selected-job.sh: a shard (K/N) is the core job's alone"; exit 2; }
    skip=$(bash scripts/ci/shard.sh skip "$os" "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}") || { echo "scripts/ci/selected-job.sh: no shard $shard"; exit 2; }
    shard_skip=(--skip "$skip")
    echo "CORE SHARD $shard on $os: --skip $skip"
fi

head=$(git rev-parse HEAD) || exit 2
base=${SELECT_BASE:-} how="SELECT_BASE"
if [[ -z $base ]] && found=$(bash scripts/ci/select-tests.sh base "$head"); then
    base=${found%%$'\t'*} how=${found#*$'\t'}
fi

choice=full
if [[ -n $base ]] && changed=$(bash scripts/ci/select-tests.sh paths "$base" "$head"); then
    choice=$(bash scripts/ci/select-tests.sh job "$os" "$job" <<< "$changed") || choice=full
    chosen=$(bash scripts/ci/select-tests.sh selectors <<< "$changed" | paste -sd' ' -)
    echo "SELECTED RUN, NOT A FULL RUN: $os $job on $head; $(grep -c . <<< "$changed") paths changed since ${base:0:12} ($how); selected: $chosen"
else
    echo "SELECTED RUN, NOT A FULL RUN: $os $job on $head; no base to diff against: this job runs as a full run's"
fi

if [[ $choice == skip ]]; then
    echo "nothing this job tests can be affected by the change: skipped"
    exit 0
fi
options=()
if [[ $choice == full ]]; then
    case $os/$job in
        linux/platform) options=(--filter VibePlatformTests) ;;
        linux/core) options=(--filter 'VibeCoreTests|VibeNodeTests' --skip PageCheckTests) ;;
        linux/pages) options=(--filter PageCheckTests) ;;
        linux/host) options=(--filter VibeHostTests) ;;
        macos/platform) exec bash scripts/ci/macos-tests.sh VibePlatformTests ;;
        macos/core) options=(--filter '^(VibeCoreTests|VibeNodeTests)\.') ;;
        macos/host) exec bash scripts/ci/macos-tests.sh VibeHostTests ;;
        macos/app) exec bash scripts/ci/macos-tests.sh VibeSwitcherTests ;;
        *) echo "no job $job on $os"; exit 2 ;;
    esac
else
    while IFS= read -r option; do [[ -n $option ]] && options+=("$option"); done <<< "$choice"
fi
options+=(${shard_skip[@]+"${shard_skip[@]}"})
echo "swift test options: ${options[*]}"
if [[ $os == macos ]]; then
    exec bash scripts/ci/macos-tests.sh --swift-options "${options[@]}"
fi
exec bash scripts/test.sh "${options[@]}"
