#!/bin/bash
# scripts/ci/macos-launchd-start.sh: the installed host's first real start under launchd, on the hosted Mac (the `v2
# macos install` workflow's `launchd-start` job). The incident of 2026-12-01: the Mac's switch-on stopped at its first
# launchd start, the host refusing with "a checked node start holds registered ports its job never gives it", which no
# test or CI job could show, since none had started the installed, signed, hardened host from a LaunchAgent. This does,
# as far as a runner can go without a person: up to where the host waits for the record's key, which `vibeswitcher
# start` gives after Touch ID.
#
#   1. the build: this checkout's HEAD in a scratch clone, with the Mac node switched on (`MacRecordKey.isCheckedMacNode
#      = true`, one line, a scratch commit; left alone when the commit has it on already): with the switch off a `--node`
#      host on the Mac stops at "isn't built for the Mac yet", before every check this job is for
#   2. installed by scripts/install-node-mac.sh into a scratch prefix (its test flags, as macos-install-dry-run.sh)
#   3. the node's record of that build (the installed node-pins-mac.sh, with the runner's passwordless sudo): the
#      checked start reads it from /Library/Application Support/VibeSwitcher/node-<uid>.pins and nowhere else
#   4. the agent the installed `vibeswitcher agent-plist` prints, with one change, its Label: a scratch label
#      (dev.vibeswitcher.node.ci-…), never dev.vibeswitcher.node; the file in the scratch folder, not ~/Library/LaunchAgents
#   5. `launchctl bootstrap gui/<uid> FILE`, `launchctl kickstart`, then the host's log is watched:
#        passed   "The node's record is locked. Run vibeswitcher start in Terminal." and the job still running: the host
#                 got through its checked start (the record, its own code, its server), cleared its registered ports
#                 (vibeswitcher-host/main.swift, "A checked start clears its registered ports"), took its lock, and
#                 waits for the key. The next step is a person's (Touch ID): the job stops here.
#        failed   a "vibeswitcher-host: not started: …" line (shown, and as the job's error), the job ending without
#                 either line, or neither within 60 s
#   6. always, passed or failed or interrupted: `launchctl bootout` of the scratch label, waited for; then the record,
#      and the node's folder this run made, removed
#
# Where it runs: only on a GitHub-hosted CI runner (GITHUB_ACTIONS and CI true, RUNNER_TEMP set, RUNNER_ENVIRONMENT
# github-hosted: a self-hosted runner, which isn't thrown away, is refused), in the runner's own account and its
# gui/<uid> launchd domain, and only when that account has no ~/.vibeswitcher, no node's record, and no job or agent
# file of the node's label: a Mac that has any of them is somebody's, and is refused before anything is built. One
# thing can't be scratch: a checked start takes its home from the user database (never HOME), so the node's data root
# is the runner account's ~/.vibeswitcher/v2/node; this run makes it and removes it.
#
# scripts/ci/macos-launchd-start.sh --dry-run   on any Mac (plutil, PlistBuddy): no launchctl, no sudo, no build, nothing
#   outside a scratch folder. The same watch and bootout run against a stand-in launchctl and four stand-in hosts (one
#   that waits for the key, one that refuses with the incident's line, one that ends without a word, one that says
#   nothing), and the switch's edit and the label's check against fixtures. The real run starts with it too.
#
# Exit 0 when the host reached its wait for the key and its job was booted out; 1 otherwise, each failure said; 2 when
# refused (not a CI runner, or the account isn't empty of a node).
set -uo pipefail
cd "$(dirname "$0")/../.." || exit 1
repo=$PWD

dry_run=0
case ${1:-} in
    "") ;;
    --dry-run) dry_run=1 ;;
    -h | --help) sed -n '2,40p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "usage: scripts/ci/macos-launchd-start.sh [--dry-run]"; exit 2 ;;
esac

# shellcheck source=../lib/scratch.sh
source scripts/lib/scratch.sh
scratch_tmpdir launchd-start
work=$tool_scratch

node_label=dev.vibeswitcher.node
waiting_line="The node's record is locked. Run vibeswitcher start in Terminal."
refusal_mark="vibeswitcher-host: not started:"
switch_file=Sources/VibeCore/V2/MacRecordKey.swift
switch_off="    public static let isCheckedMacNode = false"
switch_on="    public static let isCheckedMacNode = true"

