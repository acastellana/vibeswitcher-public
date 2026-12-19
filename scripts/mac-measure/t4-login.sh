#!/bin/bash
# K-LA-9 (at a real login) and K-LA-10 (after a Mac restart, the FileVault unlock being the login): the design's shape
# with scratch labels. Two scratch LaunchAgents, their plists the two files this writes in ~/Library/LaunchAgents:
# dev.vibeswitcher.measure.t4-host (RunAtLoad: the host's stand-in) kickstarts dev.vibeswitcher.measure.t4-ask (no
# RunAtLoad: the unlock job's stand-in), retrying every 2 s up to 15 times; the ask job asks LocalAuthentication at once
# with the login words. Both log to one file in this checkout's .build.
# Decides: whether a second LaunchAgent kickstarted at login is the shape at all (T4a), the grant's 30 s and the login
# window (U4: five minutes by default, set from the measured times plus margin), and whether the ask must wait for
# availability().
#
# Run in Terminal:  bash scripts/mac-measure/t4-login.sh install   (writes the two plists; nothing runs until you log in)
#                   bash scripts/mac-measure/t4-login.sh record    (after the log out and in: K-LA-9; after the restart:
#                                                                   K-LA-10, told apart by the boot session)
#                   bash scripts/mac-measure/t4-login.sh remove    (boots both out, deletes their two plists)
#                   any of them with --dry-run: says what it would do, writes and shows nothing
# You see: at your next login (and after the restart) a system dialog by itself within seconds of the desktop: touch
# Touch ID. Then run `record`.
# Result: PASS when the kickstart succeeded, the dialog was approved, login-to-stand-in and kickstart-to-ask were each
# under the grant's 30 s, and you say it came frontmost; FAIL otherwise; the times are in the line.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-9 install record remove -- "$@"
host_label=dev.vibeswitcher.measure.t4-host
ask_label=dev.vibeswitcher.measure.t4-ask
agents=$HOME/Library/LaunchAgents
keep=$mm_t4_keep/login
log=$keep/login.log
if [[ $mm_dry != 1 ]]; then mm_t4_bin=$keep; fi # a dry run builds in its scratch folder
field() { /usr/bin/sed -n "s/.* $1=\([^ ]*\).*/\1/p" <<< " $2"; }
# PLIST LABEL RUNATLOAD PROGRAM ARGS…: the lib's job shape (mm_write_plist, checked), relabelled, its output to $log.
agent_plist() {
    local file=$1 label=$2 load=$3
    shift 3
    mm_new_label "t4-login-check"
    mm_write_plist "$@"
    /usr/bin/sed -e "s#<string>$mm_label</string>#<string>$label</string>#" -e "s#<key>RunAtLoad</key><false/>#<key>RunAtLoad</key><$load/>#" \
        -e "s#$mm_out/$mm_label.out#$log#" -e "s#$mm_out/$mm_label.err#$log#" "$mm_plist" > "$file"
    /usr/bin/plutil -lint "$file" > /dev/null || mm_stop "$file doesn't parse"
}
case $mm_mode in
    install)
        mm_t4_see background "macOS may show a notice that background items were added ($host_label, $ask_label): expected; they stay until 'remove'."
        mm_t4_see logout "you'll log out and in (Apple menu › Log Out), and later restart (Apple menu › Restart): after each, a system dialog '… is trying to open your VibeSwitcher node's record: you logged in at …' comes by itself: touch Touch ID; then run 'record'. Nothing shows now."
        mm_t4_goahead
        mm_t4_build la idfacts
        if [[ $mm_dry == 1 ]]; then
            mm_say "(dry run: would write $agents/$host_label.plist (RunAtLoad: $keep/host.sh) and $agents/$ask_label.plist (no RunAtLoad: $keep/ask.sh), logging to $log; nothing loaded now)"
            mm_t4_end DRY-RUN "at the next login: the kickstart, the times, the dialog frontmost and approved"
            exit 0
        fi
        for label in "$host_label" "$ask_label"; do
            if [[ -e $agents/$label.plist ]]; then mm_stop "$agents/$label.plist is there already: run 'remove' first"; fi
        done
        /bin/mkdir -p "$keep" "$agents"
        words=$(mm_t4_login_words)
        build=${words##*(build }
        build=${build%)}
        printf '%s\n' '#!/bin/bash' \
            "# K-LA-9/10's host stand-in: its identity line at login, then the ask job kickstarted, every 2 s up to 15 times." \
            "\"$keep/idfacts\" host" \
            'for try in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do' \
            '    now=$(/bin/date +%s)' \
            "    if /bin/launchctl kickstart \"gui/\$(/usr/bin/id -u)/$ask_label\"; then echo \"kickstart try=\$try at=\$now status=0\"; exit 0; fi" \
            '    echo "kickstart try=$try at=$now status=failed"' \
            '    /bin/sleep 2' \
            'done' > "$keep/host.sh"
        printf '%s\n' '#!/bin/bash' \
            "# K-LA-9/10's unlock-job stand-in: asks at once with the login words." \
            "at=\$(/usr/bin/who | /usr/bin/awk '\$2 == \"console\" { print \$5; exit }')" \
            'echo "ask start at=$(/bin/date +%s)"' \
            "exec \"$keep/words/vibeswitcher\" ask \"open your VibeSwitcher node's record: you logged in at \$at (build $build)\" 60" > "$keep/ask.sh"
        /bin/chmod 700 "$keep/host.sh" "$keep/ask.sh"
        agent_plist "$agents/$host_label.plist" "$host_label" true /bin/bash "$keep/host.sh"
        agent_plist "$agents/$ask_label.plist" "$ask_label" false /bin/bash "$keep/ask.sh"
        "$keep/idfacts" install > "$keep/install.txt"
        printf 'phase=installed: the next lines are the next login'"'"'s\n' >> "$log"
        mm_t4_end RECORDED "installed; log out and in, then 'record'" "$keep/install.txt"
        ;;
    record)
        mm_t4_see nothing "nothing on screen: it reads the two agents' lines from this login, then one question."
        mm_t4_goahead
        if [[ $mm_dry == 1 ]]; then mm_t4_end DRY-RUN "the kickstart, the times, the dialog frontmost and approved"; exit 0; fi
        [[ -f $log && -f $keep/install.txt ]] || mm_stop "no $log: run 'install' first"
        lines=$(/usr/bin/awk '/^phase=/ { n = 0; next } { l[++n] = $0 } END { for (i = 1; i <= n; i++) print l[i] }' "$log")
        host=$(/usr/bin/grep -E '^at=.* tag=host ' <<< "$lines" | /usr/bin/tail -1 || true)
        [[ -n $host ]] || mm_stop "no stand-in line since the last phase: the host agent didn't run at this login"
        if [[ $(field bootsessionuuid "$host") != "$(field bootsessionuuid "$(cat "$keep/install.txt")")" ]]; then mm_kla=K-LA-10; fi
        kicked=$(/usr/bin/grep -E '^kickstart .* status=0' <<< "$lines" | /usr/bin/tail -1 || true)
        asked=$(/usr/bin/grep -E '^ask start at=' <<< "$lines" | /usr/bin/tail -1 || true)
        outcome=$(/usr/bin/grep -E '^outcome=' <<< "$lines" | /usr/bin/tail -1 || true)
        login_to_host=$(($(field at "$host") - $(field console_login "$host")))
        kick_to_ask=none
        if [[ -n $kicked && -n $asked ]]; then kick_to_ask=$(($(field at "$asked") - $(field at "$kicked"))); fi
        mm_t4_question front "Did the dialog come by itself, frontmost, and did Touch ID approve it? (yes/no, and what you saw)"
        status=FAIL
        if [[ -n $kicked && $outcome == outcome=approved* && $kick_to_ask != none && $login_to_host -lt 30 && $kick_to_ask -lt 30 && $front == [yY]* ]]; then
            status=PASS
        fi
        printf 'phase=record %s\n' "$mm_kla" >> "$log"
        mm_t4_end "$status" "console login to the stand-in ${login_to_host}s; kickstart try $(field try "$kicked"), kickstart to the ask ${kick_to_ask}s; ${outcome:-no outcome}; frontmost: ${front:-?}" "$log"
        ;;
    remove)
        mm_t4_see nothing "nothing on screen: it boots both agents out (the ask job only once no dialog of it is open) and deletes their two plists (only those files)."
        mm_t4_goahead
        if [[ $mm_dry == 1 ]]; then
            mm_say "(dry run: would run launchctl bootout gui/$mm_uid/$host_label and gui/$mm_uid/$ask_label, then delete $agents/$host_label.plist and $agents/$ask_label.plist)"
            mm_t4_end DRY-RUN "nothing: it removes the agents"
            exit 0
        fi
        # Each booted out (the ask job only once its ask has ended), then their plists deleted.
        mm_t4_labels+=("$host_label 0" "$ask_label 1")
        mm_t4_bootout_all
        for label in "$host_label" "$ask_label"; do
            if [[ -f $agents/$label.plist ]]; then /bin/rm -f "$agents/$label.plist"; fi
        done
        mm_t4_end RECORDED "removed (their lines stay in ${log#"$mm_root"/})" "$log"
        ;;
esac
