#!/bin/bash
# scripts/ci/server/stop.sh: ends the server check's run on the server, as vsci (scripts/ci/server-check.sh --stop
# sends it over ssh, on stdin). Stopping server-check.sh on the Mac doesn't: the server side goes on (round 1's went on
# for an hour and a half, as root, beside the next run). It ends:
#   1. the running vsci-run.sh of each lane, by the pid in its lock (~/ci/work.lock, ~/ci/work-2.lock), and any other
#      (`bash -s -- [--nice N] [--width N] COMMIT`: one waiting for a lane, or an earlier version of the script,
#      which kept no lock), so it starts no further group;
#   2. every container of vsci's (vsci runs nothing else), given 10 s each.
# stop.sh N (server-check.sh --stop --lane N) ends lane N's run alone: the script its lock names and the containers
# labelled with it (lane 1's: the unlabelled too). The other lane's check, someone else's, goes on.
# Says what it ended, or that nothing ran. Only vsci's own processes and containers: it refuses any other account.
# scripts/ci/server/lanes.sh comes ahead of it on ssh's stdin (server-check.sh sends both).
set -uo pipefail
[[ $(id -un) == vsci ]] || { echo "server-check: refused: --stop runs as vsci alone, not $(id -un)"; exit 3; }
declare -F lane_containers > /dev/null || source "$(dirname "${BASH_SOURCE[0]:-.}")/lanes.sh" 2> /dev/null \
    || { echo "server-check: no scripts/ci/server/lanes.sh: scripts/ci/server-check.sh sends it ahead of this script"; exit 2; }
only=${1:-}
[[ -z $only || $only =~ ^[12]$ ]] || { echo "server-check: --stop takes lane 1 or 2, not $only"; exit 2; }
ended=0
pids=()
for lane in ${only:-1 2}; do
    holder=$(cat "$(lane_folder "$HOME/ci" "$lane").lock" 2> /dev/null)
    [[ $holder =~ ^[0-9]+$ && " ${pids[*]:-} " != *" $holder "* ]] && kill -0 "$holder" 2> /dev/null && pids+=("$holder")
done
if [[ -z $only ]]; then
    while read -r pid; do
        [[ $pid =~ ^[0-9]+$ && $pid != "$$" && " ${pids[*]:-} " != *" $pid "* ]] && pids+=("$pid")
    done < <(pgrep -u "$(id -u)" -f '^bash -s -- (--[a-z-]+ ([A-Za-z0-9_./]+ )?)*[0-9a-f]{40}( |$)' 2> /dev/null)
fi
for pid in ${pids[@]+"${pids[@]}"}; do
    what=$(tr '\0' ' ' < "/proc/$pid/cmdline" 2> /dev/null | cut -c1-80)
    kill "$pid" 2> /dev/null && { echo "server-check: stopped the server script, pid $pid ($what)"; ended=1; }
done
if [[ -n $only ]]; then containers=$(lane_containers "$only"); else containers=$(podman ps --quiet 2> /dev/null | paste -sd' ' -); fi
if [[ -n $containers ]]; then
    # shellcheck disable=SC2086
    podman stop --time 10 $containers > /dev/null && echo "server-check: stopped vsci's containers${only:+ of lane $only}: $containers"
    ended=1
fi
(( ended )) || echo "server-check: nothing was running"
exit 0