# --- launchctl: the system's, or the dry run's stand-in ----------------------------------------------------------------
# The stand-in keeps one job: $fake/plist (what was bootstrapped) and $fake/pid (what kickstart started from it). Its
# `print` says what this script reads of the real one: a line `pid = N` while the job's process runs.
fake=$work/fake
fake_launchctl() {
    local verb=$1
    shift
    case $verb in
        bootstrap)
            [[ ! -e $fake/plist ]] || return 37
            mkdir -p "$fake" && cp "$2" "$fake/plist" ;;
        kickstart)
            [[ -e $fake/plist ]] || return 113
            local program log
            program=$(/usr/libexec/PlistBuddy -c "Print :ProgramArguments:0" "$fake/plist") || return 1
            log=$(/usr/libexec/PlistBuddy -c "Print :StandardErrorPath" "$fake/plist") || return 1
            "$program" --node > /dev/null 2>> "$log" < /dev/null &
            echo $! > "$fake/pid" ;;
        print)
            [[ -e $fake/plist ]] || return 113
            echo "$1 = {"
            if [[ -e $fake/pid ]] && kill -0 "$(cat "$fake/pid")" 2> /dev/null; then
                printf '\tstate = running\n\tpid = %s\n' "$(cat "$fake/pid")"
            else
                printf '\tstate = not running\n\tlast exit code = 1\n'
            fi
            echo "}" ;;
        bootout)
            [[ -e $fake/plist ]] || return 113
            if [[ -e $fake/pid ]]; then
                kill "$(cat "$fake/pid")" 2> /dev/null
                wait "$(cat "$fake/pid")" 2> /dev/null
            fi
            rm -f "$fake/plist" "$fake/pid" ;;
        *) return 64 ;;
    esac
}
use_fake=0
lc() {
    if ((use_fake)); then fake_launchctl "$@"; else /bin/launchctl "$@"; fi
}

# --- the job: started, watched, booted out -----------------------------------------------------------------------------
# refusal_in LOG: the host's first "not started" line there, or nothing.
refusal_in() {
    [[ -f $1 ]] && grep -m 1 -F -- "$refusal_mark" "$1"
}

# start_and_watch DOMAIN LABEL PLIST LOG PATIENCE: bootstraps PLIST, kickstarts DOMAIN/LABEL and watches LOG for
# PATIENCE seconds. 0 when the host waits for the record's key; else 1, $verdict the reason (the host's own line when
# it gave one). $bootstrapped is 1 from the bootstrap on: what boot_out reads.
verdict=""
bootstrapped=0
booted_target=""
start_and_watch() {
    local domain=$1 label=$2 plist=$3 log=$4 patience=$5
    local target=$domain/$label line pid printed seen_pid=0 started=$SECONDS
    verdict=""
    if [[ $label == "$node_label" || $label != "$node_label".* ]]; then
        verdict="the label $label isn't a scratch one (${node_label}.…): nothing was loaded"
        return 1
    fi
    if lc print "$target" > /dev/null 2>&1; then
        verdict="a job labelled $label is loaded already: nothing was loaded"
        return 1
    fi
    booted_target=$target
    bootstrapped=1
    if ! lc bootstrap "$domain" "$plist"; then
        verdict="launchctl bootstrap $domain $plist failed"
        return 1
    fi
    if ! lc kickstart "$target"; then
        verdict="launchctl kickstart $target failed"
        return 1
    fi
    while :; do
        # The log first: a host that refuses writes its line and ends, and the line is the answer, not the ending.
        if line=$(refusal_in "$log"); then
            verdict=$line
            return 1
        fi
        printed=$(lc print "$target" 2> /dev/null)
        pid=$(sed -n 's/^[[:space:]]*pid = \([0-9][0-9]*\)$/\1/p' <<< "$printed" | head -n 1)
        if [[ -n $pid ]]; then
            seen_pid=1
            if [[ -f $log ]] && grep -q -F -- "$waiting_line" "$log"; then
                echo "the host (pid $pid) waits for the record's key: $waiting_line"
                return 0
            fi
        # No process: one that was seen, one launchd says has exited (a number: "(never exited)" before a first run),
        # or none for 10 s after the kickstart.
        elif ((seen_pid || SECONDS - started >= 10)) || grep -q -E '^[[:space:]]*last exit code = [0-9]+' <<< "$printed"; then
            # Ended: its last word may have been written between the two looks.
            if line=$(refusal_in "$log"); then
                verdict=$line
            else
                verdict="the job's process ended without the host saying why, before it waited for the record's key"
            fi
            return 1
        fi
        if ((SECONDS - started >= patience)); then
            verdict="the host neither refused nor waited for the record's key within $patience s"
            return 1
        fi
        sleep 0.2
    done
}

