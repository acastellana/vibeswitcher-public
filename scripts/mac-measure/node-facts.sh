#!/bin/bash
# The installed node's facts that the switch-on review's steps 3 and 4 ask for. Nothing in it puts up a dialog
# (docs/process/v2-mac-switch-on.md, steps 2.3b, 2.5b, 2.5c, 3.7, 4.7b and 4.7c):
# - holding: the job's host waits at its record lock. There is no server child, nothing is proven and no connector is
#   handed out (a start you cancelled, or a login with start --at-login).
# - serving: the server child is proven and handed its connector, and no registered-ports refusal follows the start.
#   Those two lines show the SPI working on this macOS and launchd starting the job without registered ports.
# - D4: the coalition of the host, its server and its role processes (one launchd coalition, the job's), and of this
#   Terminal (another coalition).
# - Signatures: each of the build's three programs has the Hardened Runtime, and none has get-task-allow or another
#   entitlement that would let a backtracer, debugger or library read it.
# - Environment: this Terminal's variables that steer the Swift runtime's backtracer or malloc's diagnostics in the
#   command line, which holds the record's key. Names only; SWIFT_BACKTRACE's value too.
#
#   bash scripts/mac-measure/node-facts.sh holding    (or serving), in Terminal.app; --dry-run: on a scratch fixture
#
# It only reads: `launchctl print` of gui/<uid>/dev.vibeswitcher.node, the plist's RunAtLoad, node.log's lines matched
# below, ps, the facts probe on the job's host and its descendants (proc_pidinfo and csops: no task port), `codesign -d`,
# and this shell's environment. No Keychain, no node command, no dialog. The record goes in
# .build/mac-measure-records/node-facts-<state>.txt of this checkout.
source "$(dirname "$0")/lib.sh"
want=""
for arg in "$@"; do
    case $arg in
        --dry-run) mm_dry=1 ;;
        holding | serving) [[ -z $want ]] || mm_stop "say holding or serving, once"; want=$arg ;;
        *) mm_stop "usage: node-facts.sh holding|serving [--dry-run]" ;;
    esac
done
[[ -n $want ]] || mm_stop "say which state you expect: holding or serving"
mm_users_terminal
mm_build > /dev/null
mm_name=node-facts-$want
label=dev.vibeswitcher.node
root=$HOME/.vibeswitcher/v2/node
plist=$HOME/Library/LaunchAgents/$label.plist
if [[ $mm_dry == 1 ]]; then
    # The fixture: a detached probe plays the job's host, its child the server; a log and a plist of their own. Both run
    # in this shell's coalition, so D4 reads FAIL here, as it should.
    root=$tool_scratch/node
    plist=$tool_scratch/$label.plist
    fixture=$tool_scratch/builds/0000000000000000000000000000000000000000/bin
    /bin/mkdir -p "$root" "$fixture"
    for program in vibeswitcher-host vibeswitcher-server vibeswitcher; do
        /bin/cp "$mm_bin/facts" "$fixture/$program"
        /usr/bin/codesign -s - -o runtime -f "$fixture/$program" 2> /dev/null
    done
    children="'$fixture/vibeswitcher-server' --sleep 30 & '$mm_bin/facts' --sleep 30 & wait"
    [[ $want == holding ]] && children="'$mm_bin/facts' --sleep 30 & wait"
    fake_host=$("$mm_bin/detach" /bin/bash -c "$children")
    on_exit "/bin/kill \$(/usr/bin/pgrep -P $fake_host) $fake_host 2> /dev/null || true"
    until /usr/bin/pgrep -P "$fake_host" > /dev/null; do /bin/sleep 0.1; done
    printf '<plist version="1.0"><dict><key>RunAtLoad</key><false/></dict></plist>\n' > "$plist"
    {
        echo "vibeswitcher-host: The node's record is locked. Run vibeswitcher start in Terminal."
        if [[ $want == serving ]]; then
            echo "vibeswitcher-host: server child pid 2 started from $fixture/vibeswitcher-server, proven (the node's record's server, by the kernel's record of its proof), connector 9"
        fi
    } > "$root/node.log"
    job_print() {
        printf '\tstate = running\n\tprogram = %s/vibeswitcher-host\n\tpid = %s\n\tenvironment = {\n\t\tSWIFT_BACKTRACE => enable=no\n\t}\n' "$fixture" "$fake_host"
    }
