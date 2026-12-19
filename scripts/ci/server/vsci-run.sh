#!/bin/bash
# scripts/ci/server/vsci-run.sh [--dry-run] [--nice N] [--width N] [--lane N] [--wait MIN] [--errand-walk] [--filter NAME] COMMIT GROUP...: the server check's server side (docs/process/v2-server-ci.md),
# as the account vsci and no other, in vsci's ~/ci. scripts/ci/server-check.sh sends it over ssh (on stdin, after
# scripts/ci/server/lanes.sh, with the commit's bundle already at ~/ci/incoming/COMMIT.bundle) and reads what it prints. It:
#   1. refuses unless it runs as vsci (never root), with rootless Podman;
#   2. fetches the bundle into ~/ci/repo.git and checks COMMIT out in its lane's folder (~/ci/work, or ~/ci/work-2:
#      "Lanes" below; the server's copy, vsci's alone), one checkout kept from run to run with its .build, so a run
#      builds only what changed since the last (each run fresh); one run at a time in a lane (~/ci/work.lock), and
#      none while a container of that lane runs (a run stopped on the Mac goes on here: round 1's went on for an hour
#      and a half, as root, beside the next run);
#   3. refuses unless .swift-version names the toolchain at /opt/swift-<version> (root's, mounted read-only);
#   4. refuses any bind mount but the run's folder (vsci's, under ~/ci) and that toolchain (scripts/ci/server/lib.sh's
#      mount_allowed): nothing of another account, ever;
#   5. builds the image (scripts/ci/server/Containerfile, tagged by its hash and vsci's uid and gid) when it isn't there;
#   6. resolves the package's dependencies, with the network, in the container (no test runs then);
#   7. for each GROUP (platform, core, pages, host: the `v2 linux` jobs), runs scripts/ci/server/probe.sh and then
#      scripts/test.sh with the job's options in a container with --network=none and the flags below. The probe must
#      say the container has only lo and that 127.0.0.1:47830 (the node's page) is refused there; that the tests run
#      as vsci's own uid, not 0, with no capability; that the account's home is there; and that the host can tell a
#      dumpable process (lib.sh's `container_unfit`). Else the container exits 99 before any test (checked inside it,
#      then again here): the cut and the user are checked, not assumed.
# Every container runs as vsci's uid and gid (--userns=keep-id --user UID:GID), as GitHub's runner runs the suites as an
# ordinary user: round 1 (cb3490b6) ran them as root in the container, and its 689 failures were refusals by permission
# that root passes through and a host that refused every server child as "dumpable (or can't be told)".
# While a group runs, a line a minute: "server-check: GROUP: N min: P passed, F failed so far". Each group's log stays at
# ~/ci/logs/COMMIT/GROUP.log; its failing lines go to ~/ci/logs/COMMIT/failures.txt. Last, one line a group,
# "server-check: GROUP: PASS|FAIL <seconds> s (P passed, F failed)", kept in ~/ci/logs/COMMIT/summary.txt too, and exit 0
# only when every group passed.
# --dry-run: says every step it would take, runs none, and checks nothing of the machine (on any account, the Mac too).
# --nice N: the test containers' priority, 0 (the default) to 19. At 10, on a machine the user's own work kept at a load
#   of 13 to 20, a different dozen tests timed out each run (23f053d1: the session host past the product's 5 s vault
#   timeout and friends): a nice-10 process gets about a tenth of a busy nice-0 one's CPU. --cpus=12 bounds what the
#   check takes; 10 stays for a run that should give way.
# --width N: Swift tests at once, 1 to 12 (the default, the --cpus cap). Each run's session-host timeouts ended mostly
#   in its first minutes, while the scratch-node tests ran 12 at once (70 to 150 tests passed a minute there, about
#   1,500 a minute after): a narrower run starts fewer scratch hosts at once.
# Lanes (scripts/ci/server/lanes.sh, which server-check.sh sends ahead of this file): two checks run side by side, each
#   in a lane of its own, when ~/ci/lanes says 2 (SETUP-second-lane.md). Lane 1 is ~/ci/work, lane 2 ~/ci/work-2: its
#   own checkout and .build, lock, dependency cache, seccomp profile, containers and logs (~/ci/logs/COMMIT/lane-2).
#   With two lanes each test container has half the cores (--cpus, and the width at most that) and 20g. A run takes
#   the first free lane; with none free it waits (a line a minute), then is refused.
# --lane N: that lane and no other (1 or 2). --wait MIN: how long it waits for a lane, 0 to 120 minutes (30 by
#   default; 0: refused at once).
set -uo pipefail
declare -F claim_lane > /dev/null || source "$(dirname "${BASH_SOURCE[0]:-.}")/lanes.sh" 2> /dev/null \
    || { echo "server-check: no scripts/ci/server/lanes.sh: scripts/ci/server-check.sh sends it ahead of this script"; exit 2; }
