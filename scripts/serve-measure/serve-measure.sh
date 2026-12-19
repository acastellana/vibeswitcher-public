#!/usr/bin/env bash
# Slice 1 of v2 seamless (docs/process/v2-serve-measured.md): measure `tailscale serve` on linuxhost on a scratch
# endpoint, and the spike (a root system socket unit handing its socket to the user's host service).
#
# Run by the user on linuxhost, in a real terminal (sudo asks for the password there):
#   bash serve-measure.sh             (VS_DRY_RUN=1: reads only, every change printed and not run)
#   or, from the Mac, scripts/serve-measure/run-from-mac.sh (adds a Mac client pass)
#
# What it touches, and nothing else:
#   - 127.0.0.1:47898, the scratch backend: held by holder.py (the uid) before any entry names it, then by the spike's
#     socket unit (root); the entry is always removed before the holder lets go;
#   - the scratch serve entry on 47899 (--https, then --tls-terminated-tcp with PROXY v2), set and removed by its own
#     flags (never `serve reset`): 443, 3215, 3220, 3850, 3880 and the rest are never named;
#   - Tailscale's OperatorUser: cleared and set back to the value saved first;
#   - the spike's two unit files, /etc/systemd/system/vs-serve-spike.{socket,service}, installed and removed again.
# Never 47830 (the live node's port, and the real origin's, which stays fresh).
#
# Before anything changes it saves `tailscale serve status --json` and OperatorUser; its last step diffs both against
# the saved copies and prints 'restored: identical' or the difference. Every line that changes something (each sudo
# line, each serve write) is printed with what it does and runs only when you type y. q at any prompt stops and
# restores. Reads run on their own. Everything it saw goes in ~/.cache/vs-serve-measure/run-<time>/.
set -u

HOLD_PORT=47898
ENTRY_PORT=47899
TS=/usr/bin/tailscale
HERE=$(cd "$(dirname "$0")" && pwd)
ME=$(id -un)
MYUID=$(id -u)
BASE=$HOME/.cache/vs-serve-measure
RUN=$BASE/run-${VS_RUN_ID:-$(date +%Y%m%d-%H%M%S)}
UNIT=vs-serve-spike
HANDOFF=/run/user/$MYUID/$UNIT.sock
mkdir -p "$RUN"
ln -sfn "$RUN" "$BASE/current"
exec > >(tee -a "$RUN/transcript.txt") 2>&1

HOLDER_PID=""
SPIKE_INSTALLED=0
STEP=0
ABORTING=0

say() { printf '\n\033[1m== %s\033[0m\n' "$*"; }
note() { printf '   %s\n' "$*"; }

# A read: printed, run, its output kept in $RUN/<name>.
read_only() {
    local name=$1; shift
    printf '   $ %s\n' "$*"
    "$@" > "$RUN/$name" 2>&1
    local rc=$?
    echo "$rc" > "$RUN/$name.rc"
    sed 's/^/     /' "$RUN/$name" | head -40
    printf '     (exit %s)\n' "$rc"
    return $rc
}

# A change: printed with why, run only on y. Returns 0 when it ran and succeeded, 1 when it failed, 2 when skipped.
change() {
    local kind=$1 title=$2 why=$3; shift 3
    STEP=$((STEP + 1))
    printf '\n\033[1;33m-- Step %d (%s): %s\033[0m\n' "$STEP" "$kind" "$title"
    printf '%s\n' "$why" | fold -s -w 110 | sed 's/^/   /'
    printf '   \033[1m$ %s\033[0m\n' "$(printf '%q ' "$@")"
    if [[ ${VS_DRY_RUN:-0} == 1 ]]; then echo "   (dry run: not run)"; return 2; fi
    local ans
    while true; do
        printf '   Run it? [y = run, s = skip, q = stop and restore] '
        read -r ans < /dev/tty || ans=q
        case $ans in
            y|Y) break ;;
            s|S) echo "   skipped" | tee -a "$RUN/steps.txt"; return 2 ;;
            q|Q) [[ $ABORTING == 1 ]] && return 2; restore_and_exit 1 ;;
        esac
    done
    "$@"
    local rc=$?
    printf 'step %d (%s) %s: exit %d\n' "$STEP" "$kind" "$*" "$rc" >> "$RUN/steps.txt"
    printf '     (exit %s)\n' "$rc"
    return $rc
}

