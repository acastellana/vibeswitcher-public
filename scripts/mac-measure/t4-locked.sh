#!/bin/bash
# K-LA-11, while locked: a launchd job asks with the login words while the screen is locked (the lock is read from the
# session dictionary by a watcher job; the ask starts only once it reads locked).
# Decides: the notice's text only (the host mints no grant while locked either way).
#
# Run in Terminal:  bash scripts/mac-measure/t4-locked.sh       (--dry-run: says what it would do, shows nothing)
# You do: lock the screen (⌃⌘Q), wait about 20 s, unlock with Touch ID; Cancel any dialog you see; approve nothing.
# About 2 minutes.
# Result: RECORDED, how the ask ended (unavailable, declined, or a dialog over the lock screen) and what you saw.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-11 -- "$@"
words=$(mm_t4_login_words)
mm_t4_see lock "you lock the screen (⌃⌘Q) when asked, wait about 20 s, then unlock with Touch ID."
mm_t4_see locked "while locked, a job asks: a system dialog '… is trying to $words' may show over the lock screen, or after you unlock, or not at all: Cancel any you see; approve nothing."
mm_t4_goahead
mm_t4_build la lockwatch
mm_t4_job t4-lockwatch 0 "$mm_t4_bin/lockwatch" watch
watch=$mm_out/$mm_label.out
mm_t4_next "Press Return, then lock the screen (⌃⌘Q)"
[[ $mm_dry == 1 ]] || mm_wait_for "$watch" 'locked=true' 120
mm_t4_ask_job locked t4-locked "$mm_t4_bin/words/vibeswitcher" "$words" 60
mm_t4_outcome "$mm_out/$mm_label.out" 90
outcome=$(/usr/bin/grep -E '^(availability|outcome)=' "$mm_out/$mm_label.out" 2> /dev/null | /usr/bin/tr '\n' ' ' || true)
mm_t4_question seen "Did a dialog show over the lock screen, after the unlock, or not at all?"
mm_t4_end RECORDED "${outcome:-no outcome}; seen: ${seen:-?}" "$watch" "$mm_out/$mm_label.out"