account=vsci
dry="" nice=0 width=12 walk="" only="" asked="" wait=30
while [[ ${1:-} == --* ]]; do
    case $1 in
        --dry-run) dry=1; shift ;;
        --lane) [[ ${2:-} =~ ^[12]$ ]] || { echo "server-check: --lane takes 1 or 2, not ${2:-nothing}"; exit 2; }; asked=$2; shift 2 ;;
        --wait) [[ ${2:-} =~ ^(0|[1-9][0-9]?|1[01][0-9]|120)$ ]] || { echo "server-check: --wait takes 0 to 120 minutes, not ${2:-nothing}"; exit 2; }; wait=$2; shift 2 ;;
        --errand-walk) walk=1; shift ;;
        --filter) [[ ${2:-} =~ ^[A-Za-z0-9_./]+$ ]] || { echo "server-check: --filter takes a suite or test name (letters, digits, _ . /), not ${2:-nothing}"; exit 2; }; only=$2; shift 2 ;;
        --nice) [[ ${2:-} =~ ^([0-9]|1[0-9])$ ]] || { echo "server-check: --nice takes 0 to 19, not ${2:-nothing}"; exit 2; }; nice=$2; shift 2 ;;
        --width) [[ ${2:-} =~ ^([1-9]|1[0-2])$ ]] || { echo "server-check: --width takes 1 to 12, not ${2:-nothing}"; exit 2; }; width=$2; shift 2 ;;
        *) echo "server-check: no option $1"; exit 2 ;;
    esac
