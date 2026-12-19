#!/bin/bash
# K-LA-8, the login dialog's words (docs/process/v2-mac-login-sitting.md; the design's "The dialog's words"). A launchd
# job (ppid 1) runs a bare CLI named `vibeswitcher` by absolute path, outside any bundle, and asks with the proposed
# login reason; then a second program of the same file name (built again: another binary) asks the same (N3).
# Decides: the login and unlock reasons' final words (MacLoginWordsTests pins them); records the title, never relied on.
#
# Run in Terminal:  bash scripts/mac-measure/t4-words.sh        (--dry-run: says what it would do, shows nothing)
# You see: two system dialogs, one after the other: screenshot each (⌘⇧4, Space, click), then Cancel. About 3 minutes.
# Result: PASS when you say the reason read in full after the title, the time and the build included; FAIL when not.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-8 -- "$@"
words=$(mm_t4_login_words)
mm_say "The reason it asks with (${#words} characters, the design's limit 120): $words"
mm_t4_see words "a system dialog (Touch ID, or your password) whose program is named vibeswitcher: '… is trying to $words'. Screenshot it (⌘⇧4, Space, click the dialog), then press Cancel."
mm_t4_see lookalike "the same dialog again, from a second program also named vibeswitcher (another binary): screenshot it, then press Cancel."
mm_t4_goahead
mm_t4_build la lookalike
mm_t4_ask_job words t4-words "$mm_t4_bin/words/vibeswitcher" "$words" 60
first=$mm_out/$mm_label.out
mm_t4_outcome "$first" 90
mm_t4_question shown "Type the first dialog's words exactly as shown, its title line first"
mm_t4_question full "Did the reason read in full after the title, the time and the build included? (yes/no)"
mm_t4_next "The second program next."
mm_t4_ask_job lookalike t4-look "$mm_t4_bin/look/vibeswitcher" "$words" 60
mm_t4_outcome "$mm_out/$mm_label.out" 90
mm_t4_question second "Type the second dialog's title line as shown"
case $full in y* | Y*) status=PASS ;; n* | N*) status=FAIL ;; *) status=RECORDED ;; esac
mm_t4_end "$status" "the reason in full: ${full:-?}; first dialog: ${shown:-?}; the look-alike's title: ${second:-?}" \
    "$first" "$mm_out/$mm_label.out"
