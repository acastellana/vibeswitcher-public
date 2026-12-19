#!/bin/bash
# K-LA-18, provisioning's proof: in a scratch keychain of this run, program A (not on the item's list: program B made
# it) reads the item with the UI allowed and you answer "Allow" once (never "Always Allow", which would change the
# item's access list); then A reads again with no UI in the same process, then a fresh process of A does.
# Decides: T4d's wiring, where provisioning's proving read runs: in the typed start's own process if the same-process
# no-UI read fails (so a success proves A is on the list), else in a fresh child process of the CLI.
#
# Run in Terminal:  bash scripts/mac-measure/t4-allow.sh        (--dry-run: says what it would do, calls nothing)
# You see: one Keychain prompt, which asks for the scratch keychain's throwaway password (printed just before it:
# type it into the prompt, nowhere else) and offers Always Allow, Deny, Allow: click Allow. Nothing else should
# appear. About 1 minute.
# Result: PASS when the Allow read succeeded and both no-UI reads after it fail with nothing on screen; FAIL when the
# same-process read succeeds (the proving read moves to a fresh child) or anything else appeared.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-18 -- "$@"
service=dev.vibeswitcher.measure.t4-allow
mm_t4_see keychain-prompt "one Keychain prompt: 'kc-a wants to use your confidential information stored in \"$service\" in your keychain', asking for the scratch keychain's password: type the throwaway password printed here just before (a throwaway for a scratch keychain file of this run, deleted with it: never your Mac's or your login password), then click Allow (NOT Always Allow)."
mm_t4_goahead
mm_t4_build kc
mm_kc_setup 1
k=${mm_kc_files[0]}
mm_kc B add "$k" "$service" provisioning made-by-b
if [[ $mm_dry == 1 ]]; then
    mm_say "(dry run: here it prints the scratch keychain's throwaway password, for the prompt)"
else
    mm_say ""
    mm_say "The scratch keychain's throwaway password, for the prompt only (a scratch keychain file's, deleted with it; never your Mac's password): ${mm_kc_passwords[0]}"
fi
mm_t4_raise keychain-prompt "the keychain probe (program A) reads program B's item with the UI allowed"
MM_KC_ASK=1 mm_kc A ask "$k" "$service" provisioning
asked=$(/usr/bin/grep -E 'read with the UI allowed' "$mm_out/kc.txt" 2> /dev/null | /usr/bin/sed -n 's/.*status=\([^ ]*\).*/\1/p' | /usr/bin/tail -1 || true)
same=$(mm_kc_status)
mm_kc A read "$k" "$service" provisioning
fresh=$(mm_kc_status)
mm_t4_question shown "Did you click Allow (not Always Allow), and did anything else appear on screen? (e.g. 'allow, nothing else')"
status=FAIL
if [[ $asked == 0 && $same != 0 && $fresh != 0 && $shown == [aA]llow* && $shown != *[aA]lways* ]]; then status=PASS; fi
mm_t4_end "$status" "the Allow read: status ${asked:-?}; no-UI read in the same process: ${same:-?}; in a fresh process: ${fresh:-?}; you: ${shown:-?}" "$mm_out/kc.txt"