done
commit=${1:-}
shift || true
groups=("$@")
[[ $commit =~ ^[0-9a-f]{40}$ ]] || { echo "server-check: COMMIT must be 40 lowercase hex digits, not ${commit:-nothing}"; exit 2; }
(( ${#groups[@]} )) || groups=(platform core pages host)
for group in "${groups[@]}"; do
    case $group in platform|core|pages|host) ;; *) echo "server-check: no CI job $group (platform core pages host)"; exit 2 ;; esac
done

if [[ -z $dry ]]; then
    # A dropped ssh link doesn't end this script: what it prints then goes nowhere (a write to the closed link fails,
    # SIGPIPE ignored here), and it still writes failures.txt and summary.txt. The containers start with SIGPIPE as it
    # was (below). Whether they outlive the link is logind's: with linger on for vsci its user manager, and so rootless
    # Podman's containers, stay when the session ends; without, they may end with it (said here, not refused).
    trap '' PIPE
    [[ $(id -un) == "$account" ]] || { echo "server-check: refused: this runs as $account alone, not $(id -un)"; exit 3; }
    [[ $(id -u) != 0 ]] || { echo "server-check: refused: never as root"; exit 3; }
    [[ $(podman info --format '{{.Host.Security.Rootless}}' 2> /dev/null) == true ]] \
        || { echo "server-check: refused: podman isn't rootless here (or isn't installed)"; exit 3; }
    linger=$(loginctl show-user "$account" --property=Linger --value 2> /dev/null)
    [[ $linger == yes ]] || echo "server-check: (vsci has no linger: a run whose ssh link drops may end with it; the user's sudo loginctl enable-linger vsci keeps it)"
fi

home=${HOME:-/home/$account}
uid=$(id -u) gid=$(id -g)
[[ -n $dry ]] && { home=/home/$account; uid=UID; gid=GID; }
ci=$home/ci
# What it runs: said, then run (not with --dry-run).
step() {
    echo "server-check: ${dry:+dry-run: }$(date +%H:%M:%S) $*"
    [[ -n $dry ]] && return 0
    "$@"
}

step mkdir -p "$ci"
# The lane: one run at a time in each lane's checkout. Its lock names this script's pid and is removed at its end (one
# left by a run that ended early, its pid gone, is taken over: no EXIT trap, which scripts/lib/scratch.sh's on_exit
# owns), and none of the lane's containers may be running (an earlier run's container outlives its script when that
# script is stopped; round 1's, unlabelled, outlived the Mac's stop by an hour and a half: an unlabelled one is lane
# 1's). With no lane free it waits, then is refused (lanes.sh's claim_lane says who holds each).
if [[ -n $dry ]]; then
    lanes=${asked:-1} lane=${asked:-1} cores=20
    step "lane $lane of $lanes: lock $(lane_folder "$ci" "$lane").lock (waits up to $wait min, then is refused, while another run's pid holds it or a container of that lane runs)"
else
    lanes=$(lane_count "$ci") cores=$(nproc 2> /dev/null || echo 20)
    candidates=(1)
    (( lanes == 2 )) && candidates=(1 2)
    if [[ -n $asked ]]; then
        (( asked <= lanes )) || { echo "server-check: refused: no lane $asked on this server ($ci/lanes says $lanes: SETUP-second-lane.md makes lane 2)"; exit 5; }
        candidates=("$asked")
    fi
    claim_lane "$ci" $$ $(( wait * 60 )) 5 "${candidates[@]}" || exit 5
fi
run=$(lane_folder "$ci" "$lane") suffix=$(lane_suffix "$lane")
lock=$run.lock
# The lane's own logs: lane 1's where they were before lanes; scripts/ci/server-check.sh reads this line for the path.
logs=$ci/logs/$commit${suffix:+/lane$suffix}
echo "server-check: lane $lane of $lanes: $run"
echo "server-check: logs: ${logs#"$home"/}"
step mkdir -p "$logs"
# What a lane's test containers may take: half the cores each when there are two lanes, and the width no wider.
read -r cpus memory < <(lane_limits "$lanes" "$cores")
if (( width > cpus )); then
    echo "server-check: $width tests at once is more than this lane's $cpus cpus: $cpus at once"
    width=$cpus
fi
# The lanes share ~/ci/repo.git and the image: each is written by one run at a time (~/ci/shared.lock, held for the
# fetch or the image's build alone; a lock whose run ended early is taken over like a lane's).
share() { [[ -n $dry ]] || wait_lock "$ci/shared.lock" $$ "waiting for the other lane's $1"; }
shared() { [[ -n $dry ]] || rm -f "$ci/shared.lock"; }
# The bundle: this commit's own file (~/ci/incoming/COMMIT.bundle, put there whole by server-check.sh), removed once
# fetched. Gone already when another check of this commit fetched it: then the commit must be here.
incoming=$ci/incoming/$commit.bundle
share "fetch"
if [[ -n $dry || ! -d $ci/repo.git ]]; then step git init -q --bare "$ci/repo.git" || exit 1; fi
if [[ -n $dry || -f $incoming ]]; then
    step git -C "$ci/repo.git" bundle verify -q "$incoming" || { echo "server-check: the bundle doesn't verify: send the whole branch"; exit 1; }
    step git -C "$ci/repo.git" fetch -q "$incoming" "+HEAD:refs/heads/check-$commit" || exit 1
    step rm -f "$incoming"
elif [[ $(git -C "$ci/repo.git" rev-parse -q --verify "refs/heads/check-$commit^{commit}" 2> /dev/null) == "$commit" ]]; then
    echo "server-check: no $incoming: another check of this commit fetched it"
else
    echo "server-check: no bundle at $incoming, and $ci/repo.git doesn't have $commit"; exit 1
fi
shared
[[ -z $dry ]] && echo "$commit" > "$ci/last-head"
# The checkout, kept: made once, then each run fetches its commit, checks it out over whatever was there, and removes
# every file git doesn't know but the build folder (.build: its products, and the dependencies' checkouts).
if [[ -n $dry || ! -d $run/.git ]]; then step git clone -q --no-hardlinks --no-checkout "$ci/repo.git" "$run" || exit 1; fi
step git -C "$run" fetch -q origin "+refs/heads/check-$commit:refs/remotes/origin/check-$commit" || exit 1
step git -C "$run" checkout -q --force --detach "$commit" || exit 1
step git -C "$run" clean -q -ffdx -e /.build || exit 1
# The per-commit folders an earlier version of this script cloned, if a run of it was stopped before it removed its own.
if [[ -z $dry ]]; then
    for old in "$ci"/run-*; do
        [[ $old =~ /run-[0-9a-f]{40}$ && -d $old ]] && rm -rf "$old"
    done
fi
# The build folder is built on only where it was made: SwiftPM's module cache records its path, and a folder made at
# another one doesn't rebuild, it fails ("was compiled with module cache path /work/.build/…": f8d08ce5, after the
# checkout's path in the container moved). The path it was made at is kept beside it; a folder without one, or made
# elsewhere, is set aside under a dated name (the lead removes those), never built on, and the run says so.
built_at=$run/.build/server-check-built-at
if [[ -n $dry ]]; then
    step "the build folder: kept when $built_at says $run, else set aside as $ci/build-set-aside$suffix-DATE"
elif [[ -d $run/.build && $(cat "$built_at" 2> /dev/null) != "$run" ]]; then
    aside=$ci/build-set-aside$suffix-$(date +%Y%m%d-%H%M%S)
    was=$(cat "$built_at" 2> /dev/null || echo "a path it didn't record")
    mv "$run/.build" "$aside" || { echo "server-check: the build folder made at $was couldn't be set aside"; exit 1; }
    echo "server-check: the build folder was made at $was, not $run: set aside as $aside, and this run builds from nothing"
fi
[[ -z $dry ]] && { mkdir -p "$run/.build" && echo "$run" > "$built_at"; }

# The checks, from the commit being checked (the Mac's own copy with --dry-run).
if [[ -n $dry ]]; then lib=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh; else lib=$run/scripts/ci/server/lib.sh; fi
# shellcheck source=lib.sh
source "$lib" || { echo "server-check: no $lib"; exit 1; }
[[ $SERVER_CHECK_ACCOUNT == "$account" ]] || { echo "server-check: lib.sh's account isn't $account"; exit 2; }
for group in "${groups[@]}"; do known_group "$group" || { echo "server-check: no CI job $group (${SERVER_CHECK_GROUPS[*]})"; exit 2; }; done

if [[ -n $dry ]]; then
    wanted=$(cat "$(dirname "$lib")/../../../.swift-version")
else
    wanted=$(cat "$run/.swift-version" 2> /dev/null)
fi
toolchain=/opt/swift-$wanted
if [[ -z $dry ]]; then
    said=$("$toolchain/usr/bin/swift" --version 2>&1)
    swift_matches "$wanted" "$said" \
        || { echo "server-check: refused: .swift-version says ${wanted:-nothing}, and $toolchain/usr/bin/swift says: ${said:0:200}"; exit 4; }
fi

# The bind mounts, each checked: the checkout read-write, the toolchain read-only, each at its own path (as GitHub's
# runner has its checkout at a long path of its own, /home/runner/work/vibeswitcher/vibeswitcher: 172e418b's /work was
# a substring of the fixtures' ".vibeswitcher/workflow.md", and WireFixturesTests took it for this machine's checkout).
# The dependency cache is a Podman volume (vsci's own storage), no host path.
mounts=("$run:$run:rw" "$toolchain:$toolchain:ro")
for mount in "${mounts[@]}"; do
    path=${mount%%:*} mode=${mount##*:}
    owner=$account
    [[ $path == "$toolchain" ]] && owner=root
    [[ -z $dry ]] && owner=$(stat -c %U "$path" 2> /dev/null)
    mount_allowed "$path" "$mode" "$owner" "$account" "$home" \
        || { echo "server-check: refused: a bind mount of $path ($mode, $owner's) is no run folder of $account's and no read-only toolchain"; exit 4; }
done
volumes=()
for mount in "${mounts[@]}"; do volumes+=(-v "$mount"); done
# The lane's own (vsci-ci-cache, vsci-ci-cache-2): two resolves at once never write one SwiftPM cache.
volumes+=(-v "vsci-ci-cache$suffix:/cache")

# The image: the Containerfile's, with an account of vsci's uid and gid (the build arguments): its tag names all three.
image=vsci-ci:$( (cat "$run/scripts/ci/server/Containerfile" 2> /dev/null || cat "$(dirname "$lib")/Containerfile"; echo "$uid:$gid") | sha256sum 2> /dev/null | cut -c1-12)
[[ -n $dry ]] && image=vsci-ci:HASH
if [[ -n $dry ]] || ! podman image exists "$image"; then
    # One build of it, whichever lane comes first: the other waits, then finds it there.
    share "build of the image"
    if [[ -n $dry ]] || ! podman image exists "$image"; then
        step podman build -q --build-arg "CI_UID=$uid" --build-arg "CI_GID=$gid" -t "$image" -f "$run/scripts/ci/server/Containerfile" "$run/scripts/ci/server" || exit 1
    fi
    shared
fi

# Every container: vsci's uid and gid inside, mapped onto vsci outside (the run's folder and the cache volume are its
# own); the container's root is a subordinate id, mapped (so a non-dumpable process's /proc files read as 0 there), and
# never vsci or the host's root.
# Each is labelled with its lane: a lane is free only when none of its containers runs, and --stop --lane N ends those.
user=(--userns=keep-id --user "$uid:$gid" --label "vsci-ci-lane=$lane")
# LANG: GitHub's runner's, C.UTF-8 (without it the container's tools read ✔ and ✘ as three bytes each).
environment=(-e "PATH=$toolchain/usr/bin:/usr/local/bin:/usr/bin:/bin" -e CHROME=google-chrome -e LANG=C.UTF-8)
# 6. The dependencies, with the network: no test. --no-map-gw: the gateway isn't the host's loopback, so not even this
# phase reaches the node's port. Its HOME is in the cache volume, so SwiftPM's cache outlives the run.
step podman run --rm "${user[@]}" --network=pasta:--no-map-gw "${volumes[@]}" "${environment[@]}" -e HOME=/cache/home -w "$run" "$image" \
    bash -c 'mkdir -p "$HOME" && swift package --only-use-versions-from-resolved-file resolve' || { echo "server-check: swift package resolve failed"; exit 1; }

# 7. The groups: no network, no privilege, capped, the probe first. Asserted here, not assumed: the flags say
# --network=none and --cap-drop=all, and the probe in the same container says so. Each flag, and why:
#   --network=none: a loopback of the container's own; the node's page (127.0.0.1:47830) is nobody's there.
#   --userns=keep-id --user UID:GID (above): an ordinary user, as on GitHub's runner.
#   --cap-drop=all, no-new-privileges: no capability in any set and none to gain (GitHub's runner user has none in
#       effect; only the box tests read NoNewPrivs, of the box's own program, and they skip where AppArmor refuses an
#       unprivileged user namespace: apparmor_restrict_unprivileged_userns is 1 here and on GitHub's runner).
#   --security-opt seccomp=PROFILE: Podman's default profile without a new user namespace
#       (scripts/ci/server/seccomp-no-userns.py), which GitHub's runner refuses: the suites skip there what needs one,
#       and the probe checks they will here (172e418b ran SandboxPrototypeTests' box, which the container's /proc
#       refused).
#   --cpus=12 with SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=12: 12 of the 20 cores, and at most 12 tests at once
#       (scripts/test.sh keeps a caller's narrower width; vs-heavy's own width, from nproc and the machine's load, still
#       caps it and the build's -j). Not VIBESWITCHER_HEAVY_NCPU: the tests inherit it, and TestLockTests' width checks
#       read it against Foundation's 20 cores (172e418b).
#       With two lanes (~/ci/lanes): half the cores each, --cpus=10 of the 20, and a width of 10 at most (lanes.sh's
#       lane_limits): both lanes at full tilt take what the machine has and no more.
#   --memory=24g (20g each with two lanes), --pids-limit=8192: the node keeps its room (round 1's scratch nodes said 22 processes at most).
#   --ulimit nofile=65536:65536: GitHub's runner's open-file limit, not vsci's hard limit (1048576), the default here.
#   --shm-size=2g: Chrome's /dev/shm (Podman's default is 64 MB; GitHub's VM has gigabytes).
# The profile, from the server's Podman default (an override in /etc/containers first, as Podman reads them).
seccomp_default=/usr/share/containers/seccomp.json
[[ -z $dry && -f /etc/containers/seccomp.json ]] && seccomp_default=/etc/containers/seccomp.json
profile=$ci/seccomp-no-userns$suffix.json
step python3 -I "$run/scripts/ci/server/seccomp-no-userns.py" "$seccomp_default" "$profile" \
    || { echo "server-check: refused: no seccomp profile without user namespaces (from $seccomp_default)"; exit 4; }
caps=(--network=none --cap-drop=all --security-opt=no-new-privileges --security-opt "seccomp=$profile" "--cpus=$cpus"
      "--memory=$memory" --pids-limit=8192 --ulimit nofile=65536:65536 --shm-size=2g)
[[ " ${caps[*]} " == *" --network=none "* ]] || { echo "server-check: refused: the test containers' flags lack --network=none"; exit 4; }
[[ " ${caps[*]} " == *" --cap-drop=all "* ]] || { echo "server-check: refused: the test containers' flags lack --cap-drop=all"; exit 4; }
testing=(-e HOME=/home/vsci -e "SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH=$width")
# --errand-walk: ErrandCrashTests' exhaustive walk too (every boundary of every scenario; the v2 nightly runs it).
[[ -n $walk ]] && testing+=(-e VS_ERRAND_CRASH_WALK=1)
# The tests this check doesn't run (scripts/ci/server/skips.txt): each named with what the isolation removes that it
# needs, each still run by GitHub's `v2 linux`; said with every run, at its start and in its summary.
skipfile=$run/scripts/ci/server/skips.txt
[[ -n $dry ]] && skipfile=$(dirname "$lib")/skips.txt
skips=()
while IFS= read -r name; do skips+=("$name"); done < <(skipped_tests "$skipfile" 2> /dev/null)
skipped_tests "$skipfile" > /dev/null || { echo "server-check: refused: scripts/ci/server/skips.txt has a line without a name and a reason"; exit 4; }
skipsaid="server-check: skipped here, run by GitHub (scripts/ci/server/skips.txt): ${#skips[@]}${skips[*]:+: ${skips[*]}}"
echo "$skipsaid"
echo "server-check: the test containers at nice $nice, $width tests at once, $cpus cpus and $memory (lane $lane of $lanes); the machine's load as this run starts: $(cut -d' ' -f1-3 /proc/loadavg 2> /dev/null || echo unread)"
# After the tests, in the log: what the container's cgroup says they cost (CPU throttling, the most processes, memory).
cost='echo "server-check: load $(cut -d" " -f1-3 /proc/loadavg), nice $(nice), width $SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH; cgroup: $(grep -E "^(nr_periods|nr_throttled|throttled_usec) " /sys/fs/cgroup/cpu.stat 2> /dev/null | paste -sd" " -), pids.peak $(cat /sys/fs/cgroup/pids.peak 2> /dev/null || echo unread), memory.peak $(cat /sys/fs/cgroup/memory.peak 2> /dev/null || echo unread)"'
results=()
status=0
[[ -n $dry ]] || : > "$logs/failures.txt"
# Once a group's build failed, the next groups would build the same and fail the same: not run, and said so.
broken=""
for group in "${groups[@]}"; do
    if [[ -n $broken ]]; then
        results+=("server-check: $group: not run: the build failed ($broken's, above)")
        echo "${results[${#results[@]} - 1]}"
        continue
    fi
    options=()
    while IFS= read -r option; do options+=("$option"); done < <(group_options "$group")
    # --filter: only that suite or test, in each group asked for (swift test's filters are or'ed: the group's are dropped).
    [[ -n $only ]] && options=(--filter "$only")
    for name in ${skips[@]+"${skips[@]}"}; do options+=(--skip "$name"); done
    quoted=$(printf '%q ' "${options[@]}")
    started=$(date +%s)
    out=$logs/$group.log
    # Inside the container: the probe, its verdict (exit 99 before any test when it fails), the tests, their cost.
    inside="mkdir -p .build && bash scripts/ci/server/probe.sh $SERVER_CHECK_NODE_PORT > .build/probe.txt; cat .build/probe.txt; source scripts/ci/server/lib.sh && unfit=\$(container_unfit \"\$(cat .build/probe.txt)\") || { echo \"server-check: UNFIT: \$unfit: no test runs\"; exit 99; }; bash scripts/test.sh $quoted; tested=\$?; $cost; exit \$tested"
    if [[ -n $dry ]]; then
        step nice -n "$nice" podman run --rm "${user[@]}" "${caps[@]}" "${volumes[@]}" "${environment[@]}" "${testing[@]}" -w "$run" "$image" bash -c "$inside"
        results+=("server-check: $group: (dry run) 0 s")
        continue
    fi
    echo "server-check: $(date +%H:%M:%S) $group: started (log: $out)"
    # The probe's word is this group's, never an earlier group's left in the run's folder.
    rm -f "$run/.build/probe.txt"
    # SIGPIPE back to its default for the container and the tests in it, as on GitHub's runner (an ignored signal
    # outlives exec).
    ( trap - PIPE; exec nice -n "$nice" podman run --rm "${user[@]}" "${caps[@]}" "${volumes[@]}" "${environment[@]}" "${testing[@]}" -w "$run" "$image" bash -c "$inside" ) \
        > "$out" 2>&1 &
    container=$!
    # A line a minute while it runs (so the lead and the ssh connection hear something), its end looked for each second.
    ticks=0
    while kill -0 "$container" 2> /dev/null; do
        sleep 1
        (( ++ticks % 60 == 0 )) || continue
        read -r passed failed < <(test_counts "$out")
        echo "server-check: $group: $(( ticks / 60 )) min: $passed passed, $failed failed so far"
    done
    wait "$container"
    ran=$?
    took=$(( $(date +%s) - started ))
    probe=$(cat "$run/.build/probe.txt" 2> /dev/null)
    if [[ -z $probe ]]; then
        # No probe: the container never started (podman's own error is in the log, which failing_lines doesn't read).
        { echo "server-check: $group: the test container didn't start (exit $ran); the log's last lines:"; tail -n 15 "$out"; } >> "$logs/failures.txt"
        ran=99
    elif ! unfit=$(container_unfit "$probe"); then
        echo "server-check: $group: the test container was unfit ($unfit: ${probe//$'\n'/; }): its result is void" >> "$logs/failures.txt"
        ran=99
    fi
    { echo "== $group"; failing_lines "$out"; } >> "$logs/failures.txt"
    read -r passed failed < <(test_counts "$out")
    # What the group cost (the load, its nice, the cgroup's throttling and peaks), with the results it goes back with.
    cost_line=$(grep -a '^server-check: load ' "$out" | tail -n 1)
    if (( ran == 0 )); then
        results+=("server-check: $group: PASS $took s ($passed passed, $failed failed)")
    elif (( ran != 99 )) && first=$(build_failure "$out"); then
        results+=("server-check: $group: BUILD FAILED $took s: ${first:0:300}")
        status=1 broken=$group
        # A module cache made at another path is never mended by a build: the folder goes, dated, for the next run.
        if module_cache_moved "$out"; then
            aside=$ci/build-set-aside$suffix-$(date +%Y%m%d-%H%M%S)
            mv "$run/.build" "$aside" && echo "server-check: its module cache was made at another path: the build folder is set aside as $aside; the next run builds from nothing"
            mkdir -p "$run/.build" && echo "$run" > "$built_at"
        fi
    else
        results+=("server-check: $group: FAIL $took s (exit $ran; $passed passed, $failed failed)")
        status=1
    fi
    echo "${results[${#results[@]} - 1]}"
    [[ -n $cost_line ]] && { results+=("server-check: $group: ${cost_line#server-check: }"); echo "${results[${#results[@]} - 1]}"; }
done
results+=("$skipsaid")
[[ -z $dry ]] && printf '%s\n' "${results[@]}" > "$logs/summary.txt"
[[ -z $dry ]] && rm -f "$lock"
printf '%s\n' "${results[@]}"
exit $status
