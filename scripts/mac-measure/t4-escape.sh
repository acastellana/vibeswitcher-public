#!/bin/bash
# K-LA-15, a real Escape (the owed step 1 of K-LA-7): the Escape key, pressed by you, on the login-worded dialog from a
# launchd job. K-LA-7's untrusted, posted Escape stays the boundary fact; this is the real key.
# Decides: nothing in the code; the switch-on's list (T4f) records that Escape reads as declined.
#
# Run in Terminal:  bash scripts/mac-measure/t4-escape.sh       (--dry-run: says what it would do, shows nothing)
# You see: one system dialog; press the Escape key (nothing else). About 1 minute.
# Result: PASS when the dialog ends `declined` and you say it closed at once; FAIL otherwise.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-15 -- "$@"
words=$(mm_t4_login_words)
mm_t4_see escape "a system dialog: '… is trying to $words'. Press the Escape key, nothing else."
mm_t4_goahead
mm_t4_build la
mm_t4_ask_job escape t4-escape "$mm_t4_bin/words/vibeswitcher" "$words" 60
mm_t4_outcome "$mm_out/$mm_label.out" 90
outcome=$(/usr/bin/grep -E '^outcome=' "$mm_out/$mm_label.out" 2> /dev/null | /usr/bin/tail -1 || true)
mm_t4_question closed "Did the dialog close at once when you pressed Escape? (yes/no)"
status=FAIL
if [[ $outcome == outcome=declined* && $closed == [yY]* ]]; then status=PASS; fi
mm_t4_end "$status" "${outcome:-no outcome}; closed at once: ${closed:-?}" "$mm_out/$mm_label.out"
