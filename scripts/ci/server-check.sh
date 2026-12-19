#!/bin/bash
# scripts/ci/server-check.sh [--host vsci@HOST] [--dry-run] [--nice N] [--width N] [--lane N] [--wait MIN] [--errand-walk] [--filter NAME] [--stop] [GROUP...]: the Linux suites of HEAD on the Linux server,
# before a push (docs/process/v2-server-ci.md). Run on the Mac, in the clone, by the lead. Not a GitHub run: the
# installers still take only `v2 linux` and `v2 macos`.
#   GROUP: platform, core, pages, host (the `v2 linux` jobs); all four by default.
#   --host: the account and machine, vsci@linuxhost by default; any account but vsci is refused: the user's account runs
#           their live node there.
#   --dry-run: says every step, here and on the server (scripts/ci/server/vsci-run.sh --dry-run, run here), contacts
#           nothing.
# It refuses uncommitted changes (the bundle holds commits only), bundles HEAD (only what the server lacks, after the
# first time), sends it over ssh, runs scripts/ci/server/vsci-run.sh there (this commit's copy, on ssh's stdin), and
# copies back the failing tests' lines and the summary (.build/server-check/COMMIT-failures.txt and -summary.txt; the
# whole logs stay on the server in ~vsci/ci/logs/COMMIT/). While a group runs, a progress line a minute; last, one line a
# CI job mirrored, "server-check: GROUP: PASS|FAIL <seconds> s (P passed, F failed)"; exit 0 only when all passed.
#   --nice N: the test containers' priority on the server, 0 (the default) to 19 (scripts/ci/server/vsci-run.sh says
#           why 0: at 10, beside the user's own work, the session host timed out).
#   --width N: Swift tests at once on the server, 1 to 12 (the default; vsci-run.sh says why fewer may time out less).
#   --errand-walk: runs ErrandCrashTests' exhaustive walk too (VS_ERRAND_CRASH_WALK=1: every boundary of every
#           scenario, about half an hour; the v2 nightly runs it; without it the suite runs its short smoke alone).
#   --filter NAME: only that suite or test (`Suite` or `Suite/test`: letters, digits, _ . /) in each group asked for,
#           for one test's repeated runs; the summary's counts are that test's.
#   --stop: ends the run on the server instead (scripts/ci/server/stop.sh): stopping this command on the Mac doesn't,
#           the server side goes on, and the next run waits for its lane. Alone it ends every lane's run, another
#           worker's too; with --lane N, lane N's alone (a run says its lane in its first lines).
# Lanes (scripts/ci/server/lanes.sh; docs/process/v2-server-ci.md, "Lanes"): the server runs two checks side by side
# once ~vsci/ci/lanes says 2 (SETUP-second-lane.md), each in a work folder of its own with half the cores. A run takes
# the first free lane and says which ("server-check: lane 2 of 2: /home/vsci/ci/work-2"); lane 2's logs are in
# ~vsci/ci/logs/COMMIT/lane-2/.
#   --lane N: lane N and no other (1 or 2), e.g. to keep one lane's build warm for one branch.
#   --wait MIN: with no lane free, how long the run waits for one on the server (a line a minute), 0 to 120 minutes,
#           30 by default; then, or at once with 0, "server-check: refused: no free lane (…who holds each…)", exit 5.
# Two checks of one commit from one clone at once write the same files under .build/server-check/: run those from two clones.
# SSH=PROGRAM names another ssh (this script's own tests).
set -uo pipefail
cd "$(dirname "$0")/../.."
host=vsci@linuxhost dry="" stop="" nice=0 width=12 walk=() only=() groups=() lane=() wait=30
while (( $# )); do
    case $1 in
        --lane) [[ ${2:-} =~ ^[12]$ ]] || { echo "server-check: --lane takes 1 or 2, not ${2:-nothing}"; exit 2; }; lane=(--lane "$2"); shift 2 ;;
        --wait) [[ ${2:-} =~ ^(0|[1-9][0-9]?|1[01][0-9]|120)$ ]] || { echo "server-check: --wait takes 0 to 120 minutes, not ${2:-nothing}"; exit 2; }; wait=$2; shift 2 ;;
        --host) [[ -n ${2:-} ]] || { echo "server-check: --host needs vsci@HOST"; exit 2; }; host=$2; shift 2 ;;
        --dry-run) dry=1; shift ;;
        --stop) stop=1; shift ;;
        --errand-walk) walk=(--errand-walk); shift ;;
        --filter) [[ ${2:-} =~ ^[A-Za-z0-9_./]+$ ]] || { echo "server-check: --filter takes a suite or test name (letters, digits, _ . /), not ${2:-nothing}"; exit 2; }; only=(--filter "$2"); shift 2 ;;
        --nice) [[ ${2:-} =~ ^([0-9]|1[0-9])$ ]] || { echo "server-check: --nice takes 0 to 19, not ${2:-nothing}"; exit 2; }; nice=$2; shift 2 ;;
        --width) [[ ${2:-} =~ ^([1-9]|1[0-2])$ ]] || { echo "server-check: --width takes 1 to 12, not ${2:-nothing}"; exit 2; }; width=$2; shift 2 ;;
        platform|core|pages|host) groups+=("$1"); shift ;;
        *) echo "server-check: no option or CI job $1 (scripts/ci/server-check.sh [--host vsci@HOST] [--dry-run] [--nice N] [--width N] [--lane N] [--wait MIN] [--errand-walk] [--filter NAME] [--stop] [platform|core|pages|host]...)"; exit 2 ;;
    esac
