#!/bin/bash
# K-LA-14, two dialogs (the owed step 3): (1) a login-worded dialog left up when a second one comes; (2) a login-worded
# dialog while another program's Keychain prompt is up (the keychain probe reading an item it isn't on the list of, in
# a scratch keychain of this run: never yours).
# Decides: nothing in the code; what the words or the notice tell you that you may see.
#
# Run in Terminal:  bash scripts/mac-measure/t4-two.sh          (--dry-run: says what it would do, shows nothing)
# You see: two system dialogs, then a Keychain prompt and a system dialog together; you Cancel the dialogs and click
# Deny on the Keychain prompt (never Allow, never Always Allow). About 4 minutes.
# Result: RECORDED, what you saw each time (queued, replaced, side by side).
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-14 -- "$@"
words=$(mm_t4_login_words)
service=dev.vibeswitcher.measure.t4-two
mm_t4_see first "a system dialog '… is trying to $words': leave it alone."
mm_t4_see second "a second system dialog, the same words, while the first is up: look at what happens to the first; then Cancel both."
mm_t4_see keychain-prompt "a Keychain prompt: 'kc-a wants to use your confidential information stored in \"$service\" in your keychain' (a scratch keychain of this run): leave it up, and at the end click Deny."
mm_t4_see over-keychain "a system dialog '… is trying to $words' while that Keychain prompt is up: look, then Cancel it."
mm_t4_goahead
mm_t4_build la kc
mm_kc_setup 1
k=${mm_kc_files[0]}
mm_kc B add "$k" "$service" probe made-by-b
mm_t4_ask_job first t4-two1 "$mm_t4_bin/words/vibeswitcher" "$words" 60
one=$mm_out/$mm_label.out
[[ $mm_dry == 1 ]] || mm_wait_for "$one" '^asking' 30
mm_t4_next "When the first dialog is up, press Return here (leave the dialog alone)"
mm_t4_ask_job second t4-two2 "$mm_t4_bin/words/vibeswitcher" "$words" 60
two=$mm_out/$mm_label.out
mm_t4_outcome "$one" 90
mm_t4_outcome "$two" 90
mm_t4_question both "What did you see when the second came: queued, replaced, side by side (or your words)?"
mm_t4_raise keychain-prompt "the keychain probe (program A) reads program B's item in the scratch keychain with the UI allowed"
if [[ $mm_dry == 1 ]]; then
    MM_KC_ASK=1 mm_kc A ask "$k" "$service" probe
else
    MM_KC_ASK=1 mm_kc A ask "$k" "$service" probe > "$mm_out/kc-ask.txt" 2>&1 &
    kc_pid=$!
    mm_kc_bg_pid=$kc_pid
fi
mm_t4_next "When the Keychain prompt is up, press Return here (leave the prompt alone)"
mm_t4_ask_job over-keychain t4-two3 "$mm_t4_bin/words/vibeswitcher" "$words" 60
three=$mm_out/$mm_label.out
mm_t4_outcome "$three" 90
mm_t4_question over "What did you see: the dialog over, under, or beside the Keychain prompt (or your words)?"
if [[ $mm_dry != 1 ]]; then
    mm_say "Now click Deny on the Keychain prompt. This waits for it to end (it is never killed)."
    wait "$kc_pid" || true
fi
mm_t4_end RECORDED "two dialogs: ${both:-?}; with a Keychain prompt: ${over:-?}" "$one" "$two" "$three" "$mm_out/kc-ask.txt"
