#!/bin/bash
# K-LA-12, the unlock signal: a scratch LaunchAgent (lockwatch) logs each com.apple.screenIsLocked / screenIsUnlocked
# notice and, polling every 0.25 s, the session dictionary's locked key, through: a lock and a Touch ID unlock; a screen
# saver dismissed inside your "require password" grace period (N2 (a)); an Apple Watch unlock after the display slept,
# if you have one (N2 (b)); a fake screenIsUnlocked posted by a second process while unlocked.
# Decides: T4b, notification or polling (the host polls the dictionary every 2 s if a notice isn't delivered), whether
# the grace-period case needs a locked reading that lasted past the grace period, and whether Q3 can be met at all.
#
# Run in Terminal:  bash scripts/mac-measure/t4-unlock.sh       (--dry-run: says what it would do, shows nothing)
# You do: lock and unlock; dismiss the screen saver it starts; optionally the Watch; then wait. About 4 minutes.
# Result: PASS when the real lock and unlock notices come within 2 s of the dictionary's change, the key reads true
# while locked, the dictionary is never nil, the grace-period screen saver never reads locked, and the fake changes
# nothing; FAIL otherwise (the Watch case recorded).
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-12 -- "$@"
marks=$mm_out/marks.txt
mark() { printf '%s %s\n' "$(/bin/date +%s)" "$1" >> "$marks"; }
mm_t4_see lock "you lock the screen (⌃⌘Q), wait 5 s, unlock with Touch ID, and press Return here."
mm_t4_see screensaver "the screen saver starts (this script starts it): move the mouse within your 'require password' grace period, so it doesn't ask for a password, then press Return here."
mm_t4_see watch "only if you have an Apple Watch with unlock on: let the display sleep, wake it, let the Watch unlock it, press Return."
mm_t4_see fake "nothing: it posts a fake 'screen is unlocked' notice from another process; just wait."
mm_t4_goahead
mm_t4_build lockwatch
mm_t4_job t4-unlock 0 "$mm_t4_bin/lockwatch" watch
log=$mm_out/$mm_label.out
[[ $mm_dry == 1 ]] || mm_wait_for "$log" 'kind=start' 30
mark lock-start
mm_t4_next "Lock (⌃⌘Q) now; wait 5 s; unlock with Touch ID; then press Return"
mark lock-end
mm_t4_question grace "System Settings › Lock Screen: is 'Require password after screen saver begins' set to Immediately? (yes/no)"
if [[ $grace == [yY]* ]]; then
    mm_say "No grace period to measure: the screen-saver case is skipped (recorded)."
else
    mm_t4_next "Press Return to start the screen saver; move the mouse within your grace period, then press Return again"
    mark saver-start
    if [[ $mm_dry == 1 ]]; then mm_say "(dry run: would start the screen saver: open -a ScreenSaverEngine)"; else /usr/bin/open -a ScreenSaverEngine; fi
    mm_t4_next "Screen saver dismissed?"
    mark saver-end
fi
mm_t4_question watch "Do you have an Apple Watch with unlock on, and will you try it now? (yes/no)"
if [[ $watch == [yY]* ]]; then
    mark watch-start
    mm_t4_next "Let the display sleep, wake it, let the Watch unlock it; then press Return"
    mark watch-end
fi
mark fake-start
if [[ $mm_dry == 1 ]]; then
    mm_say "(dry run: would post the fake notice: lockwatch post)"
else
    "$mm_t4_bin/lockwatch" post | /usr/bin/tee -a "$mm_out/post.txt"
    mm_wait_soft "$log" 'kind=notify name=com.apple.screenIsUnlocked' 10 || true
    /bin/sleep 2 # the dictionary's next polls after the fake: a change would show within 0.25 s
fi
mark fake-end
if [[ $mm_dry == 1 ]]; then mm_t4_end DRY-RUN "notices vs the dictionary, the grace period, the fake"; exit 0; fi
# Each phase from the marks, read against the log: notices and the dictionary's changes, with their times.
verdict=$(/usr/bin/awk '
    FNR == NR { at[$2] = $1; next }
    {
        t = $1; sub(/^t=/, "", t); t += 0
        kind = $2; sub(/^kind=/, "", kind); name = $3; sub(/^name=/, "", name); state = $4; sub(/^locked=/, "", state)
        if (state == "nil") nil = 1
        if (t >= at["lock-start"] && t <= at["lock-end"]) {
            if (kind == "poll" && state == "true" && !pl) pl = t
            if (kind == "poll" && state != "true" && pl && !pu) pu = t
            if (kind == "notify" && name == "com.apple.screenIsLocked" && !nl) { nl = t; nl_state = state }
            if (kind == "notify" && name == "com.apple.screenIsUnlocked" && !nu) { nu = t; nu_state = state }
            if (pu && !unlocked_state) unlocked_state = state
        }
        if ("saver-start" in at && t >= at["saver-start"] && t <= at["saver-end"] && state == "true") saver_locked = 1
        if ("watch-start" in at && t >= at["watch-start"] && t <= at["watch-end"]) { watch = watch " " kind ":" name ":" state }
        if (t >= at["fake-start"] && t <= at["fake-end"]) {
            if (kind == "notify" && name == "com.apple.screenIsUnlocked") fake_seen = 1
            if (kind == "poll") fake_changed = 1
        }
    }
    function d(a, b) { return a && b ? sprintf("%.2f", (a > b ? a - b : b - a)) : "none" }
    END {
        ok = pl && pu && nl && nu && d(nl, pl) + 0 <= 2 && d(nu, pu) + 0 <= 2 && !nil && !saver_locked && !fake_changed
        printf "%s lock: notice-vs-dictionary %ss, unlock: %ss; unlocked reads %s; dictionary nil: %s; grace-period saver read locked: %s; fake delivered: %s, changed the dictionary: %s; watch:%s\n",
            ok ? "PASS" : "FAIL", d(nl, pl), d(nu, pu), unlocked_state ? unlocked_state : "?", nil ? "yes" : "no",
            ("saver-start" in at) ? (saver_locked ? "yes" : "no") : "not measured (no grace period)", fake_seen ? "yes" : "no", fake_changed ? "yes" : "no", watch ? watch : " not run"
    }' "$marks" "$log")
mm_t4_end "${verdict%% *}" "${verdict#* }" "$marks" "$log" "$mm_out/post.txt"