done
(( ${#groups[@]} )) || groups=(platform core pages host)
[[ $host =~ ^vsci@[A-Za-z0-9.-]+$ ]] || { echo "server-check: refused: the server check runs as vsci alone, not $host"; exit 2; }
ssh=${SSH:-ssh}
# A run takes an hour at worst: ssh asks the server every 30 s whether it's there, so a quiet link isn't dropped as idle
# by something between (the server prints a progress line a minute too), and a dead one ends the command in 3 minutes.
alive=(-o ServerAliveInterval=30 -o ServerAliveCountMax=6)
# The server side's scripts go on ssh's stdin, scripts/ci/server/lanes.sh (the lanes, as functions) ahead of each.
if [[ -n $stop ]]; then
    which=${lane[1]:-} whose="the run of every lane"
    [[ -n $which ]] && whose="the run of lane $which alone"
    if [[ -n $dry ]]; then echo "server-check: dry-run: cat scripts/ci/server/lanes.sh scripts/ci/server/stop.sh | $ssh $host bash -s${which:+ -- $which}   ($whose)"; exit 0; fi
    "$ssh" "$host" bash -s ${which:+-- "$which"} < <(cat scripts/ci/server/lanes.sh scripts/ci/server/stop.sh)
    exit
fi

commit=$(git rev-parse HEAD) || exit 2
if [[ -n $(git status --porcelain --untracked-files=no) ]]; then
    [[ -n $dry ]] || { echo "server-check: refused: uncommitted changes, which a bundle doesn't carry: commit them first"; exit 2; }
    echo "server-check: dry-run: (uncommitted changes here: a real run refuses them)"
fi
folder=.build/server-check
bundle=$folder/$commit.bundle
say() { echo "server-check: ${dry:+dry-run: }$*"; }
# The bundle's place on the server: this commit's own file, there whole or not at all (written beside it, then renamed),
# so two checks sent at once (one a lane) never read each other's half-written bundle.
receive="mkdir -p ci/incoming && cat > ci/incoming/$commit.bundle.\$\$ && mv -f ci/incoming/$commit.bundle.\$\$ ci/incoming/$commit.bundle"

if [[ -n $dry ]]; then
    say "git for-each-ref refs/heads refs/remotes refs/tags | $ssh $host 'what of these, and of its own heads, it has'   (the base)"
    say "git bundle create $bundle HEAD --not BASES   (the commits this clone has too and HEAD doesn't precede; the whole branch when none)"
    say "$ssh $host '$receive' < $bundle"
    say "cat scripts/ci/server/lanes.sh scripts/ci/server/vsci-run.sh | $ssh ${alive[*]} $host bash -s -- --nice $nice --width $width --wait $wait ${lane[*]:+${lane[*]} }${walk[*]:+${walk[*]} }${only[*]:+${only[*]} }$commit ${groups[*]}   (as here:)"
    bash scripts/ci/server/vsci-run.sh --dry-run --nice "$nice" --width "$width" --wait "$wait" ${lane[@]+"${lane[@]}"} ${walk[@]+"${walk[@]}"} ${only[@]+"${only[@]}"} "$commit" "${groups[@]}" | sed 's/^/    /'
    say "$ssh $host cat LOGS/failures.txt > $folder/$commit-failures.txt   (LOGS: the run's \"server-check: logs:\" line, ci/logs/$commit in lane 1, ci/logs/$commit/lane-2 in lane 2)"
    say "$ssh $host cat LOGS/summary.txt > $folder/$commit-summary.txt"
    exit 0
fi

mkdir -p "$folder"
# The bases: the commits both sides have, so the bundle carries only what's past them. The server says which of this
# clone's branch, remote and tag tips it holds, and names its own heads (the commits it checked before); a base is one
# this clone has too, isn't HEAD, and isn't a commit HEAD precedes (the bundle would be empty). None: the whole branch.
# (Only the last head the server checked was the base until 2e1ead72: the join's cb3490b6, which this clone never had,
# so 150135a0 went as the whole branch, 396 MB, 17 minutes on the link.)
bases=()
while read -r sha kind _; do
    [[ $sha =~ ^[0-9a-f]{40}$ && $kind == commit && $sha != "$commit" ]] || continue
    # ${…:-}: macOS's /bin/bash 3.2 takes an empty array for an unbound one under set -u.
    [[ " ${bases[*]:-} " == *" $sha "* ]] && continue
    git cat-file -e "$sha^{commit}" 2> /dev/null || continue
    git merge-base --is-ancestor HEAD "$sha" 2> /dev/null && continue
    bases+=("$sha")
done < <(git for-each-ref --format='%(objectname)' refs/heads refs/remotes refs/tags | sort -u \
    | "$ssh" "$host" "git -C ci/repo.git for-each-ref --format='%(objectname) commit' refs/heads 2> /dev/null; git -C ci/repo.git cat-file --batch-check 2> /dev/null")
if (( ${#bases[@]} )) && git bundle create -q "$bundle" HEAD --not "${bases[@]}" 2> /dev/null; then
    said="${#bases[@]} base(s) the server has"
else
    git bundle create -q "$bundle" HEAD || exit 1
    said="the whole branch: the server has none of this clone's commits"
fi
say "$commit → $host: bundle $(du -k "$bundle" | cut -f1) KB, $said"
"$ssh" "$host" "$receive" < "$bundle" || { echo "server-check: the bundle didn't reach $host"; exit 1; }
"$ssh" "${alive[@]}" "$host" bash -s -- --nice "$nice" --width "$width" --wait "$wait" ${lane[@]+"${lane[@]}"} ${walk[@]+"${walk[@]}"} ${only[@]+"${only[@]}"} "$commit" "${groups[@]}" \
    < <(cat scripts/ci/server/lanes.sh scripts/ci/server/vsci-run.sh) | tee "$folder/$commit.out"
status=${PIPESTATUS[0]}
# The run's logs on the server: its lane's folder, as the run said ("server-check: logs: ci/logs/COMMIT[/lane-2]").
# A run that took no lane (refused, or the link dropped before) said none, and there is nothing of its own to copy.
logs=$(sed -n "s|^server-check: logs: \(ci/logs/$commit\(/lane-[0-9]\)\{0,1\}\)\$|\1|p" "$folder/$commit.out" | tail -n 1)
if [[ -z $logs ]]; then
    (( status == 255 )) && echo "server-check: the ssh link dropped before the run took a lane: nothing ran for it on the server"
    exit "$status"
fi
"$ssh" "$host" cat "$logs/failures.txt" > "$folder/$commit-failures.txt" 2> /dev/null
"$ssh" "$host" cat "$logs/summary.txt" > "$folder/$commit-summary.txt" 2> /dev/null
if (( status == 255 )); then
    echo "server-check: the ssh link dropped. With linger on for vsci the run goes on on the server (without, its container may have ended with the link). Its result, once it ends: $ssh $host cat $logs/summary.txt (failing lines: $logs/failures.txt)"
fi
if (( status != 0 )); then
    echo "server-check: failing lines: $folder/$commit-failures.txt (whole logs: $host:$logs/)"
    grep -E '^(== |✘ |WEB TEST FAILED|server-check: )' "$folder/$commit-failures.txt" | head -40
fi
exit "$status"
