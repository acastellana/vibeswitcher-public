# scripts/ci/server/lib.sh: the checks the server check makes, as functions, sourced by scripts/ci/server/vsci-run.sh
# (on the server, from the commit it checks) and by ServerCheckScriptTests (on the Mac). Each returns 0 for yes.
# docs/process/v2-server-ci.md says why each exists.

# The account the checks run as on the server, and the only one: never the user's, whose live node runs there.
SERVER_CHECK_ACCOUNT=vsci
# The CI jobs mirrored, as `v2 linux` names them.
SERVER_CHECK_GROUPS=(platform core pages host)
# The node's page port: a test container must not reach it.
SERVER_CHECK_NODE_PORT=47830

# Whether GROUP is a job the check mirrors.
known_group() {
    local group
    for group in "${SERVER_CHECK_GROUPS[@]}"; do [[ $1 == "$group" ]] && return 0; done
    return 1
}

# scripts/test.sh's options for GROUP, one a line: the `v2 linux` job's (ServerCheckScriptTests holds them equal).
group_options() {
    case $1 in
        platform) printf '%s\n' --filter VibePlatformTests ;;
        core) printf '%s\n' --filter 'VibeCoreTests|VibeNodeTests' --skip PageCheckTests ;;
        pages) printf '%s\n' --filter PageCheckTests ;;
        host) printf '%s\n' --filter VibeHostTests ;;
        *) return 1 ;;
    esac
}

