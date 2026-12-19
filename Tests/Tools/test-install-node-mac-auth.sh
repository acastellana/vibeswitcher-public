#!/bin/bash
# test-install-node-mac-auth.sh SCRIPT SCRATCH: install-node-mac.sh's GitHub header file (install_node_mac_with_auth and
# _auth_drop, main's unset of every function it doesn't keep, its fail and its INT/TERM/HUP trap, taken from SCRIPT as
# they are) in SCRATCH: written 0600 in a 0700
# folder for the fetches, the token in no process's arguments or environment, and removed when they end: done, by an
# exit of their own, by fail, by an exit no fail made (set -u's), and at INT and TERM (the trap). Exit 0 when every case
# holds; else 1, each failure said.
set -u
script=$1 scratch=$2
token=ghp_TESTTOKEN0123456789abcdef
basic=$(printf 'x-access-token:%s' "$token" | /usr/bin/base64)
failures=0
failed() { echo "FAIL: $*"; failures=$((failures + 1)); }

# The script's own definitions, in its order: the header's functions (top level); install_node_mac_main's first lines,
# which unset every function but those it keeps (as scrub); then main's fail and its trap.
defs=$scratch/defs.sh
{
    /usr/bin/sed -n '/^install_node_mac_auth=""$/,/^install_node_mac_unlock() {$/p' "$script" | /usr/bin/sed '$d'
    echo 'scrub() {'
    /usr/bin/sed -n '/^install_node_mac_main() {$/,/^    done$/p' "$script" | /usr/bin/sed '1d'
    echo '}'
    echo 'scrub'
    /usr/bin/sed -n '/^    fail() {$/,/^    }$/p' "$script"
    /usr/bin/grep -m1 "^    trap 'fail 130 \"interrupted\"' INT TERM HUP$" "$script"
} > "$defs"
/usr/bin/grep -q '^install_node_mac_with_auth() {' "$defs" && /usr/bin/grep -q 'compgen -A function' "$defs" \
    && /usr/bin/grep -q '^    fail() {' "$defs" && /usr/bin/grep -q '^    trap ' "$defs" \
    || { echo "FAIL: $script's header functions, main's unset of functions, fail or trap weren't found"; exit 1; }

# The token, and what ps must not show, read by the runs from files (never their arguments, which ps would show).
(umask 077; printf '%s\n' "$token" > "$scratch/token"; printf '%s\n%s\n' "$token" "$basic" > "$scratch/secrets")

# A run as the script's: set -u, its 0700 folder (mktemp -d, as $early), the token read as the script reads it (into a
# variable), then THEN as the fetches, with the header written for them (the file's path said in SCRATCH/CASE.file).
# Arguments: DEFS SCRATCH CASE THEN.
program='
    set -u
    early_ours=0
    source "$1"
    early=$(/usr/bin/mktemp -d "$2/early.XXXXXX") || exit 3
    read -r token < "$2/token"
    fetches() {
        printf "%s\n" "$install_node_mac_auth" > "$scratch/$case.file"
        eval "$then"
    }
    scratch=$2 case=$3 then=$4
    install_node_mac_with_auth "$early" "$token" fetches
'
run() { /bin/bash -c "$program" run "$defs" "$scratch" "$1" "$2"; }

# Written: 0600 in 0700, the header for the token alone in the folder, the token in no argument or environment ps
# shows (this shell's, its subshell's); gone once the fetches are done.
run looked '
    [[ $(/usr/bin/stat -f %Lp "$install_node_mac_auth") == 600 ]] || exit 5
    [[ $(/usr/bin/grep -c "extraheader = Authorization: Basic $(/usr/bin/sed -n 2p "$scratch/secrets")\$" "$install_node_mac_auth") == 1 ]] || exit 6
    [[ $(/bin/ls -A "${install_node_mac_auth%/*}") == git-auth.config ]] || exit 7
    subshell=$(exec /bin/sh -c "echo \$PPID")
    [[ $subshell != "$$" ]] || exit 8
    /bin/ps -wwE -o args= -p "$$,$subshell" > "$scratch/ps" || exit 10
    [[ $(/usr/bin/wc -l < "$scratch/ps") -eq 2 ]] || exit 10
    if /usr/bin/grep -qF -f "$scratch/secrets" "$scratch/ps"; then exit 9; fi
    exit 0'
status=$?
case $status in
    0) ;;
    5) failed "the header file isn't 0600" ;;
    6) failed "the header file doesn't hold the token's header" ;;
    7) failed "the folder holds more than the header file" ;;
    8) failed "the fetches didn't run in a subshell" ;;
    9) failed "ps shows the token in the run's arguments or environment" ;;
    10) failed "ps didn't show the run and its subshell" ;;
    *) failed "the written case ended $status" ;;
esac
file=$(cat "$scratch/looked.file")
[[ ! -e $file ]] || failed "the fetches done left the header file"
[[ $(/usr/bin/stat -f %Lp "${file%/*}") == 700 ]] || failed "the folder is $(/usr/bin/stat -f %Lp "${file%/*}"), not 700"

# An exit of the fetches' own: it ends their subshell, and the header file goes.
run plain 'exit 0'
[[ ! -e $(cat "$scratch/plain.file") ]] || failed "an exit of the fetches' own left the header file"

# fail: the file goes.
run failed 'fail 1 "the fetch failed" 2> /dev/null'
[[ $? == 1 ]] || failed "fail didn't exit 1"
[[ ! -e $(cat "$scratch/failed.file") ]] || failed "fail left the header file"

# An exit no fail made (set -u's unbound variable): it ends their subshell alone, and the header file goes.
run unbound 'echo "$no_such_variable"' 2> /dev/null
[[ $? != 0 ]] || failed "set -u didn't end the run"
[[ ! -e $(cat "$scratch/unbound.file") ]] || failed "an exit no fail made (set -u's) left the header file"

# INT and TERM while the fetches wait, to the run's process group (a terminal's Ctrl-C, a stop of the job): the run's
# trap (fail) removes it. Job control on, so the background run is a group of its own and isn't started with INT
# ignored. The fetches say they wait (the ready file, holding the pid of what they wait on) before the signal.
set -m
for signal in INT TERM; do
    ready=$scratch/$signal.ready
    /bin/bash -c "$program" run "$defs" "$scratch" "$signal" \
        '/bin/sleep 600 & printf "%s\n" "$!" > "'"$ready"'.tmp"; /bin/mv "'"$ready"'.tmp" "'"$ready"'"; wait "$!"' 2> /dev/null &
    runner=$!
    until [[ -e $ready ]] || ! kill -0 "$runner" 2> /dev/null; do /bin/sleep 0.05; done
    [[ -e $ready ]] || { failed "$signal: the run ended before it waited"; continue; }
    kill -s "$signal" -- "-$runner"
    wait "$runner"
    status=$?
    kill "$(cat "$ready")" 2> /dev/null
    [[ $status == 130 ]] || failed "$signal: the run ended $status, not fail's 130"
    [[ ! -e $(cat "$scratch/$signal.file") ]] || failed "$signal left the header file"
done
set +m

(( failures == 0 )) && echo "ok: the header file is 0600 in 0700, in no process's arguments or environment, and gone on every way out"
(( failures == 0 ))
