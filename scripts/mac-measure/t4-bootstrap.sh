#!/bin/bash
# K-LA-20, a bootstrap port that isn't launchd's (the review's "Seen, not T4's", on the Mac switch-on list since the
# lead's 2026-12-03 decision; K-M1 (n6)): a parent spawns a child with a port of its own as the child's bootstrap port,
# as any program of yours can spawn the pinned CLI; the child looks up com.apple.SecurityServer (the Keychain's
# service) and nothing else. The parent logs what reaches its port and never answers. The control: the same child
# spawned with launchd's port. No dialog, no keychain call, no job loaded.
# Decides: for the switch-on review, whether the CLI's lookups (through which the dialog's answer and the Keychain are
# reached) go to whoever spawned it, and what the CLI sees when that one doesn't answer.
#
# Run in Terminal:  bash scripts/mac-measure/t4-bootstrap.sh    (--dry-run: says what it would do, runs nothing)
# You see: nothing. About 15 seconds.
# Result: RECORDED: how many messages reached the parent's port (their ids), how the child's lookup ended there, and
# the control's lookup.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-20 -- "$@"
mm_t4_see nothing "nothing on screen: two short-lived processes of this run, about 15 seconds."
mm_t4_goahead
mm_t4_build bport
if [[ $mm_dry == 1 ]]; then
    mm_say "(dry run: would run bport control, then bport parent 5)"
    mm_t4_end DRY-RUN "whether the child's lookups reach the parent's port, and how its lookup ends there"
    exit 0
fi
"$mm_t4_bin/bport" control | /usr/bin/tee "$mm_out/control.txt"
"$mm_t4_bin/bport" parent 5 | /usr/bin/tee "$mm_out/parent.txt"
received=$(/usr/bin/grep -c '^parent received' "$mm_out/parent.txt" || true)
ids=$(/usr/bin/sed -n 's/^parent received #[0-9]*: id=\([^ ]*\) .*/\1/p' "$mm_out/parent.txt" | /usr/bin/sort -u | /usr/bin/tr '\n' ' ')
child=$(/usr/bin/sed -n 's/^child: lookup of com.apple.SecurityServer: //p' "$mm_out/parent.txt")
control=$(/usr/bin/sed -n 's/^child: lookup of com.apple.SecurityServer: //p' "$mm_out/control.txt")
mm_t4_end RECORDED "the parent's port got $received message(s) (ids ${ids:-none}); the child's lookup there: ${child:-no line}; control (launchd's port): ${control:-no line}" \
    "$mm_out/control.txt" "$mm_out/parent.txt"