# boot_out: the job out of launchd, waited for (30 s). 0 when no job of the target is loaded afterwards (or none was
# ever bootstrapped); 1 when it is still there. Safe to call twice.
boot_out() {
    ((bootstrapped)) || return 0
    local target=$booted_target started=$SECONDS
    lc bootout "$target" > /dev/null 2>&1
    while lc print "$target" > /dev/null 2>&1; do
        if ((SECONDS - started >= 30)); then
            echo "FAIL: $target is still loaded 30 s after launchctl bootout"
            return 1
        fi
        sleep 0.2
        lc bootout "$target" > /dev/null 2>&1
    done
    bootstrapped=0
    echo "booted out: no job $target is loaded"
}

# switch_on_in TREE: the Mac node switched on in TREE's source. Prints "on" (it was), "switched" (this made it so);
# 1 when the line isn't there exactly once, either way.
switch_on_in() {
    local file=$1/$switch_file off on
    [[ -f $file ]] || { echo "no $switch_file"; return 1; }
    off=$(grep -c -x -F -- "$switch_off" "$file")
    on=$(grep -c -x -F -- "$switch_on" "$file")
    if [[ $off == 0 && $on == 1 ]]; then
        echo on
    elif [[ $off == 1 && $on == 0 ]]; then
        awk -v off="$switch_off" -v on="$switch_on" '$0 == off { print on; next } { print }' "$file" > "$file.switched" \
            && mv "$file.switched" "$file" && echo switched
    else
        echo "$switch_file holds the switch's line $off times off and $on times on, not once"
        return 1
    fi
}

# runner_refusal GITHUB_ACTIONS CI RUNNER_TEMP RUNNER_ENVIRONMENT: why the real run isn't for this machine, or nothing.
# Only a GitHub-hosted runner, a machine thrown away after the job (RUNNER_ENVIRONMENT, as scripts/test.sh tells them
# apart): a self-hosted runner sets the first three too, and a run killed mid-way would leave it the record, the job and
# the node's folder.
runner_refusal() {
    if [[ $1 != true || $2 != true || -z $3 ]]; then
        echo "the launchd start loads a job and writes the node's record: only on a CI runner (elsewhere: --dry-run)"
    elif [[ $4 != github-hosted ]]; then
        echo "the launchd start loads a job and writes the node's record: only on a GitHub-hosted runner, which is thrown away after the job, not a self-hosted one (RUNNER_ENVIRONMENT is '$4')"
    fi
}

# relabel PLIST LABEL: PLIST's Label made LABEL, and nothing else. 1 when it can't be, or the label isn't a scratch one.
relabel() {
    [[ $2 == "$node_label".?* ]] || return 1
    /usr/bin/plutil -replace Label -string "$2" "$1" || return 1
    [[ $(/usr/libexec/PlistBuddy -c "Print :Label" "$1") == "$2" ]]
}

# --- the dry run: the same watch and bootout, on stand-ins -------------------------------------------------------------
failures=0
fail_case() { echo "FAIL: $*"; failures=$((failures + 1)); }
pass_case() { echo "ok: $*"; }