serve_json() { "$TS" serve status --json; }

operator_json() {
    "$TS" debug prefs | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
print(json.dumps({"present": "OperatorUser" in d, "value": d.get("OperatorUser")}))'
}

operator_value() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["value"] or "")' "$1"; }

# The kind of entry on the scratch port in a serve status file: https, tcp, other or none.
entry_kind() {
    python3 -I -c '
import json, sys
try:
    d = json.load(open(sys.argv[1])) or {}
except ValueError:
    print("unreadable"); sys.exit()
e = (d.get("TCP") or {}).get(sys.argv[2])
print("none" if e is None else "https" if e.get("HTTPS") else "tcp" if e.get("TCPForward") else "other")' "$1" "$ENTRY_PORT"
}

listen_row_uid() {
    python3 -I -c '
import sys
want = "0100007F:%04X" % int(sys.argv[1])
for line in open("/proc/net/tcp").read().splitlines()[1:]:
    p = line.split()
    if p[1] == want and p[3] == "0A":
        print(p[7]); break
else:
    print("none")' "$HOLD_PORT"
}

# A file with content (a ready file); with -e any file (an empty marker: the Mac's touch), with -S a socket.
wait_for_file() {
    local f=$1 tries=${2:-50} test=${3:--s}
    while ! test "$test" "$f" && [[ $tries -gt 0 ]]; do sleep 0.2; tries=$((tries - 1)); done
    test "$test" "$f"
}

# Wait until the scratch entry answers (serve takes a moment to apply a new config).
wait_entry() {
    local mode=$1 tries=25
    while [[ $tries -gt 0 ]]; do
        if python3 -I "$HERE/client.py" --mode "$mode" --name "$NAME" --label probe --only plain 2>/dev/null \
            | grep -q '"body"'; then return 0; fi
        sleep 0.4
        tries=$((tries - 1))
    done
    return 1
}

start_holder() {
    rm -f "$RUN/holder.ready"
    python3 -I "$HERE/holder.py" --log "$RUN/holder.jsonl" --ready "$RUN/holder.ready" &
    HOLDER_PID=$!
    wait_for_file "$RUN/holder.ready" || { echo "the holder didn't start"; restore_and_exit 1; }
    note "holder pid $HOLDER_PID holds 127.0.0.1:$HOLD_PORT (LISTEN row uid $(listen_row_uid))"
}

# The holder never lets go while 47899 still names the backend (an entry the user skipped removing, or a failed
# removal): another account could take 47898 and answer under the real https name.
entry_up() {
    serve_json > "$RUN/serve-check.json" 2>&1
    [[ $(entry_kind "$RUN/serve-check.json") != none ]]
}

stop_holder() {
    [[ -n $HOLDER_PID ]] || return 0
    if entry_up; then
        note "47899 is still published: the holder (pid $HOLDER_PID) keeps 127.0.0.1:$HOLD_PORT."
        note "Remove the entry first ($TS serve --https=$ENTRY_PORT off, or --tls-terminated-tcp=$ENTRY_PORT off), then: kill $HOLDER_PID"
        return 1
    fi
    kill "$HOLDER_PID" 2>/dev/null
    wait "$HOLDER_PID" 2>/dev/null
    HOLDER_PID=""
}

mac_pass() {
    local mode=$1
    [[ ${VS_MAC_PASS:-0} == 1 ]] || return 0
    note "asking the Mac for its pass ($mode)"
    touch "$RUN/want-mac-$mode"
    if wait_for_file "$RUN/mac-done-$mode" 900 -e; then note "the Mac's pass is in mac-$mode.jsonl"
    else note "no Mac pass within 3 minutes: going on without it"; fi
}

