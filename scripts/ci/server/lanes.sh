# scripts/ci/server/lanes.sh: the server check's lanes, as functions. scripts/ci/server-check.sh sends this file ahead
# of scripts/ci/server/vsci-run.sh on ssh's stdin (the lane is taken before any checkout exists to read a file from);
# vsci-run.sh run as a file sources it, and so does ServerCheckScriptTests. docs/process/v2-server-ci.md, "Lanes".
#
# A lane is one check's own work folder under ~vsci/ci, with everything a run writes while another runs:
#   lane 1: ~/ci/work    its lock ~/ci/work.lock    (the one folder there was before lanes: its build stays warm)
#   lane 2: ~/ci/work-2  its lock ~/ci/work-2.lock
# The checkout and its .build are the lane's alone, and so are its dependency cache (a Podman volume), its seccomp
# profile and its containers (labelled vsci-ci-lane=N). A test container has no network and a filesystem of its own, so
# its ports, its sockets and its home are its own already. The lanes share ~/ci/repo.git and the image, which are only
# written under ~/ci/shared.lock.
# ~/ci/lanes says how many lanes a run may pick from: 2, or 1 (also when the file isn't there, or says anything else).
# A script from before lanes (a branch without this file) works in lane 1's folder under lane 1's lock, and refuses
# while any container of vsci's runs: beside it a run here takes lane 2, and it waits for both lanes.

# What a test container of one lane may take when the server has $1 lanes and $2 cores: "CPUS MEMORY". One lane: 12
# cpus and 24g, as before lanes. Two: half the cores each, and 20g each (a core group's cgroup peaked at 15 to 19 GB,
# file cache included, and two lanes at 24g would be more than the machine has beside the user's own work).
lane_limits() {
    if (( $1 >= 2 )); then
        echo "$(( $2 / 2 > 0 ? $2 / 2 : 1 )) 20g"
    else
        echo "12 24g"
    fi
}

# How many lanes $1 (~/ci) has: 2 when its `lanes` file says so, else 1.
lane_count() {
    local said
    said=$(cat "$1/lanes" 2> /dev/null)
    if [[ $said == 2 ]]; then echo 2; else echo 1; fi
}

# Lane $2's work folder in $1 (~/ci).
lane_folder() {
    if [[ $2 == 1 ]]; then echo "$1/work"; else echo "$1/work-$2"; fi
}

# Lane $1's name for what it doesn't share (the cache volume, the seccomp profile, a build set aside): nothing for
# lane 1, whose names are the ones there were before lanes, "-N" after.
lane_suffix() {
    if [[ $1 == 1 ]]; then echo ""; else echo "-$1"; fi
}

# Takes the lock file $1 for the process $2: 0 when the file now names $2. A lock whose process is gone is taken over,
# one process at a time (under $1.takeover, so two that find it stale don't each remove the other's new lock).
hold_lock() {
    local file=$1 pid=$2 holder taken=1
    ( set -o noclobber; echo "$pid" > "$file" ) 2> /dev/null && return 0
    holder=$(cat "$file" 2> /dev/null)
    [[ $holder =~ ^[0-9]+$ ]] && kill -0 "$holder" 2> /dev/null && return 1
    if ! ( set -o noclobber; echo "$pid" > "$file.takeover" ) 2> /dev/null; then
        # Someone else is taking it over, unless that one died in the act: then its mark goes, and the next try takes it.
        holder=$(cat "$file.takeover" 2> /dev/null)
        [[ $holder =~ ^[0-9]+$ ]] && kill -0 "$holder" 2> /dev/null || rm -f "$file.takeover"
        return 1
    fi
    holder=$(cat "$file" 2> /dev/null)
    if ! { [[ $holder =~ ^[0-9]+$ ]] && kill -0 "$holder" 2> /dev/null; }; then
        rm -f "$file"
        ( set -o noclobber; echo "$pid" > "$file" ) 2> /dev/null && taken=0
    fi
    rm -f "$file.takeover"
    return $taken
}

# The running containers of lane $1, their ids on one line: those labelled vsci-ci-lane=$1 and, for lane 1, those with
# no lane label at all (a run of the script as it was before lanes, which works in lane 1's folder).
lane_containers() {
    local lane=$1 id label ids=()
    while read -r id label; do
        [[ -n $id ]] || continue
        if [[ $label == "$lane" || (-z $label && $lane == 1) ]]; then ids+=("$id"); fi
    done < <(podman ps --format '{{.ID}} {{index .Labels "vsci-ci-lane"}}' 2> /dev/null)
    echo "${ids[*]:-}"
}

# Why lane $2 of $1 (~/ci) isn't free, after hold_lock refused its lock.
lane_holder() {
    local holder
    holder=$(cat "$(lane_folder "$1" "$2").lock" 2> /dev/null)
    echo "another server check (pid ${holder:-unread}) is running in $(lane_folder "$1" "$2")"
}

# claim_lane CI PID WAIT POLL LANE...: takes the first free lane of LANE... in CI (~/ci) for the process PID, and sets
# `lane` to it. A lane is free when no live process holds its lock and none of its containers runs (one outlives its
# script when that script is stopped: --stop ends it). With none free it waits, trying every POLL seconds and saying
# who holds each lane once a minute, for WAIT seconds at most; then (at once when WAIT is 0) it says "refused", with
# each lane's holder, and returns 5. It returns 5 too, saying nothing, once its waiting line can't be written.
lane=""
claim_lane() {
    local ci=$1 pid=$2 wait=$3 poll=$4 candidate running busy said="" started=$SECONDS waited
    shift 4
    while :; do
        busy=()
        for candidate in "$@"; do
            if ! hold_lock "$(lane_folder "$ci" "$candidate").lock" "$pid"; then
                busy+=("lane $candidate: $(lane_holder "$ci" "$candidate")")
                continue
            fi
            running=$(lane_containers "$candidate")
            if [[ -n $running ]]; then
                rm -f "$(lane_folder "$ci" "$candidate").lock"
                busy+=("lane $candidate: a container of an earlier run still runs ($running): scripts/ci/server-check.sh --stop ends it")
                continue
            fi
            lane=$candidate
            return 0
        done
        waited=$(( SECONDS - started ))
        if (( waited >= wait )); then
            local IFS=';'
            echo "server-check: refused: no free lane$( (( wait > 0 )) && echo " after $(( waited / 60 )) min") (${busy[*]})"
            return 5
        fi
        if [[ -z $said ]] || (( SECONDS - said >= 60 )); then
            said=$SECONDS
            # A line nobody can read (the ssh link is gone, SIGPIPE ignored by the caller): nobody waits for this run.
            ( IFS=';'; echo "server-check: waiting for a lane, $(( (wait - waited) / 60 )) min more at most (${busy[*]})" ) 2> /dev/null \
                || return 5
        fi
        sleep "$poll"
    done
}

# Holds the lock file $1 for the process $2, waiting while a live process has it (the short writes the lanes share:
# the fetch into ~/ci/repo.git, the image's build), saying $3 once if it must wait.
wait_lock() {
    local said=""
    until hold_lock "$1" "$2"; do
        [[ -n $said ]] || { echo "server-check: $3"; said=1; }
        sleep 1
    done
}
