#!/bin/bash
# scripts/ci/full-suite.sh linux|macos: every group a full run's jobs run (`v2 linux`, `v2 macos`), one after another on
# one runner: the `v2 nightly` workflow's job, on the join branch. Each group runs whatever an earlier one did; exit 1
# when any failed (but the Mac app's, which decides no run: `v2 macos`'s app job is continue-on-error), naming them.
set -uo pipefail
cd "$(dirname "$0")/../.."
failed=()
case ${1:-} in
    linux)
        bash scripts/test.sh --filter 'VibePlatformTests' || failed+=(platform)
        bash scripts/test.sh --filter 'VibeCoreTests|VibeNodeTests' --skip 'PageCheckTests' || failed+=(core)
        bash scripts/test.sh --filter 'PageCheckTests' || failed+=(pages)
        bash scripts/test.sh --filter 'VibeHostTests' || failed+=(host)
        ;;
    macos)
        bash scripts/ci/macos-tests.sh VibePlatformTests || failed+=(platform)
        bash scripts/ci/macos-tests.sh 'VibeCoreTests|VibeNodeTests' || failed+=(core)
        bash scripts/ci/macos-tests.sh VibeHostTests || failed+=(host)
        bash scripts/ci/macos-tests.sh VibeSwitcherTests || echo "full suite: the app's tests failed (read, not deciding: as v2 macos's app job)"
        ;;
    *) echo "scripts/ci/full-suite.sh linux|macos"; exit 2 ;;
esac
(( ${#failed[@]} == 0 )) && { echo "full suite: every group passed"; exit 0; }
echo "full suite: failed: ${failed[*]}"
exit 1