# The scratch entry's tests, from linuxhost itself (and the Mac when it runs the wrapper).
entry_tests() {
    local mode=$1
    serve_json > "$RUN/serve-with-$mode-entry.json" 2>&1
    note "serve status --json with the entry up: serve-with-$mode-entry.json"
    if ! wait_entry "$mode"; then note "the $mode entry never answered"; return 1; fi
    python3 -I "$HERE/client.py" --mode "$mode" --name "$NAME" --label linuxhost > "$RUN/client-$mode-linuxhost.jsonl" 2>&1
    note "linuxhost's pass: client-$mode-linuxhost.jsonl ($(wc -l < "$RUN/client-$mode-linuxhost.jsonl") tests)"
    mac_pass "$mode"
}

# Whois (as the uid) of every address the backend was told about: does the uid read it, and what does it say.
whois_seen() {
    local ip
    for ip in $(python3 -I -c '
import json, sys, glob
seen = set()
for f in glob.glob(sys.argv[1] + "/holder.jsonl"):
    for line in open(f):
        e = json.loads(line)
        for h in e.get("proxy_headers", []):
            if h.get("src"): seen.add(h["src"][0])
        for k, v in e.get("headers", []):
            if k.lower() == "x-forwarded-for" and v.startswith("100."): seen.add(v.split(",")[-1].strip())
print(" ".join(sorted(seen)))' "$RUN"); do
        read_only "whois-$ip.json" "$TS" whois --json "$ip" > /dev/null
        note "whois $ip: exit $(cat "$RUN/whois-$ip.json.rc") (whois-$ip.json)"
    done
}

# The C13 question, in whichever state has no operator: what the uid can still read, and whether it can write.
non_operator_checks() {
    say "Without an operator: what the uid reads, and whether it can change serve"
    operator_json > "$RUN/operator-cleared.json" 2>&1
    note "OperatorUser now: $(cat "$RUN/operator-cleared.json")"
    read_only serve-status-as-non-operator.json "$TS" serve status --json > /dev/null
    note "serve status --json as the uid: exit $(cat "$RUN/serve-status-as-non-operator.json.rc")"
    read_only prefs-as-non-operator.rc.txt sh -c "$TS debug prefs > /dev/null"
    note "debug prefs as the uid: exit $(cat "$RUN/prefs-as-non-operator.rc.txt.rc")"
    start_holder
    change "serve write, expected refused" "try to add the scratch entry as the uid, now not operator" \
        "Measures C13: with no operator, can the uid change serve? Expected: access denied. The holder holds 47898 first, so even an unexpected success publishes nothing unheld; it is removed right after if it went in." \
        "$TS" serve --bg --yes --https=$ENTRY_PORT http://127.0.0.1:$HOLD_PORT
    echo $? > "$RUN/non-operator-write.rc"
    serve_json > "$RUN/serve-after-non-operator-write.json" 2>&1
    if [[ $(entry_kind "$RUN/serve-after-non-operator-write.json") != none ]]; then
        note "the uid's write went in: removing it"
        change sudo "remove the scratch entry the uid managed to add" \
            "Takes the scratch https entry on 47899 off by its own flags." \
            sudo "$TS" serve --https=$ENTRY_PORT off
    fi
    stop_holder
}

remove_entry() {
    local kind
    serve_json > "$RUN/serve-now.json" 2>&1
    kind=$(entry_kind "$RUN/serve-now.json")
    case $kind in
        https) change "serve write" "remove the scratch https entry" "Takes 47899 off by its own flags (never serve reset)." \
                   "${SERVE_WRITE[@]}" serve --https=$ENTRY_PORT off ;;
        tcp) change "serve write" "remove the scratch TLS-terminated TCP entry" "Takes 47899 off by its own flags (never serve reset)." \
                   "${SERVE_WRITE[@]}" serve --tls-terminated-tcp=$ENTRY_PORT off ;;
        none) ;;
        *) note "47899 holds an entry of kind '$kind': not removing what this script didn't set; see serve-now.json" ;;
    esac
}

