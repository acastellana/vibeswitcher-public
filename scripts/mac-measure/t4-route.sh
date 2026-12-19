#!/bin/bash
# K-LA-16, the password route: K-LA-3's owed one word (which route approved on 2026-11-26: your password or your
# finger), and, if you work with the lid closed, the login-worded dialog with the lid closed (LA-4's case).
# Decides: nothing in the code (U3 stands: the login password answers too); recorded for the switch-on (T4f).
#
# Run in Terminal:  bash scripts/mac-measure/t4-route.sh        (--dry-run: says what it would do, shows nothing)
# You see: a question; a dialog only if you say you work with the lid closed (then: close the lid, answer it however
# it lets you). About 1 minute, 2 with the lid.
# Result: RECORDED, the route and the lid-closed outcome.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-16 -- "$@"
words=$(mm_t4_login_words)
mm_t4_see lid "only if you say you work with the lid closed: close the lid (external display and keyboard on), then a system dialog '… is trying to $words': approve it however it lets you (password or a Touch ID keyboard)."
mm_t4_goahead
mm_t4_question route "Which route did K-LA-3 take on 2026-11-26: password, finger, or unknown?"
mm_t4_question lid "Do you work with the lid closed? (yes/no)"
lid_outcome="not run"
if [[ $mm_dry == 1 || $lid == [yY]* ]]; then
    mm_t4_build la
    mm_t4_next "Close the lid now (external display and keyboard on), then press Return here"
    mm_t4_ask_job lid t4-route "$mm_t4_bin/words/vibeswitcher" "$words" 60
    mm_t4_outcome "$mm_out/$mm_label.out" 90
    lid_outcome=$(/usr/bin/grep -E '^outcome=' "$mm_out/$mm_label.out" 2> /dev/null | /usr/bin/tail -1 || echo "no outcome")
    mm_t4_question how "How did you answer it with the lid closed?"
fi
mm_t4_end RECORDED "K-LA-3's route: ${route:-?}; lid closed: $lid_outcome ${how:+($how)}"
