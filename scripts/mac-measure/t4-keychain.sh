#!/bin/bash
# K-LA-17, the budget item (F4, N4), in scratch keychains of this run only (scripts/lib/scratch-keychain.sh: never to
# lock, deleted at the end), every call with no UI, Ctrl-C ignored, nothing timed out or killed:
#   (a) the positive control: program A makes an item, then its own no-UI read and no-UI update succeed;
#   (b) program B (not on the item's list): a no-UI read, an update, a delete;
#   (c) B deletes and re-adds the item with an access list naming A: an access-list call, which this script never
#       makes (the project's rule): it is taken as possible (N4 (b));
#   (e) two keychains each holding an item of the same service and account: a no-UI read given one of them as its
#       explicit search list returns that one's item (N4 (c));
#   (d) last (the one step like 2026-11-26's): the keychain file copied, the item changed, the copy put back while
#       securityd runs (a copy beside it renamed over it), then A reads; what to do if the login keychain locks is said
#       before it, and nothing is killed or timed out during it.
# Decides: T4d's budget (its stated limit: what (b) to (d) allow); gates the build.
#
# Run in Terminal:  bash scripts/mac-measure/t4-keychain.sh     (--dry-run: says what it would do, calls nothing)
# You see: nothing. If anything appears on screen, press Cancel and say so: that stops the build. About 1 minute.
# Result: PASS when (a) holds, (b)'s read fails, (e) returns its own item, and nothing appeared; FAIL otherwise; (b)'s
# update and delete and (d) are recorded as possible or refused.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-17 -- "$@"
service=dev.vibeswitcher.measure.t4-budget
mm_t4_see nothing "nothing on screen: keychain calls with no UI, in two scratch keychains of this run. If anything appears, press Cancel and say so at the end."
mm_t4_see login-lock "last, step (d) puts a scratch keychain file back while securityd runs (the one step like 2026-11-26's): if your login keychain then locks, unlock it in Keychain Access (File › Unlock Keychain \"login\"); nothing of the node is running. It is said again just before."
mm_t4_goahead
mm_t4_build kc
mm_kc_setup 2
k=${mm_kc_files[0]}
k2=${mm_kc_files[1]}
st() { mm_kc_status; }
# (a)
mm_kc A add "$k" "$service" budget count-1
add_a=$(st)
mm_kc A read "$k" "$service" budget
read_a=$(st)
mm_kc A update "$k" "$service" budget count-2
update_a=$(st)
a="add $add_a, read $read_a, update $update_a"
# (b)
mm_kc B read "$k" "$service" budget
read_b=$(st)
mm_kc B update "$k" "$service" budget count-9
update_b=$(st)
mm_kc B delete "$k" "$service" budget
delete_b=$(st)
b="read $read_b, update $update_b, delete $delete_b"
# (e)
mm_kc A add "$k" "$service" same from-first
mm_kc A add "$k2" "$service" same from-second
mm_kc A read "$k2" "$service" same
e_value=$(mm_kc_value)
mm_kc A read "$k" "$service" same
e_first=$(mm_kc_value)
# (d) last: the one step like 2026-11-26's (a file under securityd changed while it runs). What to do if the login
# keychain locks is said first; nothing is killed or timed out during it (Ctrl-C ignored since mm_kc_setup).
if [[ $mm_dry == 1 ]]; then
    mm_say "(dry run: here it says what to do if the login keychain locks, and waits for Return)"
else
    mm_say ""
    mm_say "Last step, (d): a scratch keychain file is put back under securityd while it runs. If your login keychain locks"
    mm_say "afterwards (a password prompt from the system, or Keychain Access showing 'login' locked): unlock it in Keychain"
    mm_say "Access (File › Unlock Keychain \"login\") with your login password. Nothing of the node is running. Don't press"
    mm_say "Ctrl-C or close this window during it: nothing is killed or timed out; it ends by itself."
fi
mm_t4_next "Ready for (d)?"
# (d): A's item back at count-4 (B may have deleted it), the file copied, the item changed to count-5, the copy put back.
mm_kc A delete "$k" "$service" budget
mm_kc A add "$k" "$service" budget count-4
copy=$tool_scratch/kc0/copy.keychain-db
if [[ $mm_dry == 1 ]]; then mm_say "(dry run: would copy $k to $copy)"; else /bin/cp -p "$k" "$copy"; fi
mm_kc A update "$k" "$service" budget count-5
# Put back as securityd itself writes: a copy beside it, renamed over it (never truncated in place under securityd).
if [[ $mm_dry == 1 ]]; then mm_say "(dry run: would put $copy back over $k by a copy beside it renamed over it, securityd running)"
else /bin/cp -p "$copy" "$k.back" && /bin/mv -f "$k.back" "$k"; fi
mm_kc A read "$k" "$service" budget
d="after the copy went back, A read status $(st) value $(mm_kc_value) (count-4: rolled back; count-5: not)"
mm_t4_question shown "Did anything appear on screen during these calls? (no, or what)"
status=FAIL
if [[ $add_a == 0 && $read_a == 0 && $update_a == 0 && $read_b != 0 && $e_value == from-second && $e_first == from-first && $shown == [nN]* ]]; then
    status=PASS
fi
mm_t4_end "$status" "(a) $a; (b) $b; (c) not run: an access-list call, taken as possible; (d) $d; (e) explicit list: second $e_value, first $e_first; on screen: ${shown:-?}" "$mm_out/kc.txt"
