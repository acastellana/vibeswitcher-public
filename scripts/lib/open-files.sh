# scripts/test.sh's limit step: the soft limit on open files a run's tests get, on Linux. Sourced after
# scripts/lib/processes.sh (its `on_linux`).
#
# A plain Linux account's soft limit is 1,024 (systemd's default for a user's unit, LimitNOFILESoft=1024), and the
# suite needs more: on 2026-12-03, on such an account (Ubuntu 24.04, v2 a00cbf54), a full run failed 448 tests, every
# one on descriptors ("Too many open files", EMFILE), and with `ulimit -n 65536` first only six failed, none of them on
# descriptors. 65,536 is the limit the suite passes on in CI: GitHub's runner's, and the server check's container's
# (scripts/ci/server/vsci-run.sh, --ulimit nofile=65536:65536). So the run raises its own soft limit to that, which every
# process it starts inherits; a soft limit already at or above it is left as it is. The soft limit can go only as high
# as the hard one: under a hard limit below 65,536 the run refuses, naming both, before anything runs.
#
# The Mac's is left as it is: launchd gives a session's processes theirs, and the suite has passed there on it.

open_files_needed=65536

# Raises the soft limit on open files to `open_files_needed` on Linux, saying so in one line; nothing to do (the Mac, or
# a limit already that high), silent. Returns 1, saying why in plain words, when the hard limit is below it or the raise
# fails.
raise_open_files() {
    [[ -n ${on_linux:-} ]] || return 0
    local soft hard
    soft=$(ulimit -Sn) hard=$(ulimit -Hn)
    [[ $soft == unlimited ]] && return 0
    [[ $soft =~ ^[0-9]+$ ]] && (( soft >= open_files_needed )) && return 0
    if [[ $hard != unlimited ]] && (( hard < open_files_needed )); then
        echo "scripts/test.sh: the hard limit on open files here is $hard, under the $open_files_needed the suite needs (its soft"
        echo "limit is $soft; at 1024, 448 tests failed on descriptors). Raise the hard limit to $open_files_needed or more"
        echo "(LimitNOFILE=$open_files_needed in the service's unit, or a nofile line in /etc/security/limits.conf) and run it"
        echo "again. Nothing ran."
        return 1
    fi
    if ! ulimit -Sn "$open_files_needed" 2> /dev/null; then
        echo "scripts/test.sh: couldn't raise the soft limit on open files from $soft to $open_files_needed (the hard limit is"
        echo "$hard), which the suite needs. Nothing ran."
        return 1
    fi
    echo "open files: raised the soft limit from $soft to $open_files_needed, what the suite needs (scripts/lib/open-files.sh)"
}