self_check() {
    local dir=$work/self-check name plist log status pid
    use_fake=1
    mkdir -p "$dir"
    # Four hosts. Each stays in one process (exec), so the stand-in's bootout ends all of it.
    printf '#!/bin/bash\necho "vibeswitcher-host: %s" >&2\nexec sleep 600\n' "$waiting_line" > "$dir/waits"
    printf '#!/bin/bash\necho "%s a checked node start holds registered ports its job never gives it (or they can'"'"'t be read): refused" >&2\nexit 1\n' \
        "$refusal_mark" > "$dir/refuses"
    printf '#!/bin/bash\nexit 0\n' > "$dir/ends"
    printf '#!/bin/bash\nexec sleep 600\n' > "$dir/silent"
    chmod +x "$dir/waits" "$dir/refuses" "$dir/ends" "$dir/silent"
    for name in waits refuses ends silent; do
        plist=$dir/$name.plist
        log=$dir/$name.log
        cat > "$plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>$node_label</string>
<key>ProgramArguments</key><array><string>$dir/$name</string><string>--node</string></array>
<key>StandardErrorPath</key><string>$log</string>
</dict></plist>
PLIST
        relabel "$plist" "$node_label.dry-$name" || { fail_case "$name: the agent's label couldn't be changed"; continue; }
        start_and_watch gui/0 "$node_label.dry-$name" "$plist" "$log" 2
        status=$?
        pid=$(cat "$fake/pid" 2> /dev/null)
        case $name in
            waits) [[ $status == 0 ]] && pass_case "a host that waits for the key passes" || fail_case "a host that waits for the key: $verdict" ;;
            refuses)
                [[ $status == 1 && $verdict == "$refusal_mark a checked node start holds registered ports"* ]] \
                    && pass_case "a host that refuses fails with its line: $verdict" || fail_case "a host that refuses: status $status, $verdict" ;;
            ends) [[ $status == 1 && $verdict == *"ended without"* ]] && pass_case "a host that ends without a word fails" || fail_case "a host that ends: status $status, $verdict" ;;
            silent) [[ $status == 1 && $verdict == *"within 2 s"* ]] && pass_case "a host that says nothing fails after the wait" || fail_case "a silent host: status $status, $verdict" ;;
        esac
        boot_out > /dev/null || fail_case "$name: its job wasn't booted out"
        [[ ! -e $fake/plist ]] || fail_case "$name: the stand-in still holds its job"
        if [[ -n $pid ]] && kill -0 "$pid" 2> /dev/null; then fail_case "$name: its process $pid outlived the bootout"; fi
    done
    # The labels this never loads: the node's own, and one that isn't under it.
    plist=$dir/waits.plist
    for name in "$node_label" dev.example.job; do
        start_and_watch gui/0 "$name" "$plist" "$dir/label.log" 2
        [[ $? == 1 && $bootstrapped == 0 && ! -e $fake/plist ]] && pass_case "the label $name is never loaded" || fail_case "the label $name was loaded"
    done
    relabel "$plist" "$node_label" && fail_case "the agent's label was made the node's own"
    # The switch: off made on, on left, anything else refused.
    local tree
    for name in off on twice; do
        tree=$dir/tree-$name
        mkdir -p "$tree/$(dirname "$switch_file")"
        case $name in
            off) printf 'public enum MacRecordKey {\n%s\n}\n' "$switch_off" > "$tree/$switch_file" ;;
            on) printf 'public enum MacRecordKey {\n%s\n}\n' "$switch_on" > "$tree/$switch_file" ;;
            twice) printf '%s\n%s\n' "$switch_off" "$switch_on" > "$tree/$switch_file" ;;
        esac
        status=$(switch_on_in "$tree")
        case $name:$status in
            off:switched | on:on)
                [[ $(grep -c -x -F -- "$switch_on" "$tree/$switch_file") == 1 && $(grep -c -F -- "$switch_off" "$tree/$switch_file") == 0 ]] \
                    && pass_case "the switch, $name: $status" || fail_case "the switch, $name: the file isn't on afterwards" ;;
            twice:*"not once") pass_case "the switch's line twice is refused" ;;
            *) fail_case "the switch, $name: $status" ;;
        esac
    done
    # The runner: GitHub's own alone; a self-hosted one, and a Mac that is no runner, refused, each with its line.
    [[ -z $(runner_refusal true true "$work" github-hosted) ]] && pass_case "a GitHub-hosted runner is taken" || fail_case "a GitHub-hosted runner is refused"
    [[ $(runner_refusal true true "$work" self-hosted) == *"not a self-hosted one"* ]] && pass_case "a self-hosted runner is refused" \
        || fail_case "a self-hosted runner isn't refused with its line"
    [[ $(runner_refusal true true "$work" "") == *"not a self-hosted one"* ]] && pass_case "a runner that doesn't say whose it is is refused" \
        || fail_case "a runner with no RUNNER_ENVIRONMENT isn't refused"
    [[ $(runner_refusal "" "" "" github-hosted) == *"only on a CI runner"* ]] && pass_case "a Mac that is no runner is refused" || fail_case "a Mac that is no runner isn't refused"
    # This checkout's own line is one the edit knows.
    grep -q -x -F -e "$switch_off" -e "$switch_on" "$repo/$switch_file" && pass_case "$switch_file holds the switch's line" \
        || fail_case "$switch_file doesn't hold the switch's line as this script edits it"
    use_fake=0
    bootstrapped=0
    ((failures == 0))
}

