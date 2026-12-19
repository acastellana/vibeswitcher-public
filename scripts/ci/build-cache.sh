#!/bin/bash
# scripts/ci/build-cache.sh: the key of the SwiftPM build (.build) a CI job restores before its tests and one job a run
# saves after them (GitHub's own actions/cache/restore and actions/cache/save, pinned; scripts/ci/check-workflows.sh
# holds the workflows to that form). A key a run, its fallbacks for a restore:
#
#   swiftpm-RECIPE-OS-TOOLCHAIN-REF-RESOLVED-SOURCES
#
# RECIPE: this file's `recipe`, raised whenever how the cached build is made changes (the workflows' build options).
# TOOLCHAIN: a hash of `swift --version`, DEVELOPER_DIR and the machine (a build of another compiler is never restored).
# REF: the run's branch (GITHUB_REF): a run reads only builds its own branch saved, on top of GitHub's own scoping (a
# run reads the caches of its branch and of the default branch, `main`, never another branch's: see below).
# RESOLVED: a hash of Package.resolved. SOURCES: a hash of git's index entries (blob ids) under Sources, Keeper, Resources, Tests, Package.swift,
# Package.resolved and .swift-version: the same sources, the same key (a re-run, a docs-only commit: nothing to build).
# The fallbacks drop SOURCES, then RESOLVED: the newest build of the branch, and SwiftPM builds what changed.
#
# What a restored build can and can't do. It holds only .build: the compiled products and SwiftPM's records. The scripts,
# the workflows, the test lists, what runs and how it is judged come from the commit's checkout, made before the restore
# (check-workflows.sh, on Linux, runs first). Every test still runs. A stale build can't stand in for a changed source: a
# checkout gives every file a new modification time, so SwiftPM hands each module to the compiler driver again, and the
# driver, built with -enable-incremental-file-hashing (VS_SWIFT_EXTRA_OPTIONS in the workflows), recompiles any file
# whose bytes differ from what it last compiled, and what depends on it. A build that was tampered with (objects that
# don't match their sources) could make a run pass wrongly: that is why who can write one matters. Only runs of these
# workflows write them, and those run only on a push or by hand (no pull_request trigger: a fork's code never runs in
# this repository, and a fork's own runs write the fork's caches), so writing one takes push access to the branch it is
# read from: v2's runs read v2's caches (and main's, under keys with v2's REF only if main's own workflows wrote them so).
# The nightly full suite builds from nothing.
#
#   build-cache.sh key OS     the lines for $GITHUB_OUTPUT: key=… and restore (the fallbacks, one a line)
#   build-cache.sh keep       save=true when .build holds a finished build (the test bundle) within the bound
#                             (CACHE_LIMIT_MB, 6000) and this is core's shard 1 (SHARD, the matrix's), else save=false;
#                             why, on stderr
set -uo pipefail
export LC_ALL=C
cd "$(dirname "$0")/../.."
recipe=2

sha() {
    if command -v sha256sum > /dev/null; then sha256sum; else shasum -a 256; fi | cut -c1-16
}

case ${1:-} in
    key)
        os=${2:-}
        [[ $os == linux || $os == macos ]] || { echo "build-cache.sh key linux|macos" >&2; exit 2; }
        toolchain=$({ swift --version 2>&1; echo "${DEVELOPER_DIR:-}"; uname -sm; } | sha)
        ref=${GITHUB_REF:-local}
        ref=${ref//[^A-Za-z0-9._-]/-}
        resolved=$(sha < Package.resolved) || exit 1
        sources=$(git ls-files -s -- Sources Keeper Resources Tests Package.swift Package.resolved .swift-version | sha) || exit 1
        prefix="swiftpm-$recipe-$os-$toolchain-$ref-"
        echo "key=$prefix$resolved-$sources"
        echo "restore<<RESTORE_KEYS"
        echo "$prefix$resolved-"
        echo "$prefix"
        echo "RESTORE_KEYS"
        ;;
    keep)
        limit=${CACHE_LIMIT_MB:-6000}
        if [[ -n ${SHARD:-} && ${SHARD:-} != 1 ]]; then
            echo "build cache: core shard $SHARD doesn't keep the build: shard 1 does, one save a run" >&2
            echo "save=false"
        elif ! compgen -G '.build/debug/*PackageTests.xctest' > /dev/null; then
            echo "build cache: no test bundle in .build/debug: the build didn't finish, nothing kept" >&2
            echo "save=false"
        elif size=$(du -sm .build | cut -f1) && (( size > limit )); then
            echo "build cache: .build is $size MB, over $limit MB: not kept" >&2
            echo "save=false"
        else
            echo "build cache: .build is ${size:-?} MB: kept" >&2
            echo "save=true"
        fi
        ;;
    *) sed -n '2,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 2 ;;
esac
