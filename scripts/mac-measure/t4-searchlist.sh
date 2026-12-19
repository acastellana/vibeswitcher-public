#!/bin/bash
# K-LA-19, a same-named item earlier in the search list (the review's "Seen, not T4's", on the Mac switch-on list since
# the lead's 2026-12-03 decision): today's nodeRecord names no keychain, so its read takes the search list's first match.
# Measured on scratch keychains of this run and the first one's scratch HOME only: two keychains, each with an item of
# the same service and account; that HOME's search list set to the second, then the first (a preference a program
# changes with no prompt); a no-UI read with no keychain named (as nodeRecord) on that HOME, and one naming the first
# keychain explicitly (as T4's readers, N4 (c)). Your own search list is only read (list-keychains, no -s): whether
# anything comes before your login keychain today.
# Decides: whether the Mac switch-on needs nodeRecord to name the login keychain (a substitution, not a disclosure).
#
# Run in Terminal:  bash scripts/mac-measure/t4-searchlist.sh   (--dry-run: says what it would do, calls nothing)
# You see: nothing. About 1 minute.
# Result: PASS when the explicit read returns its own keychain's item with nothing on screen; FAIL otherwise. Recorded
# beside it: what the unnamed read returned (the first in the list wins: the switch-on's condition) and whether your
# search list has anything before the login keychain.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-19 -- "$@"
service=dev.vibeswitcher.measure.t4-searchlist
mm_t4_see nothing "nothing on screen: two scratch keychains and their scratch HOME's search list; your own search list is only read. If anything appears, Cancel it and say so."
mm_t4_goahead
mm_t4_build kc
mm_kc_setup 2
k=${mm_kc_files[0]}
k2=${mm_kc_files[1]}
if [[ $mm_dry == 1 ]]; then
    mm_say "(dry run: would read your search list, names only: list-keychains -d user)"
    yours="dry"
else
    yours=$(/usr/bin/security list-keychains -d user | /usr/bin/sed -e 's/^ *"//' -e 's/"$//' | mm_scrub | /usr/bin/tr '\n' ' ')
fi
first=${yours%% *}
mm_kc A add "$k" "$service" node from-first
mm_kc A add "$k2" "$service" node from-second
mm_kc_use 0
# The search list of the first scratch keychain's own HOME (HOME and CFFIXED_USER_HOME both on it): never yours. It must
# name nothing outside this run's scratch folder before it is set (nothing of yours shows through) and after.
# MM_DRY_SEARCHLIST (tests only) is the list a dry run checks in place of that HOME's, which it doesn't read.
scratch_only() {
    local path
    for path in $1; do
        case $path in "$tool_scratch"/* | /private"$tool_scratch"/*) ;; *) mm_stop "the scratch HOME's search list names $path, outside the scratch folder: $2" ;; esac
    done
}
scratch_list() {
    HOME="$scratch_keychain_home" CFFIXED_USER_HOME="$scratch_keychain_home" /usr/bin/security list-keychains -d user < /dev/null \
        | /usr/bin/sed -e 's/^ *"//' -e 's/"$//' | /usr/bin/tr '\n' ' '
}
if [[ $mm_dry == 1 ]]; then before=${MM_DRY_SEARCHLIST:-}; else before=$(scratch_list); fi
scratch_only "$before" "nothing set"
if [[ $mm_dry == 1 ]]; then
    mm_say "(dry run: would set the scratch HOME ${mm_kc_homes[0]}'s search list to $k2 then $k, and read it back)"
    listed=${MM_DRY_SEARCHLIST:-}
else
    # The one call that sets a search list (KeychainCallLintTests allows it, by this line): the scratch HOME's.
    HOME="$scratch_keychain_home" CFFIXED_USER_HOME="$scratch_keychain_home" /usr/bin/security list-keychains -d user -s "$k2" "$k" < /dev/null \
        || mm_stop "couldn't set the scratch HOME's search list"
    listed=$(scratch_list)
fi
scratch_only "$listed" "nothing read"
MM_KC_HOME=0 mm_kc A read-list "$service" node
unnamed=$(mm_kc_value)
unnamed_status=$(mm_kc_status)
mm_kc A read "$k" "$service" node
named=$(mm_kc_value)
mm_t4_question shown "Did anything appear on screen? (no, or what)"
status=FAIL
if [[ $named == from-first && $shown == [nN]* ]]; then status=PASS; fi
mm_t4_end "$status" "named keychain: $named; no keychain named (search list second, first): status $unnamed_status ${unnamed:-nothing}; your search list's first: ${first:-?}; on screen: ${shown:-?}" "$mm_out/kc.txt"