if ((dry_run)); then
    self_check && { echo "the dry run holds: nothing was loaded, built or written outside $work"; exit 0; }
    echo "$failures failed"
    exit 1
fi

# --- the real run: a CI runner only ------------------------------------------------------------------------------------
[[ $(uname -s) == Darwin ]] || { echo "the launchd start: run on a Mac"; exit 2; }
refused=$(runner_refusal "${GITHUB_ACTIONS:-}" "${CI:-}" "${RUNNER_TEMP:-}" "${RUNNER_ENVIRONMENT:-}")
[[ -z $refused ]] || { echo "$refused"; exit 2; }
entry=$(/usr/bin/id -P) || exit 1
IFS=: read -r _ _ _ _ _ _ _ _ home _ <<< "$entry"
[[ $home == /* ]] || { echo "the user database gives no home folder"; exit 1; }
uid=$(/usr/bin/id -u)
[[ $uid != 0 ]] || { echo "the launchd start: not as root"; exit 2; }
domain=gui/$uid
record="/Library/Application Support/VibeSwitcher/node-$uid.pins"
record_folder=${record%/*}
for there in "$home/.vibeswitcher" "$record" "$home/Library/LaunchAgents/$node_label.plist"; do
    [[ ! -e $there && ! -L $there ]] || { echo "$there exists: this account has a node (or an app) of its own, and this run is for an empty runner"; exit 2; }
done
if /bin/launchctl print "$domain/$node_label" > /dev/null 2>&1; then
    echo "a job labelled $node_label is loaded in $domain: this run is for an empty runner"
    exit 2
fi
/bin/launchctl print "$domain" > /dev/null 2>&1 \
    || { echo "FAIL: the runner's account has no $domain launchd domain (no login session), where the node's agent is loaded"; exit 1; }
[[ -z $(git status --porcelain) ]] || { echo "the checkout isn't clean"; exit 1; }
record_folder_was=$([[ -e $record_folder ]] && echo there || echo none)

self_check || { echo "$failures failed in the script's own check: nothing was built or loaded"; exit 1; }
echo

# What the incident's install needed by hand, as this runner shows it (a note, never a failure): the install's toolchain
# check (exit 68) wants every folder from the developer folder up root's and writable by no one else, and Xcode's
# /Applications is root:admin 775. A hosted runner's Xcode isn't root's either, so the install below runs unchecked
# (--test-unchecked-toolchain). The other workaround, Xcode refusing to run from /Library/Developer, needs a second
# Xcode copied there: no runner shows it.
developer=${DEVELOPER_DIR:-$(xcode-select -p)}
echo "note: the folders the install's toolchain check walks on this runner (it refuses, 68, one that isn't root's or is group- or other-writable):"
walk=$developer
while :; do
    facts=$(/usr/bin/stat -L -f '%u %Su:%Sg %Lp' -- "$walk" 2> /dev/null) || facts="? missing 0"
    read -r owner names mode <<< "$facts"
    if [[ $owner != 0 ]] || ((8#$mode & 8#022)); then
        echo "  $names $mode $walk   <- refused by the check"
    else
        echo "  $names $mode $walk"
    fi
    [[ $walk == / ]] && break
    walk=${walk%/*}
    [[ -n $walk ]] || walk=/
done
echo

# cleanup: step 6, on every way out.
cleaned=0
cleanup() {
    ((cleaned)) && return 0
    cleaned=1
    local status=0
    boot_out || status=1
    if [[ -e $record ]]; then
        /usr/bin/sudo -n /bin/rm -f -- "$record" || { echo "FAIL: the node's record $record wasn't removed"; status=1; }
        [[ $record_folder_was == there ]] || /usr/bin/sudo -n /bin/rmdir -- "$record_folder" 2> /dev/null
    fi
    # This run's own: the start refused an account that had the folder.
    if [[ -e $home/.vibeswitcher ]]; then rm -rf -- "$home/.vibeswitcher" < /dev/null; fi
    return $status
}
on_exit cleanup

# 1. The build: HEAD with the Mac node switched on, pushed as v2 to a scratch origin.
src=$work/src
head=$(git rev-parse HEAD) || exit 1
git clone -q --no-checkout "$repo" "$src" && git -C "$src" checkout -q --detach "$head" || { echo "FAIL: can't clone the checkout"; exit 1; }
switched=$(switch_on_in "$src") || { echo "FAIL: $switched"; exit 1; }
if [[ $switched == switched ]]; then
    git -C "$src" -c user.name="v2 ci" -c user.email="ci@invalid" commit -q -m "CI only: the Mac node switched on for the launchd start" -- "$switch_file" \
        || { echo "FAIL: can't commit the switch"; exit 1; }
    echo "the Mac node switched on in a scratch commit on $head"
else
    echo "$head has the Mac node switched on already"
fi
commit=$(git -C "$src" rev-parse HEAD) || exit 1
origin=$work/origin.git
git init -q --bare "$origin" && git -C "$origin" config receive.shallowUpdate true \
    && git -C "$src" push -q "$origin" "HEAD:refs/heads/v2" || { echo "FAIL: can't make the scratch origin"; exit 1; }
# GitHub's answers (--test-github): the owner's push of the commit to v2, and no run.
mkdir -p "$work/green"
printf '%s\n' '[{"activity_type":"push","ref":"refs/heads/v2","after":"'"$commit"'","timestamp":"2026-12-05T00:00:00Z","actor":{"login":"acastellana"}}]' > "$work/green/activity.json"
printf '%s\n' '{"total_count":0,"workflow_runs":[]}' > "$work/green/runs.json"

# 2. Installed, as the dry run installs.
builds=$work/builds
/usr/bin/env -i HOME="$HOME" PATH=/usr/bin:/bin VIBESWITCHER_HEAVY_TIMEOUT=50m /bin/bash -p "$src/scripts/install-node-mac.sh" "$commit" \
    --prefix "$builds" --repo "$src" --test-origin "file://$origin" --test-github "$work/green" \
    --test-unchecked-toolchain --developer-dir "$developer" > "$work/install.out" 2>&1
status=$?
cat "$work/install.out"
[[ $status == 0 ]] || { echo "FAIL: the install exited $status"; exit 1; }
build=$builds/$commit

# 3. The node's record of this build, by the build's own administrator step.
pins=""
for program in vibeswitcher-host vibeswitcher-server vibeswitcher; do
    pins+=" $(codesign -d -a "$(uname -m)" --verbose=3 "$build/bin/$program" 2>&1 | sed -n 's/^CDHash=//p')"
done
read -r pin_host pin_server pin_cli <<< "$pins"
/usr/bin/env -i /bin/bash -p "$build/Resources/node-pins-mac.sh" --fresh --build "$commit" "$pin_host" "$pin_server" "$pin_cli" < /dev/null \
    || { echo "FAIL: the node's record wasn't written (above): the checked start has nothing to read its build from"; exit 1; }

# 4. The agent, as the build prints it, under a scratch label.
label=$node_label.ci-${GITHUB_RUN_ID:-0}-$$
agents=$work/agents
mkdir -p "$agents"
plist=$agents/$label.plist
/usr/bin/env -i HOME="$home" PATH=/usr/bin:/bin "$build/bin/vibeswitcher" agent-plist "$builds" "$commit" > "$plist" \
    || { echo "FAIL: vibeswitcher agent-plist refused (above)"; exit 1; }
relabel "$plist" "$label" || { echo "FAIL: the agent's label couldn't be made $label"; exit 1; }
log=$(/usr/libexec/PlistBuddy -c "Print :StandardErrorPath" "$plist") || exit 1
[[ $log == "$home/.vibeswitcher/v2/node/"* ]] || { echo "FAIL: the agent's log $log isn't in the node's data root"; exit 1; }
# The folder launchd opens the log in, private, as `vibeswitcher start` makes it before it loads the agent.
(umask 077 && mkdir -p "${log%/*}") || { echo "FAIL: can't make ${log%/*}"; exit 1; }
echo "the agent ($plist):"
/usr/bin/plutil -p "$plist" | sed 's/^/  /'

# 5. Loaded, started, watched.
result=0
if start_and_watch "$domain" "$label" "$plist" "$log" 60; then
    echo "ok: the installed host, started by launchd, passed its start checks and waits for the record's key"
else
    result=1
    echo "FAIL: the installed host didn't get through its launchd start: $verdict"
    # The job's error, on the run's page.
    echo "::error title=v2 macos install, launchd start::${verdict//$'\n'/ }"
fi
echo "launchd's word for the job:"
lc print "$domain/$label" 2>&1 | sed 's/^/  /'
echo "the host's log ($log):"
if [[ -f $log ]]; then sed 's/^/  /' "$log"; else echo "  (none)"; fi

# 6. Out again.
cleanup || result=1
((result == 0)) && { echo "the launchd start holds"; exit 0; }
exit 1
