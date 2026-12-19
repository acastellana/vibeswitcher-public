#!/bin/bash
# scripts/node-key-gate-commits.sh: the commits a Mac node could have been installed from that lack 4040373f, as
# Sources/VibeCore/V2/Nodes/NodeKeyGate.swift lists them (`NodeKeyGate.lacking`): every commit in HEAD's history that
# descends from the Mac install's first commit (d2de769e, scripts/install-node-mac.sh) and doesn't contain the fix.
# Not only the fix's own ancestors: a branch forked before the fix and merged after it has such commits too.
# Prints them sorted, three to a line, as the Swift file holds them; NodeKeyGateTests.theListIsTheHistorysOwn compares.
# Run it after a merge brings in a branch from before 2026-11-22 (that test says so), and paste its output over the list.
set -euo pipefail
cd "$(dirname "$0")/.."
first=$(git rev-parse --verify -q 'd2de769e^{commit}') || { echo "node-key-gate-commits: this checkout doesn't have d2de769e" >&2; exit 1; }
fix=$(git rev-parse --verify -q '4040373f^{commit}') || { echo "node-key-gate-commits: this checkout doesn't have 4040373f" >&2; exit 1; }
[[ $(git rev-parse --is-shallow-repository) == false ]] || { echo "node-key-gate-commits: a shallow checkout doesn't have the whole history" >&2; exit 1; }
comm -23 <({ git rev-list --ancestry-path "$first..HEAD"; echo "$first"; } | sort) <({ git rev-list --ancestry-path "$fix..HEAD"; echo "$fix"; } | sort) \
    | paste -d ' ' - - - | sed 's/ *$//; s/^/        /'