restore_and_exit() {
    local code=$1
    ABORTING=1
    say "Restore"
    remove_entry
    systemctl --user stop "$UNIT-host" 2>/dev/null
    stop_holder
    if [[ $SPIKE_INSTALLED == 1 ]] && entry_up; then
        note "47899 is still published: the spike's socket unit stays, holding 127.0.0.1:$HOLD_PORT, until the entry is off."
    elif [[ $SPIKE_INSTALLED == 1 ]]; then
        change sudo "remove the spike's socket unit" \
            "Stops the spike's passer and socket unit (freeing 127.0.0.1:47898), deletes its two unit files and reloads systemd." \
            sudo sh -c "systemctl stop $UNIT.service $UNIT.socket; rm -f /etc/systemd/system/$UNIT.socket /etc/systemd/system/$UNIT.service; systemctl daemon-reload"
        [[ $? == 0 ]] && SPIKE_INSTALLED=0
    fi
    operator_json > "$RUN/operator-now.json" 2>&1
    if [[ $(operator_value "$RUN/operator-now.json") != "$SAVED_OPERATOR" ]]; then
        change sudo "set OperatorUser back to the saved value ('$SAVED_OPERATOR')" \
            "Puts Tailscale's operator back exactly as it was before this script ran." \
            sudo "$TS" set --operator="$SAVED_OPERATOR"
    fi
    say "Restored? (diff against the copies saved before anything changed)"
    serve_json > "$RUN/final-serve.json" 2>&1
    operator_json > "$RUN/final-operator.json" 2>&1
    local same=1
    if ! cmp -s "$RUN/saved-serve.json" "$RUN/final-serve.json"; then
        same=0
        echo "serve status --json differs:"
        diff -u "$RUN/saved-serve.json" "$RUN/final-serve.json"
    fi
    if ! cmp -s "$RUN/saved-operator.json" "$RUN/final-operator.json"; then
        same=0
        echo "OperatorUser differs: saved $(cat "$RUN/saved-operator.json"), now $(cat "$RUN/final-operator.json")"
    fi
    if [[ $SPIKE_INSTALLED == 1 || -e /etc/systemd/system/$UNIT.socket || -e /etc/systemd/system/$UNIT.service ]]; then
        same=0
        echo "the spike's unit files are still in /etc/systemd/system"
    fi
    if [[ $same == 1 ]]; then echo "restored: identical" | tee "$RUN/restored.txt"
    else echo "restored: DIFFERENT (above)" | tee "$RUN/restored.txt"; fi
    echo
    echo "Everything this run saw: $RUN"
    echo "Tell the lead it's done (the agent reads that folder over ssh)."
    exit "$code"
}

trap 'echo; echo "interrupted"; restore_and_exit 130' INT TERM