# Whether `swift --version`'s output ($2) is the toolchain .swift-version names ($1): "Swift version 6.4.2 " or at the
# end of a line, never 6.4.20 for 6.4.2.
swift_matches() {
    local wanted=$1 said=$2
    [[ $wanted =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || return 1
    [[ $said =~ Swift\ version\ ${wanted//./\\.}([^0-9.]|$) ]]
}

# Whether a bind mount of host path $1, mode $2 (ro or rw), owned by $3 is one the check may make for account $4 with
# home $5: the run's own folders (under $5/ci/, owned by $4), or the toolchain under /opt/swift-*, root's, read-only.
# Nothing of another account, ever: not the user's home, not the node's sockets.
mount_allowed() {
    local path=$1 mode=$2 owner=$3 account=$4 home=$5
    [[ $path == /* && $path != *..* && $path != *//* ]] || return 1
    if [[ $path == "$home"/ci/* && $owner == "$account" && ($mode == rw || $mode == ro) ]]; then return 0; fi
    if [[ $path =~ ^/opt/swift-[0-9][0-9.]*$ && $owner == root && $mode == ro ]]; then return 0; fi
    return 1
}

# Whether the network probe's output ($1, scripts/ci/server/probe.sh run in the test container) says the container
# is cut off: its only interface is lo, and the node's port on 127.0.0.1 is refused there.
network_isolated() {
    [[ $1 == *"interfaces: lo"$'\n'* || $1 == *"interfaces: lo" ]] || return 1
    [[ $1 == *"port $SERVER_CHECK_NODE_PORT: refused"* ]]
}

# Whether the probe's output ($1) says the tests run as GitHub's runner runs them: an ordinary user (uid not 0) with no
# capability in any set (effective, permitted, ambient and, with --cap-drop=all, the bounding set). Round 1 ran them as
# root in the container, where every refusal by permissions passed through.
unprivileged() {
    local said=$1 set
    [[ $said =~ (^|$'\n')uid:\ ([0-9]+)\  ]] || return 1
    (( 10#${BASH_REMATCH[2]} != 0 )) || return 1
    for set in CapPrm CapEff CapBnd CapAmb; do
        [[ $said =~ (^|$'\n')$set:\ 0000000000000000($'\n'|$) ]] || return 1
    done
}

# Whether the probe's output ($1) says the account's home in the user database (getpwuid's, which the node's server
# and HostRole read: never HOME) is an absolute folder this user may write in.
account_home_usable() {
    [[ $1 =~ (^|$'\n')home:\ /[^$'\n']*\ writable($'\n'|$) ]]
}

# Whether the probe's output ($1) says the host can tell a dumpable process from one that isn't, as it must before it
# takes a server child's connection (`System.dumpable`): another process's /proc/<pid>/fd is the user's own while it's
# dumpable and 0 (root of the container's user namespace, mapped) once it isn't. As root both read 0; with root
# unmapped the second reads 65534: "can't be told" both times, and the host refuses every server child.
dumpable_readable() {
    local said=$1
    [[ $said =~ (^|$'\n')uid:\ ([0-9]+)\  ]] || return 1
    local uid=$(( 10#${BASH_REMATCH[2]} ))
    (( uid != 0 )) && [[ $said =~ (^|$'\n')fd\ owner:\ $uid\ 0\  ]]
}

# Whether the probe's output ($1) says this user may not make a user namespace, as on GitHub's runner (AppArmor there,
# scripts/ci/server/seccomp-no-userns.py's profile here): where it may, the suites run tests GitHub skips (172e418b:
# SandboxPrototypeTests' box, refused its /proc by the container).
userns_refused() {
    [[ $1 =~ (^|$'\n')userns:\ refused($'\n'|$) ]]
}

# The first of the probe's checks that its output ($1) fails, in words; nothing (and 0) when all pass: the network cut,
# then the user, the home, the dumpable check and the user namespace. A group whose probe fails runs no test.
container_unfit() {
    network_isolated "$1" || { echo "not cut off from the network"; return 1; }
    unprivileged "$1" || { echo "root, or a capability left"; return 1; }
    account_home_usable "$1" || { echo "no writable home in the user database"; return 1; }
    dumpable_readable "$1" || { echo "the host can't tell a dumpable process"; return 1; }
    userns_refused "$1" || { echo "a user namespace is allowed, which GitHub's runner refuses"; return 1; }
    return 0
}

# A scripts/test.sh log's ($1) Swift tests so far: "PASSED FAILED", each test once (Swift Testing's "✔ Test … passed
# after" and "✘ Test … failed after" lines: not its suites' lines, nor the ✘ lines of each issue, nor the run's own last
# line, "Test run with N tests … after").
test_counts() {
    local passed failed
    passed=$(grep -aE '^✔ Test .* passed after ' "$1" 2> /dev/null | grep -acvE '^[^ ]+ Test run with ')
    failed=$(grep -aE '^✘ Test .* failed after ' "$1" 2> /dev/null | grep -acvE '^[^ ]+ Test run with ')
    echo "${passed:-0} ${failed:-0}"
}

# Whether a scripts/test.sh log ($1) is a build that failed: no test of it started (no Swift Testing "Test … started"
# line, no run's last line), and its build's failure said (test.sh's "skipped, the build failed", or an error line). A
# test process that died mid-run ("error: Exited with unexpected signal code 4") started tests: a failure, not a build's. Prints the first error line (or says there was
# none); returns 1, printing nothing, for a build that didn't fail. f8d08ce5's four groups said "FAIL 77 s (0 passed,
# 0 failed)" for one build error: the module cache made at another path.
build_failure() {
    grep -aqE '^[^ ]+ Test run with |^[^ ]+ Test .* started\.$' "$1" 2> /dev/null && return 1
    grep -aqE 'skipped, the build failed|(^|: )error: ' "$1" 2> /dev/null || return 1
    local first
    first=$(grep -aE '(^|: )error: ' "$1" | head -n 1)
    echo "${first:-the build failed, with no error line}"
}

# Whether a log ($1) says the build folder's module cache was made at another path, which no build mends: the folder
# must go (vsci-run.sh sets it aside).
module_cache_moved() {
    grep -aqE 'was compiled with module cache path .*, but the path is currently' "$1" 2> /dev/null
}

# The tests the server check doesn't run (scripts/ci/server/skips.txt, $1): each line's name, `Suite` or `Suite/test`,
# one a line; nothing for comments and blank lines. A line without a reason (two spaces, then words) is refused: it
# returns 1, naming it. Each skipped test still runs in GitHub's `v2 linux`.
skipped_tests() {
    local line name reason status=0
    while IFS= read -r line || [[ -n $line ]]; do
        [[ -z ${line// /} || $line == \#* ]] && continue
        name=${line%%  *} reason=${line#*  }
        if [[ $line != *"  "* || -z ${reason// /} || ! $name =~ ^[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?$ ]]; then
            echo "server-check: skips.txt: no name and reason in: $line" >&2
            status=1
            continue
        fi
        echo "$name"
    done < "$1"
    return $status
}

# The failing tests' lines in a scripts/test.sh log ($1): Swift Testing's ✘ lines, web tests that failed, build errors.
failing_lines() {
    grep -E '^(✘ |WEB TEST FAILED: |error: |.*\.swift:[0-9]+:[0-9]+: error: |TRIPWIRE|HOME TRIPWIRE NOT ARMED|LEFTOVER PROCESSES)' "$1" | head -200
}
