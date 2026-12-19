#!/bin/bash
# scripts/ci/core-shard.sh linux|macos K N: shard K of N of a FULL run's core job (`v2 linux`, `v2 macos`): the job's
# own tests, VibeCoreTests and VibeNodeTests (on Linux without the page checks, the pages job's), as they ran in one
# job, with the one --skip scripts/ci/shard.sh gives shard K. The N shards together run exactly what the one job ran,
# each suite in one of them (scripts/ci/shard.sh says how, CIShardLintTests checks it); the run fails when any shard
# fails. The nightly's full suite (scripts/ci/full-suite.sh) still runs core whole, on one runner.
set -uo pipefail
cd "$(dirname "$0")/../.."
os=${1:-} k=${2:-} n=${3:-}
skip=$(bash scripts/ci/shard.sh skip "$os" "$k" "$n") || { echo "scripts/ci/core-shard.sh linux|macos K N (1 <= K <= N)"; exit 2; }
named=$(bash scripts/ci/shard.sh list "$os" "$k" "$n" | grep -c .)
echo "CORE SHARD $k OF $n on $os: $named suites by name$( (( 10#$k == 1 )) && echo ", and every suite no other shard names"); --skip $skip"
case $os in
    linux) exec bash scripts/test.sh --filter 'VibeCoreTests|VibeNodeTests' --skip 'PageCheckTests' --skip "$skip" ;;
    macos) exec bash scripts/ci/macos-tests.sh --swift-options --filter '^(VibeCoreTests|VibeNodeTests)\.' --skip "$skip" ;;
esac