# ---------------------------------------------------------------------------------------------------------------
say "0. Before anything changes: save serve and the operator (read-only)"
"$TS" version | head -1 | tee "$RUN/version.txt"
NAME=$("$TS" status --json | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')
note "this machine's name: $NAME (run by $ME, uid $MYUID)"
serve_json > "$RUN/saved-serve.json" 2>&1 || { echo "can't read serve status: stopping, nothing changed"; exit 1; }
operator_json > "$RUN/saved-operator.json" 2>&1 || { echo "can't read debug prefs: stopping, nothing changed"; exit 1; }
SAVED_OPERATOR=$(operator_value "$RUN/saved-operator.json")
note "saved: saved-serve.json (sha256 $(sha256sum < "$RUN/saved-serve.json" | cut -c1-16)), OperatorUser $(cat "$RUN/saved-operator.json")"
if [[ $(entry_kind "$RUN/saved-serve.json") != none ]]; then
    echo "47899 already has a serve entry: stopping, nothing changed"; exit 1
fi
if [[ $(listen_row_uid) != none ]]; then
    echo "127.0.0.1:47898 is already taken: stopping, nothing changed"; exit 1
fi
if [[ -e /etc/systemd/system/$UNIT.socket || -e /etc/systemd/system/$UNIT.service ]]; then
    echo "the spike's unit files already exist: stopping, nothing changed"; exit 1
fi
read_only serve-status-as-uid.json "$TS" serve status --json > /dev/null
read_only prefs-as-uid.rc.txt sh -c "$TS debug prefs > /dev/null"
if [[ -n $SAVED_OPERATOR && $SAVED_OPERATOR == "$ME" ]]; then
    SERVE_WRITE=("$TS"); note "you are Tailscale's operator: the scratch entry is set without sudo"
else
    SERVE_WRITE=(sudo "$TS"); note "you aren't Tailscale's operator: the scratch entry needs sudo"
fi

say "1. Hold the scratch backend 127.0.0.1:$HOLD_PORT first"
start_holder
read_only direct-local-connect.jsonl python3 -I "$HERE/client.py" --mode https --name "$NAME" --plain 127.0.0.1:$HOLD_PORT \
    --label direct --only plain > /dev/null
note "(a local account's own connection to the backend: its /proc/net/tcp row carries its uid, not 0)"

say "2. HTTPS proxy mode: --https=$ENTRY_PORT -> http://127.0.0.1:$HOLD_PORT"
change "serve write" "add the scratch https entry" \
    "Publishes https://$NAME:$ENTRY_PORT to the holder on 127.0.0.1:$HOLD_PORT (tailnet only, no Funnel). Only port 47899 is named; nothing else in serve changes." \
    "${SERVE_WRITE[@]}" serve --bg --yes --https=$ENTRY_PORT http://127.0.0.1:$HOLD_PORT \
    && entry_tests https
remove_entry

say "3. TLS-terminated TCP with PROXY v2: --tls-terminated-tcp=$ENTRY_PORT --proxy-protocol=2 -> tcp://127.0.0.1:$HOLD_PORT"
change "serve write" "add the scratch TLS-terminated TCP entry with PROXY v2" \
    "Publishes $NAME:$ENTRY_PORT (TLS ended by tailscaled, the plain stream forwarded with a PROXY v2 header in front) to the holder. Only port 47899 is named." \
    "${SERVE_WRITE[@]}" serve --bg --yes --tls-terminated-tcp=$ENTRY_PORT --proxy-protocol=2 tcp://127.0.0.1:$HOLD_PORT \
    && entry_tests tcp
remove_entry
whois_seen
stop_holder || restore_and_exit 1
note "entry off first, then the holder let go: 47898 was never named unheld"

say "4. The spike: a root system socket unit holding 127.0.0.1:$HOLD_PORT, its socket handed to your host service"
mkdir -p "$RUN/units"
cat > "$RUN/units/$UNIT.socket" <<EOF
[Unit]
Description=VibeSwitcher slice 1 spike: hold 127.0.0.1:$HOLD_PORT for uid $MYUID's host (scratch; removed by the same script)

[Socket]
ListenStream=127.0.0.1:$HOLD_PORT
Accept=no
EOF
cat > "$RUN/units/$UNIT.service" <<EOF
[Unit]
Description=VibeSwitcher slice 1 spike: hand the held socket to uid $MYUID's host
Requires=$UNIT.socket

[Service]
User=$ME
ExecStart=/usr/bin/python3 -I $HERE/spike-passer.py $HANDOFF
EOF
note "the two unit files (root-owned once installed; the passer runs as $ME, never as root):"
sed 's/^/     | /' "$RUN/units/$UNIT.socket" "$RUN/units/$UNIT.service"
change sudo "install and start the spike's socket unit and passer" \
    "Copies the two unit files above into /etc/systemd/system (root:root 0644), reloads systemd, and starts them: PID 1 (root) then holds 127.0.0.1:$HOLD_PORT, and the passer (running as $ME) hands that socket to your host over $HANDOFF. Nothing is enabled, so nothing survives a reboot." \
    sudo sh -c "install -o root -g root -m 0644 $RUN/units/$UNIT.socket $RUN/units/$UNIT.service /etc/systemd/system/ && systemctl daemon-reload && systemctl start $UNIT.socket $UNIT.service"
spike_rc=$?
# Installed even if only half of the line worked: the restore then offers the removal.
[[ -e /etc/systemd/system/$UNIT.socket || -e /etc/systemd/system/$UNIT.service ]] && SPIKE_INSTALLED=1
if [[ $spike_rc == 0 ]]; then
    read_only spike-units.txt systemctl show "$UNIT.socket" "$UNIT.service" -p Id,ActiveState,SubState,Listen,MainPID,User,NAccepted > /dev/null
    note "LISTEN row of 127.0.0.1:$HOLD_PORT: uid $(listen_row_uid) (0 = PID 1 holds it)"
    wait_for_file "$HANDOFF" 25 -S || note "the passer's socket $HANDOFF didn't appear"
    bind_probe() {
        python3 -I -c '
import json, socket, sys
port = int(sys.argv[1]); out = {}
for fam, host in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET, "0.0.0.0"), (socket.AF_INET6, "::"), (socket.AF_INET6, "::1")):
    for opt in ("plain", "SO_REUSEADDR", "SO_REUSEPORT"):
        s = socket.socket(fam, socket.SOCK_STREAM)
        if opt != "plain": s.setsockopt(socket.SOL_SOCKET, getattr(socket, opt), 1)
        try:
            s.bind((host, port)); s.listen(1); out["%s %s" % (host, opt)] = "BOUND"
        except OSError as e:
            out["%s %s" % (host, opt)] = e.strerror
        s.close()
