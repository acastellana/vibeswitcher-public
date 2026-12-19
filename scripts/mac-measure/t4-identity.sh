#!/bin/bash
# K-LA-13, the login identity (F4, N1): a scratch LaunchAgent (RunAtLoad, label dev.vibeswitcher.measure.t4-identity,
# its plist the one file this writes in ~/Library/LaunchAgents) writes kern.bootsessionuuid, kern.boottime, its audit
# session id (asid), the utmpx `console` login's time and /var/run/utmpx's owner at each start: now, after its job
# restarts, after a sleep and wake, after a clock change (part A); after a log out and in (part B); after a restart
# (part C).
# Decides: the login window's identity (T4a, T4d). Fails: the build stops and the question goes back to you (F4).
#
# Run in Terminal:  bash scripts/mac-measure/t4-identity.sh install   (part A; then the agent stays for B and C)
#                   bash scripts/mac-measure/t4-identity.sh record    (after the log out and in; again after the restart)
#                   bash scripts/mac-measure/t4-identity.sh remove    (boots the agent out, deletes its plist)
#                   any of them with --dry-run: says what it would do, writes and shows nothing
# You do (install): put the Mac to sleep and wake it; change the time by an hour and set it back. About 5 minutes.
# Result: install: PASS when the boot session and the asid held through the job restart, the sleep and the clock
# change, utmpx is root's and its console login is set; record: PASS when, after a re-login, the asid changed and the
# boot session didn't, or after a restart, the boot session changed; and the console login is the new one.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-13 install record remove -- "$@"
label=dev.vibeswitcher.measure.t4-identity
plist=$HOME/Library/LaunchAgents/$label.plist
keep=$mm_t4_keep/identity
log=$keep/identity.log
if [[ $mm_dry != 1 ]]; then mm_t4_bin=$keep; fi # a dry run builds in its scratch folder
field() { /usr/bin/sed -n "s/.* $1=\([^ ]*\).*/\1/p" <<< "$2"; }
kick() {
    local before
    before=$(/usr/bin/grep -c '^at=' "$log" || true)
    printf 'phase=%s\n' "$1" >> "$log"
    /bin/launchctl kickstart "gui/$mm_uid/$label" || mm_stop "kickstart of $label failed"
    mm_wait_for "$log" '^at=' 30 $((before + 1))
}
case $mm_mode in
    install)
        mm_t4_see background "macOS may show a notice that a background item was added (\"$label\"): expected; it stays until 'remove'."
        mm_t4_see sleep "you put the Mac to sleep (Apple menu › Sleep), wake it, unlock it, and press Return here."
        mm_t4_see clock "you open System Settings › General › Date & Time, turn automatic time off, move the time by an hour, turn automatic back on (it may ask for your password: that is System Settings', typed there), and press Return here."
        mm_t4_goahead
        mm_t4_build idfacts
        if [[ $mm_dry == 1 ]]; then
            mm_say "(dry run: would write $plist: RunAtLoad, program $keep/idfacts agent, output appended to $log)"
            mm_say "(dry run: would load it (launchctl bootstrap gui/$mm_uid), then start it again after: a job restart, a sleep, a clock change)"
            mm_t4_end DRY-RUN "whether the boot session and the asid hold through a job restart, a sleep and a clock change"
            exit 0
        fi
        [[ -e $plist ]] && mm_stop "$plist is there already: run 'remove' first"
        /bin/mkdir -p "$keep" "$HOME/Library/LaunchAgents"
        mm_new_label t4-identity-check # a throwaway write of the shape, checked by plutil, then the real file below
        mm_write_plist "$keep/idfacts" agent
        /usr/bin/sed -e "s#<string>$mm_label</string>#<string>$label</string>#" -e 's#<key>RunAtLoad</key><false/>#<key>RunAtLoad</key><true/>#' \
            -e "s#$mm_out/$mm_label.out#$log#" -e "s#$mm_out/$mm_label.err#$keep/identity.err#" "$mm_plist" > "$plist"
        /usr/bin/plutil -lint "$plist" > /dev/null || mm_stop "$plist doesn't parse"
        printf 'phase=install\n' >> "$log"
        before=$(/usr/bin/grep -c '^at=' "$log" || true)
        /bin/launchctl bootstrap "gui/$mm_uid" "$plist" || mm_stop "launchctl bootstrap refused $label"
        mm_wait_for "$log" '^at=' 30 $((before + 1))
        kick job-restart
        mm_t4_next "Now: Apple menu › Sleep; wake the Mac and unlock it; then press Return"
        kick after-sleep
        mm_t4_next "Now: Date & Time: automatic off, move the time an hour, automatic back on; then press Return"
        kick after-clock
        printf 'phase=installed: the next line is the next login'"'"'s\n' >> "$log"
        lines=$(/usr/bin/awk '$0 == "phase=install" { n = 0 } /^at=/ { l[++n] = $0 } END { for (i = 1; i <= n; i++) print l[i] }' "$log")
        uuids=$(while read -r l; do field bootsessionuuid "$l"; done <<< "$lines" | /usr/bin/sort -u | /usr/bin/wc -l | /usr/bin/tr -d ' ')
        asids=$(while read -r l; do field asid "$l"; done <<< "$lines" | /usr/bin/sort -u | /usr/bin/wc -l | /usr/bin/tr -d ' ')
        boots=$(while read -r l; do field boottime "$l"; done <<< "$lines" | /usr/bin/sort -u | /usr/bin/tr '\n' ',')
        last=$(/usr/bin/tail -1 <<< "$lines")
        status=FAIL
        if [[ $uuids == 1 && $asids == 1 && $(field utmpx_owner "$last") == 0 && $(field console_login "$last") != -1 ]]; then status=PASS; fi
        mm_t4_end "$status" "part A (job restart, sleep, clock): boot sessions seen $uuids, asids seen $asids, utmpx owner $(field utmpx_owner "$last"), console login $(field console_login "$last"), boottime values $boots" "$log"
        ;;
    record)
        mm_t4_see nothing "nothing on screen: it reads the agent's lines from this login."
        mm_t4_goahead
        if [[ $mm_dry == 1 ]]; then mm_t4_end DRY-RUN "whether the asid changed at the re-login and the boot session at the restart"; exit 0; fi
        [[ -f $log ]] || mm_stop "no $log: run 'install' first"
        # This login's line (the agent's newest, written at the login after the last phase) against the one before it.
        prev=$(/usr/bin/grep '^at=' "$log" | /usr/bin/tail -2 | /usr/bin/head -1)
        now=$(/usr/bin/grep '^at=' "$log" | /usr/bin/tail -1)
        [[ $(/usr/bin/tail -1 "$log") == at=* ]] || mm_stop "no new line since the last phase: the agent didn't run at this login"
        printf 'phase=record\n' >> "$log"
        changed_uuid=no changed_asid=no
        [[ $(field bootsessionuuid "$now") != "$(field bootsessionuuid "$prev")" ]] && changed_uuid=yes
        [[ $(field asid "$now") != "$(field asid "$prev")" ]] && changed_asid=yes
        newer_login=no
        (( $(field console_login "$now") > $(field console_login "$prev") )) && newer_login=yes
        status=FAIL
        if [[ $changed_uuid == yes ]]; then what="after a restart"; [[ $newer_login == yes ]] && status=PASS
        else what="after a re-login"; [[ $changed_asid == yes && $newer_login == yes ]] && status=PASS; fi
        mm_t4_end "$status" "$what: boot session changed $changed_uuid, asid changed $changed_asid, console login newer $newer_login, boottime $(field boottime "$prev") -> $(field boottime "$now")" "$log"
        ;;
    remove)
        mm_t4_see nothing "nothing on screen: it boots the agent out and deletes $plist (only that file)."
        mm_t4_goahead
        if [[ $mm_dry == 1 ]]; then
            mm_say "(dry run: would run launchctl bootout gui/$mm_uid/$label, then delete $plist)"
            mm_t4_end DRY-RUN "nothing: it removes the agent"
            exit 0
        fi
        /bin/launchctl bootout "gui/$mm_uid/$label" > /dev/null 2>&1 || true
        [[ -f $plist ]] && /bin/rm -f "$plist"
        mm_t4_end RECORDED "removed (its lines stay in ${log#"$mm_root"/})" "$log"
        ;;
esac
