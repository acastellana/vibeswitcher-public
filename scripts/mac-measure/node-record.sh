#!/bin/bash
# The record checks of the switch-on review's step 2, on the node's trial record or on synthetic state
# (docs/process/v2-mac-switch-on.md, steps 4.2, 4.7b to 4.7d and 4.8b): the record is
# ~/.vibeswitcher/v2/node/lead/vault.sealed, with its extended attribute dev.vibeswitcher.record.extent.
#
#   bash scripts/mac-measure/node-record.sh snapshot       keeps the record's state (size, sha-256, inode, attribute) as "before"
#   bash scripts/mac-measure/node-record.sh compare        the record now against the snapshot: SAME, UPDATED IN PLACE (same
#                                                          file, written by the node itself) or REPLACED (another file, or
#                                                          gone); and any new record-like name beside it
#   bash scripts/mac-measure/node-record.sh aside          (node stopped) moves the record to ~/vs-trial/record-aside/, its
#                                                          attribute kept: the missing record
#   bash scripts/mac-measure/node-record.sh place invalid  (node stopped, record aside) puts 92 random bytes in its place: an
#                                                          existing invalid ciphertext
#   bash scripts/mac-measure/node-record.sh place FILE     (node stopped, record aside) puts a copy of FILE in its place, its
#                                                          attribute kept: a restored backup
#   bash scripts/mac-measure/node-record.sh back           (node stopped) moves what was placed to ~/vs-trial/record-aside/placed-<time>.sealed
#                                                          and the record back; checks it is the record that was set aside
#   --dry-run                                              runs the whole sequence on a scratch fixture, no node, nothing of yours
#
# It touches only the node's record and ~/vs-trial/record-aside. It never deletes either: a placed file is moved aside,
# never removed. It moves nothing while the node's job runs a process (`launchctl print`, read only). No Keychain, no node
# command, no dialog. Each run's record goes in .build/mac-measure-records/node-record-<step>.txt of this checkout.
source "$(dirname "$0")/lib.sh"
step=${1:-}
what=${2:-}
case $step in
    --dry-run) mm_dry=1 ;;
    snapshot | compare | aside | back) [[ $# == 1 ]] || mm_stop "$step takes no argument" ;;
    place) [[ $# == 2 ]] || mm_stop "place takes one argument: invalid, or the restored file" ;;
    *) mm_stop "usage: node-record.sh snapshot|compare|aside|place invalid|place FILE|back, or --dry-run" ;;
esac
mm_users_terminal
attribute=dev.vibeswitcher.record.extent
record=$HOME/.vibeswitcher/v2/node/lead/vault.sealed
aside=$HOME/vs-trial/record-aside
if [[ $mm_dry == 1 ]]; then
    record=$tool_scratch/node/lead/vault.sealed
    aside=$tool_scratch/vs-trial/record-aside
    /bin/mkdir -p -m 700 "${record%/*}"
    /usr/bin/head -c 200 /dev/urandom > "$record"
    /usr/bin/xattr -wx "$attribute" 000000000000000000000000000000c8 "$record"
fi
out=$mm_out/steps.txt  # not record.txt: mm_record writes that file and reads this one

# The record's state in one line: absent, or size, sha-256, inode and the attribute's bytes.
state() {
    [[ -f $1 ]] || { echo "absent"; return 0; }
    printf 'present size=%s sha256=%s inode=%s attribute=%s\n' "$(/usr/bin/stat -f %z "$1")" \
        "$(/usr/bin/shasum -a 256 "$1" | /usr/bin/cut -d' ' -f1)" "$(/usr/bin/stat -f %i "$1")" \
        "$(/usr/bin/xattr -px "$attribute" "$1" 2> /dev/null | /usr/bin/tr -d ' \n' || true)"
}
field() { /usr/bin/sed -n "s/.* $1=\([^ ]*\).*/\1/p" <<< "$2"; }
# The bytes and the attribute, which a move keeps (the inode too, on one volume).
contents() { printf '%s %s\n' "$(field sha256 "$1")" "$(field attribute "$1")"; }
names() { /bin/ls -1A "${record%/*}" 2> /dev/null | /usr/bin/grep -iE 'vault|sealed|didnt-open|record' || true; }
stopped() {
    [[ $mm_dry == 1 ]] && return 0
    local printed
    printed=$(/bin/launchctl print "gui/$mm_uid/dev.vibeswitcher.node" 2> /dev/null) || return 0
    if /usr/bin/grep -qE '^	pid = [0-9]+' <<< "$printed"; then
        mm_stop "the node's job runs a process: stop the node first (step 5.2's line), then run this again; nothing was moved"
    fi
}
snapshot() {
    /bin/mkdir -p -m 700 "$aside"
    state "$record" > "$aside/snapshot.txt"
    names > "$aside/names.txt"
    echo "snapshot: $(cat "$aside/snapshot.txt")"
}
compare() {
    [[ -f $aside/snapshot.txt ]] || mm_stop "no snapshot yet: run node-record.sh snapshot first"
    local before now new
    before=$(cat "$aside/snapshot.txt")
    now=$(state "$record")
    echo "before: $before"
    echo "now:    $now"
    if [[ $now == "$before" ]]; then echo "record: SAME"
    elif [[ $now == present* && $(field inode "$now") == "$(field inode "$before")" ]]; then echo "record: UPDATED IN PLACE (the same file, written by the node itself)"
    else echo "record: REPLACED (another file, or gone)"; fi
    new=$(names | /usr/bin/grep -vxF -f "$aside/names.txt" || true)
    echo "new record-like names beside it: ${new:-none}"
}
set_aside() {
    stopped
    [[ -f $record ]] || mm_stop "there is no record at ~/.vibeswitcher/v2/node/lead/vault.sealed to set aside"
    [[ ! -e $aside/vault.sealed ]] || mm_stop "a record is aside already: run node-record.sh back first"
    /bin/mkdir -p -m 700 "$aside"
    state "$record" > "$aside/original.txt"
    /bin/mv -n "$record" "$aside/vault.sealed"
    [[ $(contents "$(state "$aside/vault.sealed")") == "$(contents "$(cat "$aside/original.txt")")" ]] \
        || mm_stop "the record set aside isn't the record as it was: it is in ~/vs-trial/record-aside/vault.sealed; tell the lead"
    echo "set aside: ~/vs-trial/record-aside/vault.sealed, bytes and attribute as they were"
    snapshot
}
place() {
    stopped
    [[ -f $aside/vault.sealed ]] || mm_stop "set the record aside first (node-record.sh aside)"
    [[ ! -e $record ]] || mm_stop "something is at the record's path already: run node-record.sh back first"
    if [[ $1 == invalid ]]; then
        (umask 077 && /usr/bin/head -c 92 /dev/urandom > "$record")
        echo "placed: 92 random bytes, no attribute (an invalid ciphertext)"
    else
        [[ -f $1 && ! -L $1 ]] || mm_stop "$1 isn't a file"
        /bin/cp "$1" "$record"
        /bin/chmod 600 "$record"
        local had
        had=$(/usr/bin/xattr -px "$attribute" "$1" 2> /dev/null | /usr/bin/tr -d ' \n' || true)
        [[ $(field attribute "$(state "$record")") == "$had" ]] || mm_stop "the copy lost the file's attribute"
        echo "placed: a copy of $(mm_scrub <<< "$1"), attribute ${had:-none, so the node is expected to hold}"
    fi
    snapshot
}
back() {
    stopped
    [[ -f $aside/vault.sealed ]] || mm_stop "no record is aside"
    if [[ -e $record ]]; then
        local placed
        placed=$aside/placed-$(/bin/date +%Y%m%d-%H%M%S).sealed
        /bin/mv -n "$record" "$placed"
        echo "moved what was at the record's path to ~/vs-trial/record-aside/${placed##*/}"
    fi
    /bin/mv -n "$aside/vault.sealed" "$record"
    [[ $(contents "$(state "$record")") == "$(contents "$(cat "$aside/original.txt")")" ]] \
        || mm_stop "the record put back isn't the one set aside: tell the lead before starting the node"
    echo "back: the record as it was set aside"
    snapshot
}

if [[ $mm_dry == 1 ]]; then
    {
        echo "== snapshot, then compare unchanged"; snapshot; compare
        echo "== a write in place by the node"; printf 'x' | /bin/dd of="$record" bs=1 seek=5 conv=notrunc 2> /dev/null; compare; snapshot
        echo "== aside (the missing record), compare: still absent"; set_aside; compare
        echo "== place invalid, compare after a hold that wrote nothing"; place invalid; compare
        echo "== back"; back
        echo "== aside, place a restored copy (attribute kept), back"; set_aside; place "$aside/vault.sealed"; back
    } > "$out" 2>&1
    /usr/bin/sed -e "s#$tool_scratch#<scratch>#g" "$out"
    mm_say "dry run done: the whole sequence on a scratch fixture"
    exit 0
fi
mm_name=node-record-$step
case $step in
    snapshot) snapshot ;;
    compare) compare ;;
    aside) set_aside ;;
    place) place "$what" ;;
    back) back ;;
esac > "$out"
mm_record "$out"