print(json.dumps(out, indent=1))' "$HOLD_PORT"
    }
    read_only spike-bind-while-held.json bind_probe > /dev/null
    note "the uid binding 47898 while the unit holds it: spike-bind-while-held.json"
    start_spike_host() {
        rm -f "$RUN/spike-host.ready"
        systemd-run --user --quiet --collect --unit="$UNIT-host" /usr/bin/python3 -I "$HERE/holder.py" \
            --log "$RUN/spike-host.jsonl" --handoff "$HANDOFF" --ready "$RUN/spike-host.ready"
        wait_for_file "$RUN/spike-host.ready" 50
    }
    if start_spike_host; then
        note "your host service ($UNIT-host, a user unit) took the socket: $(cat "$RUN/spike-host.ready")"
        read_only spike-direct.jsonl python3 -I "$HERE/client.py" --mode https --name "$NAME" --plain 127.0.0.1:$HOLD_PORT \
            --label spike-direct --only plain > /dev/null
        SPIKE_MODE=https
        grep -q '"body"' "$RUN/client-tcp-linuxhost.jsonl" 2>/dev/null && SPIKE_MODE=tcp
        if [[ $SPIKE_MODE == tcp ]]; then
            change "serve write" "add the scratch TLS-terminated TCP entry again, now to the spike's held socket" \
                "Same entry as step 3; 47898 is now held by root's socket unit and served by your host service." \
                "${SERVE_WRITE[@]}" serve --bg --yes --tls-terminated-tcp=$ENTRY_PORT --proxy-protocol=2 tcp://127.0.0.1:$HOLD_PORT
        else
            change "serve write" "add the scratch https entry again, now to the spike's held socket" \
                "Same entry as step 2; 47898 is now held by root's socket unit and served by your host service." \
                "${SERVE_WRITE[@]}" serve --bg --yes --https=$ENTRY_PORT http://127.0.0.1:$HOLD_PORT
        fi
        if [[ $? == 0 ]] && wait_entry "$SPIKE_MODE"; then
            python3 -I "$HERE/client.py" --mode "$SPIKE_MODE" --name "$NAME" --label spike \
                --only plain,separate_client_connections > "$RUN/client-spike.jsonl" 2>&1
            note "through serve to the handed socket: client-spike.jsonl"
            systemctl --user stop "$UNIT-host"
            note "host stopped; LISTEN row of 47898: uid $(listen_row_uid)"
            read_only spike-bind-host-stopped.json bind_probe > /dev/null
            python3 -I "$HERE/client.py" --mode "$SPIKE_MODE" --name "$NAME" --label spike-queued --only plain \
                > "$RUN/client-spike-queued.jsonl" 2>&1 &
            queued=$!
            tries=25
            until python3 -I -c '