else
    job_print() { /bin/launchctl print "gui/$mm_uid/$label" 2> /dev/null; }
fi
verdicts=()
verdict() { verdicts+=("check $1: $2"); }
out=$mm_out/facts.txt
{
echo "## system: macOS $(/usr/bin/sw_vers -productVersion) ($(/usr/bin/sw_vers -buildVersion)); expected: $want"
printed=$(job_print) || printed=""
echo "## the job gui/$mm_uid/$label"
if [[ -z $printed ]]; then echo "not loaded"; else /usr/bin/grep -E '^	(state|program|pid) = |SWIFT_BACKTRACE =>' <<< "$printed" || true; fi
echo "plist RunAtLoad: $(/usr/bin/plutil -extract RunAtLoad raw -o - "$plist" 2> /dev/null || echo "(no plist)")"
host=$(/usr/bin/sed -n 's/^	pid = \([0-9]*\)$/\1/p' <<< "$printed")
program=$(/usr/bin/sed -n 's/^	program = //p' <<< "$printed")
echo "## the host and its descendants (D4)"
pids=()
if [[ -n $host ]]; then
    pids=($(/bin/ps -axo pid=,ppid= | /usr/bin/awk -v top="$host" '{ parent[$1] = $2 } END { for (p in parent) { q = p; while (q > 1 && q != top) q = parent[q]; if (q == top) print p } }' | /usr/bin/sort -n))
fi
server=""
host_coalition=""
others_coalitions=""
for pid in ${pids[@]+"${pids[@]}"}; do
    facts=$("$mm_bin/facts" --pid "$pid" SWIFT_BACKTRACE)
    path=$(/usr/bin/sed -n 's/^pidpath=//p' <<< "$facts")
    coalition=$(/usr/bin/sed -n 's/^coalition=read resource=\([0-9]*\).*/\1/p' <<< "$facts")
    # A descendant that ended between ps and the read (a session's short-lived tool) isn't counted.
    if [[ -z $coalition ]] && ! /bin/kill -0 "$pid" 2> /dev/null; then printf -- '-- pid %s ended before it was read\n' "$pid"; continue; fi
    [[ $path == */vibeswitcher-server ]] && server=$pid
    if [[ $pid == "$host" ]]; then host_coalition=$coalition; else others_coalitions+=" ${coalition:-unread}"; fi
    printf -- '-- pid %s %s\n' "$pid" "${path:-?}"
    /usr/bin/grep -E '^(coalition|cs_status|procargs)=' <<< "$facts" | /usr/bin/sed 's/^/   /'
done
terminal_coalition=$("$mm_bin/facts" | /usr/bin/sed -n 's/^coalition=read resource=\([0-9]*\).*/\1/p')
echo "-- this Terminal (the probe this shell started): resource coalition ${terminal_coalition:-unread}"
echo "## node.log since the host's last cold start (lines matched only)"
log=$root/node.log
locked=$(/usr/bin/grep -n "The node's record is locked" "$log" 2> /dev/null | /usr/bin/tail -n 1 | /usr/bin/cut -d: -f1)
since=${locked:-1}
segment=$(/usr/bin/tail -n "+$since" "$log" 2> /dev/null || true)
/usr/bin/grep -E "record is locked|could not be opened|started pid|proven \(|registered ports|not started|server didn.t prove" <<< "$segment" | /usr/bin/tail -n 12 || true
proven=$(/usr/bin/grep -cE 'server child pid [0-9]+ started from .*, proven' <<< "$segment" || true)
ports=$(/usr/bin/grep -c 'registered ports' <<< "$segment" || true)
echo "## the build's programs"
commit=$(/usr/bin/sed -n 's#.*/builds/\([0-9a-f]\{40\}\)/bin/vibeswitcher-host$#\1#p' <<< "$program")
signed_ok=1
for name in vibeswitcher-host vibeswitcher-server vibeswitcher; do
    file=${program%/*}/$name
    [[ -n $commit && -f $file ]] || { echo "$name: not found"; signed_ok=0; continue; }
    flags=$(/usr/bin/codesign -dv "$file" 2>&1 | /usr/bin/sed -n 's/.*flags=\(0x[0-9a-f]*([^)]*)\).*/\1/p')
    risky=$(/usr/bin/codesign -d --entitlements - "$file" 2> /dev/null | /usr/bin/grep -oE 'get-task-allow|disable-library-validation|allow-dyld-environment-variables|allow-unsigned-executable-memory|disable-executable-page-protection' | /usr/bin/sort -u | /usr/bin/tr '\n' ' ' || true)
    echo "$name: flags=${flags:-?} entitlements that open it: ${risky:-none}"
    [[ $flags == *runtime* && -z $risky ]] || signed_ok=0
done
echo "## this Terminal's environment"
names=$(/usr/bin/env | /usr/bin/sed -nE 's/^((SWIFT|DYLD|OBJC)_[A-Z_]*|Malloc[A-Za-z_]*|NSZombie[A-Za-z]*)=.*/\1/p' | /usr/bin/sort | /usr/bin/tr '\n' ' ')
echo "variables: ${names:-none}; SWIFT_BACKTRACE=${SWIFT_BACKTRACE-unset}"
} > "$out" 2>&1
if [[ -z $host ]]; then verdict job "FAIL: no running host"
elif [[ $want == holding ]]; then
    [[ -z $server && $proven == 0 && -n $locked ]] && verdict holding "PASS: host pid $host waits at its record lock; no server child, nothing proven, no connector" \
        || verdict holding "FAIL: server child ${server:-none}, proven lines $proven, lock notice ${locked:+seen}${locked:-not seen}"
else
    [[ -n $server && $proven -gt 0 && $ports == 0 ]] && verdict serving "PASS: server child pid $server proven and given its connector; no registered-ports refusal (the SPI works on this macOS)" \
        || verdict serving "FAIL: server child ${server:-none}, proven lines $proven, registered-ports lines $ports"
    distinct=$(printf '%s\n' $others_coalitions | /usr/bin/sort -u | /usr/bin/tr '\n' ' ')
    if [[ -n $host_coalition && -n $terminal_coalition && $host_coalition != "$terminal_coalition" ]] \
        && [[ -z $others_coalitions || $distinct == "$host_coalition " ]]; then
        verdict D4 "PASS: host, server and $(wc -w <<< "$others_coalitions" | tr -d ' ') descendant(s) in coalition $host_coalition; this Terminal in $terminal_coalition"
    else
        verdict D4 "FAIL: host ${host_coalition:-unread}, descendants:${others_coalitions:- none}, Terminal ${terminal_coalition:-unread}"
    fi
fi
[[ $signed_ok == 1 ]] && verdict signatures "PASS: host, server and command line hardened; no entitlement opens them" || verdict signatures "FAIL: see the build's programs above"
case ${SWIFT_BACKTRACE-unset} in unset | enable=no*) [[ -z $(/usr/bin/env | /usr/bin/grep -E '^(DYLD_|Malloc)') ]] && env_ok=1 || env_ok=0 ;; *) env_ok=0 ;; esac
[[ $env_ok == 1 ]] && verdict environment "PASS: no backtracer or malloc diagnostics asked of the command line here" || verdict environment "FAIL: unset the variables named above before running the node's command line"
printf '%s\n' "${verdicts[@]}" >> "$out"
if [[ $mm_dry == 1 ]]; then
    /usr/bin/sed -e "s#/private$tool_scratch#<scratch>#g" -e "s#$tool_scratch#<scratch>#g" "$out"
    mm_say "dry run done: the fixture read as $want (its D4 FAIL is expected: the fixture runs in this shell's coalition)"
    exit 0
fi
mm_record "$out"