import sys
want = ":%04X" % int(sys.argv[1])
rows = [l.split() for l in open("/proc/net/tcp").read().splitlines()[1:]]
sys.exit(0 if any(r[2].endswith(want) and r[3] == "01" for r in rows) else 1)' "$HOLD_PORT" || [[ $tries == 0 ]]; do
                sleep 0.2; tries=$((tries - 1))
            done
            note "a request sent while the host was down is waiting in the held socket's queue; restarting the host"
            start_spike_host && note "host back: $(cat "$RUN/spike-host.ready")"
            wait "$queued"
            note "the queued request: client-spike-queued.jsonl ($(grep -c '"body"' "$RUN/client-spike-queued.jsonl") answered)"
        fi
        remove_entry
        systemctl --user stop "$UNIT-host" 2>/dev/null
    else
        note "the host didn't get the socket: see the transcript and journalctl --user -u $UNIT-host"
        journalctl --user -u "$UNIT-host" --no-pager -n 20 > "$RUN/spike-host-journal.txt" 2>&1
    fi
    journalctl -u "$UNIT.service" --no-pager -n 20 > "$RUN/spike-passer-journal.txt" 2>&1
    entry_up && restore_and_exit 1
    change sudo "remove the spike's socket unit" \
        "Stops the passer and the socket unit (freeing 127.0.0.1:$HOLD_PORT), deletes the two unit files, reloads systemd." \
        sudo sh -c "systemctl stop $UNIT.service $UNIT.socket; rm -f /etc/systemd/system/$UNIT.socket /etc/systemd/system/$UNIT.service; systemctl daemon-reload"
    [[ $? == 0 ]] && SPIKE_INSTALLED=0
    note "LISTEN row of 47898 after removal: $(listen_row_uid)"
fi

say "5. OperatorUser: cleared by --operator=, then set back"
if [[ -n $SAVED_OPERATOR ]]; then
    change sudo "clear Tailscale's operator" \
        "Sets OperatorUser to empty (today '$SAVED_OPERATOR'), to read what cleared looks like and what a non-operator uid can still read or change. The last step sets it back to '$SAVED_OPERATOR'." \
        sudo "$TS" set --operator= && non_operator_checks
    change sudo "set OperatorUser back to '$SAVED_OPERATOR'" \
        "Restores the operator saved at the start (and measures 'set')." \
        sudo "$TS" set --operator="$SAVED_OPERATOR"
    operator_json > "$RUN/operator-set.json" 2>&1
    note "OperatorUser after set: $(cat "$RUN/operator-set.json")"
else
    non_operator_checks
    change sudo "make $ME Tailscale's operator (for the measurement)" \
        "Sets OperatorUser to $ME to read what 'set' looks like; the next step clears it again, as saved." \
        sudo "$TS" set --operator="$ME"
    operator_json > "$RUN/operator-set.json" 2>&1
    note "OperatorUser after set: $(cat "$RUN/operator-set.json")"
    change sudo "clear Tailscale's operator again (as saved)" "Restores the saved state: no operator." \
        sudo "$TS" set --operator=
fi

restore_and_exit 0
