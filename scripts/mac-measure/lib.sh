# Sourced by each scripts/mac-measure/*.sh: the design's step 4 measurements that need the user at the Mac
# (docs/process/v2-mac-measurements.md says what each is for). Each script does one thing, says what will appear on
# screen before it happens, and fails closed: an unexpected state stops it, saying what it found.
#
# What these never do: load or touch dev.vibeswitcher.node, write ~/Library/LaunchAgents, ~/.vibeswitcher or the
# Keychain, start the user's node, or bind a port. A job they load has a label of their own
# (dev.vibeswitcher.measure.<what>.<pid>), a property list in their scratch folder, and is booted out when the script
# ends, Ctrl-C too. A job that asks LocalAuthentication is never booted out while its ask is open: the script waits for
# the dialog to end (Cancel, or its own 60 s limit) and leaves the job loaded, naming the bootout line, if it doesn't
# (nothing kills a process inside an authentication call). The one exception to the list above is node-record.sh: at
# the user's word, with the node stopped, it moves the node's trial record aside and back (~/.vibeswitcher/v2/node/lead
# to ~/vs-trial/record-aside). node-facts.sh, like the rest, only reads the node.
#
# Each real run saves its record in .build/mac-measure-records/<script>.txt of this checkout (git-ignored; the scratch
# folder is removed at the end), with a line of what the person saw, asked at the end; a run that stopped saves what it
# had as <script>.stopped.txt.
#
# --dry-run (every script takes it): builds the probes, writes and checks the property list, prints what the real run
# would do, and stops before anything appears on screen or is loaded. It is what an agent may run; the real run refuses
# an agent's session and wants a terminal.

set -euo pipefail

mm_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
# shellcheck source=../lib/scratch.sh
source "$mm_root/scripts/lib/scratch.sh"
scratch_tmpdir mac-measure
mm_bin=$tool_scratch/bin
mm_out=$tool_scratch/out
mkdir -m 700 "$mm_bin" "$mm_out"
mm_dry=0
mm_label=""
mm_plist=""
mm_loaded=0
mm_asks=0
mm_saved=0
mm_seen=""
mm_uid=$(/usr/bin/id -u)
mm_name=$(/usr/bin/basename "$0" .sh)
mm_records=$mm_root/.build/mac-measure-records

mm_say() { printf '%s\n' "$*"; }
mm_stop() {
    printf 'STOPPED: %s\n' "$*" >&2
    # A t4 script's one result line says it stopped, and why (mm_t4_result).
    if [[ -n ${mm_kla:-} ]]; then mm_t4_result STOPPED "$*"; fi
    exit 1
}

# The arguments every script takes: --dry-run, nothing else.
mm_arguments() {
    case "${1:-}" in
        "") ;;
        --dry-run) mm_dry=1 ;;
        *) mm_stop "unknown argument ${1}: the only one is --dry-run" ;;
    esac
}

# The real run is the user's: at a terminal (Terminal.app, or a shell card the app's host started, whose shell carries
# VIBESWITCHER_SESSION and a pty), never from an agent's own process (Claude Code's or Codex's commands: CLAUDECODE,
# CODEX_SANDBOX), which could otherwise put a dialog on the user's screen without them knowing why. The Return prompt
# (mm_go) is the person's.
mm_users_terminal() {
    [[ $mm_dry == 1 ]] && return 0
    [[ -n ${CLAUDECODE:-} || -n ${CODEX_SANDBOX:-} ]] \
        && mm_stop "this runs from an agent's process (CLAUDECODE or CODEX_SANDBOX is set): run it yourself in Terminal or a shell card, or use --dry-run"
    [[ -t 0 && -t 1 ]] || mm_stop "no terminal on stdin and stdout: run it in Terminal or a shell card (or --dry-run)"
    [[ $(/usr/bin/uname -s) == Darwin ]] || mm_stop "not a Mac"
    on_exit mm_finish
}

# On every real run's exit (a stop and Ctrl-C too): the job booted out (once no ask is open), and what the run had
# saved as <script>.stopped.txt when it ended before its record.
mm_finish() {
    trap '' INT
    mm_bootout
    if [[ $mm_saved == 1 ]]; then return 0; fi
    local had=() file
    for file in "$mm_out"/*; do
        if [[ -f $file ]]; then had+=("$file"); fi
    done
    if (( ${#had[@]} == 0 )); then return 0; fi
    /bin/mkdir -p "$mm_records"
    { echo "== $mm_name: STOPPED before its record; what it had"; mm_scrub "${had[@]}"; } > "$mm_records/$mm_name.stopped.txt"
    printf 'what this run had is saved in %s\n' "${mm_records#"$mm_root"/}/$mm_name.stopped.txt" >&2
}

# The files' lines with the account's name and home taken out.
mm_scrub() {
    /usr/bin/sed -e "s#$HOME#~#g" -e "s#$(/usr/bin/id -un)#<user>#g" "$@"
}

# For a measurement of Terminal.app itself (its chain through login): refuses anywhere else, a shell card included.
mm_terminal_app() {
    [[ $mm_dry == 1 ]] && return 0
    [[ ${TERM_PROGRAM:-} == Apple_Terminal && -z ${VIBESWITCHER_SESSION:-} ]] \
        || mm_stop "this measures Terminal.app's own chain: run it in a Terminal.app window (TERM_PROGRAM is '${TERM_PROGRAM:-}'; a shell card of the app's isn't Terminal.app)"
}

# Where "your own facts" were read: Terminal.app, a shell card of the app's, or another terminal.
mm_where() {
    if [[ -n ${VIBESWITCHER_SESSION:-} ]]; then echo "a shell session of the app's host (a shell card)"
    else echo "${TERM_PROGRAM:-an unknown terminal}"; fi
}

# Throws away whatever was typed at the terminal before a question (a Return pressed twice, or a password typed into
# Terminal by mistake while a dialog was up, Return or not): only what is typed after the question answers it, and no
# such keys reach a record. The terminal's input queue is flushed (tcflush); without python3, complete lines are read
# off and dropped.
mm_drain() {
    [[ -t 0 ]] || return 0
    if ! /usr/bin/python3 -I -c 'import sys, termios; termios.tcflush(sys.stdin.fileno(), termios.TCIFLUSH)' 2> /dev/null; then
        local dropped
        while IFS= read -r -t 1 dropped; do :; done
    fi
    return 0
}

# Return goes on; anything else (or end of input) stops, nothing done. Dry runs don't ask.
mm_go() {
    [[ $mm_dry == 1 ]] && { mm_say "(dry run: would ask \"$*\" and wait for Return)"; return 0; }
    local answer
    mm_drain
    printf '%s [Return goes on, anything else stops] ' "$*"
    IFS= read -r answer || mm_stop "no answer"
    [[ -z $answer ]] || mm_stop "stopped at your word"
}

# The probes, built from this checkout into the scratch folder: facts, detach (C), la (the node's own
# Sources/VibePlatform/Approval*.swift, unchanged). Ad hoc signed by the linker; nothing is installed.
mm_build() {
    local probes=$mm_root/scripts/mac-measure/probes
    for tool in /usr/bin/clang /usr/bin/swiftc /usr/bin/plutil /bin/launchctl /usr/bin/codesign; do
        [[ -x $tool ]] || mm_stop "$tool is missing"
    done
    /usr/bin/clang -O1 -Wall -o "$mm_bin/facts" "$probes/facts.c" || mm_stop "facts didn't build"
    /usr/bin/clang -O1 -Wall -o "$mm_bin/detach" "$probes/detach.c" || mm_stop "detach didn't build"
    if [[ ${1:-} == la ]]; then
        mm_asks=1
        /usr/bin/swiftc -O -parse-as-library -o "$mm_bin/la" "$probes/platform-stub.swift" \
            "$mm_root/Sources/VibePlatform/Approval.swift" "$mm_root/Sources/VibePlatform/Approval+Darwin.swift" \
            "$probes/la-main.swift" > "$mm_out/swiftc.log" 2>&1 || { cat "$mm_out/swiftc.log" >&2; mm_stop "la didn't build"; }
    fi
    mm_say "probes built in $mm_bin"
}

# A throwaway label for this run's job: never the node's, and not loaded already.
mm_new_label() {
    mm_label="dev.vibeswitcher.measure.$1.$$"
    [[ $mm_label == dev.vibeswitcher.node* ]] && mm_stop "refusing the node's label"
    if /bin/launchctl print "gui/$mm_uid/$mm_label" > /dev/null 2>&1; then
        mm_stop "gui/$mm_uid/$mm_label is loaded already: nothing done"
    fi
    return 0
}

# A LaunchAgent property list in the scratch folder (never ~/Library/LaunchAgents) for mm_label: the node's own shape
# (NodeAgent: ProcessType Interactive, LimitLoadToSessionType Aqua, KeepAlive false, RunAtLoad false), its program
# and arguments the given ones, stdout and stderr to the scratch folder, MEASURE_ASK=yes in its environment (a job
# inherits nothing from this shell, and `la ask` refuses without it). Checked with plutil.
mm_write_plist() {
    [[ -n $mm_label ]] || mm_stop "no label"
    mm_plist=$tool_scratch/$mm_label.plist
    local args="" arg
    for arg in "$@"; do args+="<string>$(printf '%s' "$arg" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g')</string>"; done
    cat > "$mm_plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$mm_label</string>
    <key>ProgramArguments</key><array>$args</array>
    <key>RunAtLoad</key><false/>
    <key>KeepAlive</key><false/>
    <key>ProcessType</key><string>Interactive</string>
    <key>LimitLoadToSessionType</key><string>Aqua</string>
    <key>EnvironmentVariables</key><dict><key>MEASURE_ASK</key><string>yes</string></dict>
    <key>StandardOutPath</key><string>$mm_out/$mm_label.out</string>
    <key>StandardErrorPath</key><string>$mm_out/$mm_label.err</string>
</dict>
</plist>
PLIST
    /usr/bin/plutil -lint "$mm_plist" > /dev/null || mm_stop "the property list doesn't parse: $mm_plist"
    case $mm_plist in "$HOME/Library/LaunchAgents/"*) mm_stop "the property list landed in ~/Library/LaunchAgents" ;; esac
    mm_say "property list: $mm_plist (plutil: OK)"
}

# Whether the job has a running process (`pid = ` one tab in, as AG-1 reads launchctl print).
# The print is taken whole first: `| grep -q` under pipefail could fail on launchctl's SIGPIPE and say "not running"
# while the job runs.
mm_job_running() {
    local printed
    printed=$(/bin/launchctl print "gui/$mm_uid/$mm_label" 2> /dev/null) || return 1
    /usr/bin/grep -qE '^	pid = [0-9]+' <<< "$printed"
}

mm_bootout() {
    [[ $mm_loaded == 1 ]] || return 0
    # A job that asks LocalAuthentication is booted out only once its process has ended: never while a dialog is open
    # (bootout would kill it inside the authentication call). The ask ends by itself within its limit (60 s at most,
    # then 5 s to take the dialog down); 80 s is past every script's. If it hasn't ended, the job is left loaded.
    if [[ $mm_asks == 1 ]] && mm_job_running; then
        mm_say "A dialog may still be open: Cancel it (or leave it: it ends by itself within 60 s). Waiting for it to end before the job is booted out."
        local waited=0
        while mm_job_running && (( waited < 160 )); do
            /bin/sleep 0.5
            waited=$((waited + 1))
        done
        if mm_job_running; then
            printf 'WARNING: gui/%s/%s still runs its ask after 80 s: left loaded, not killed. Once no dialog is on screen, run  launchctl bootout gui/%s/%s\n' "$mm_uid" "$mm_label" "$mm_uid" "$mm_label" >&2
            mm_loaded=0
            return 0
        fi
    fi
    /bin/launchctl bootout "gui/$mm_uid/$mm_label" > /dev/null 2>&1 || true
    if /bin/launchctl print "gui/$mm_uid/$mm_label" > /dev/null 2>&1; then
        printf 'WARNING: gui/%s/%s is still loaded: run  launchctl bootout gui/%s/%s\n' "$mm_uid" "$mm_label" "$mm_uid" "$mm_label" >&2
    else
        mm_say "booted out gui/$mm_uid/$mm_label"
    fi
    mm_loaded=0
}

# Loads the job into the login session (gui/<uid>) and starts it once. Dry runs stop here.
mm_bootstrap_and_start() {
    if [[ $mm_dry == 1 ]]; then
        mm_say "(dry run: would run  launchctl bootstrap gui/$mm_uid $mm_plist  then  launchctl kickstart gui/$mm_uid/$mm_label)"
        mm_say "dry run done: nothing was loaded or shown"
        exit 0
    fi
    # mm_finish (on exit, from mm_users_terminal) boots it out.
    /bin/launchctl bootstrap "gui/$mm_uid" "$mm_plist" || mm_stop "launchctl bootstrap refused the job"
    mm_loaded=1
    /bin/launchctl kickstart "gui/$mm_uid/$mm_label" || mm_stop "launchctl kickstart failed"
}

# Waits until FILE holds COUNT lines matching PATTERN (default 1), at most SECONDS (launchd appends a job's output, so a
# second start's lines follow the first's). Fails closed on the time, printing what the file holds.
mm_wait_for() {
    local file=$1 pattern=$2 seconds=$3 count=${4:-1} waited=0 seen
    while :; do
        seen=$(/usr/bin/grep -cE "$pattern" "$file" 2> /dev/null || true)
        (( ${seen:-0} >= count )) && break
        if (( waited >= seconds * 2 )); then
            [[ -f $file ]] && cat "$file"
            mm_stop "$count line(s) matching '$pattern' not in $file after ${seconds}s"
        fi
        /bin/sleep 0.5
        waited=$((waited + 1))
    done
    return 0
}

# mm_wait_for's form that returns 1 on the time instead of stopping (a measurement whose "nothing came" is a result).
mm_wait_soft() {
    local file=$1 pattern=$2 seconds=$3 waited=0
    until /usr/bin/grep -qE "$pattern" "$file" 2> /dev/null; do
        (( waited >= seconds * 2 )) && return 1
        /bin/sleep 0.5
        waited=$((waited + 1))
    done
    return 0
}

# The record: the script's results, with the account's name and home taken out, then (when the script set mm_seen, its
# question) one line of what the person saw, typed here. Saved as .build/mac-measure-records/<script>.txt of this
# checkout (a run again replaces it) and printed.
mm_record() {
    local file=$mm_out/record.txt seen=""
    { echo "== $mm_name ($(/bin/date '+%Y-%m-%d %H:%M'), run from: $(mm_where))"; mm_scrub "$@"; } > "$file"
    if [[ -n $mm_seen ]]; then
        mm_say ""
        mm_say "One line for the record (never a password): $mm_seen"
        mm_drain
        printf '> '
        IFS= read -r seen || seen=""
        printf 'seen: %s\n' "${seen:-(nothing typed)}" >> "$file"
    fi
    /bin/mkdir -p "$mm_records"
    /bin/cp "$file" "$mm_records/$mm_name.txt"
    /bin/rm -f "$mm_records/$mm_name.stopped.txt"
    mm_saved=1
    mm_say ""
    mm_say "---- the record (account name and home taken out) ----"
    cat "$file"
    mm_say "---- end of the record: saved in ${mm_records#"$mm_root"/}/$mm_name.txt ----"
}

# The facts of PID and of each of its ancestors up to launchd, as the voice rule would read them (Darwin ancestry:
# items 7 and 11). Reads only: proc_pidinfo, sysctl, csops.
mm_chain() {
    source "$mm_root/scripts/mac-measure/lib-chain.sh" "$mm_bin" "$1"
}

# A .command file that, run by Terminal, writes its own facts and its chain to OUT, then exits.
mm_write_command() {
    local file=$1 out=$2
    cat > "$file" <<COMMAND
#!/bin/bash
{ echo "== the escaped shell's own facts"; "$mm_bin/facts"; echo "== its chain"; } > "$out.tmp"
source "$mm_root/scripts/mac-measure/lib-chain.sh" "$mm_bin" \$\$ >> "$out.tmp" 2>&1
/bin/mv "$out.tmp" "$out"
exit 0
COMMAND
    /bin/chmod 700 "$file"
}

# ---- The Mac login's keyboard sitting: scripts/mac-measure/t4-*.sh (K-LA-8 to K-LA-21) ----
# docs/process/v2-mac-login-sitting.md chains them into one sitting. Beyond the rules above, each t4 script:
# - is named by its measurement (mm_kla) and prints exactly one line `RESULT K-LA-n: PASS|FAIL|RECORDED|STOPPED|DRY-RUN
#   …` however it ends, appended to the sitting's record (.build/mac-measure-records/t4-sitting.txt, or MM_SITTING);
# - refuses without a terminal, its dry run too (MM_DRY_TTY=1 stands in for one: the tests'), and without the typed
#   go-ahead `go` (a dry run reads it from stdin);
# - names every dialog, prompt, lock, sleep or logout (mm_t4_see) before the go-ahead, and raises a dialog only through
#   a step that names it (mm_t4_raise), refusing one not named;
# - calls the Keychain only through mm_kc: scratch keychain files in its own scratch folder (scripts/lib/
#   scratch-keychain.sh), Ctrl-C ignored first (mm_kc_guard), nothing timed out or killed, no access-list call.
# t4-identity.sh and t4-login.sh are the exceptions to "never write ~/Library/LaunchAgents": their agents must load at
# the next login, so each writes its own scratch-labelled plist there (install) and deletes only that file (remove).
# Tests only: MM_DRY_SKIP_BUILD=1 skips compiling the probes in a dry run; MM_TEST_NO_LIVE=1 refuses a real run even
# past the terminal check.

mm_kla=""
mm_result_done=0
mm_sitting=${MM_SITTING:-$mm_records/t4-sitting.txt}
mm_t4_seen=" "
mm_t4_go=0
mm_mode=""
mm_t4_args=""
mm_t4_labels=()
mm_t4_bin=$mm_bin
mm_t4_keep=$mm_root/.build/mac-measure-t4
mm_kc_files=()
mm_kc_homes=()
mm_kc_passwords=()
mm_kc_bg_pid=""

# The one result line, printed and appended to the sitting's record (a dry run's only when a test names the record).
mm_t4_result() {
    [[ $mm_result_done == 1 ]] && return 0
    mm_result_done=1
    local line="RESULT $mm_kla: $1${2:+ $2}"
    printf '%s\n' "$line"
    if [[ $mm_dry == 1 && -z ${MM_SITTING:-} ]]; then return 0; fi
    /bin/mkdir -p "$(/usr/bin/dirname "$mm_sitting")"
    printf '%s %s\n' "$(/bin/date '+%Y-%m-%d %H:%M:%S')" "$line" >> "$mm_sitting"
}

# mm_t4_begin K-LA-n [MODE…] -- "$@": the arguments (--dry-run; one MODE when the script has modes), then the terminal.
mm_t4_begin() {
    mm_kla=$1
    shift
    local modes=() arg
    while [[ $# -gt 0 && $1 != -- ]]; do modes+=("$1"); shift; done
    shift
    on_exit mm_t4_finish
    for arg in "$@"; do
        if [[ $arg == --dry-run ]]; then mm_dry=1
        elif [[ -z $mm_mode && " ${modes[*]-} " == *" $arg "* ]]; then mm_mode=$arg
        else mm_stop "unknown argument $arg (${modes[*]+${modes[*]}, }--dry-run)"; fi
    done
    if (( ${#modes[@]} > 0 )) && [[ -z $mm_mode ]]; then mm_stop "say which: ${modes[*]} (with --dry-run for a dry run)"; fi
    if [[ $mm_dry == 1 ]]; then
        [[ ${MM_DRY_TTY:-} == 1 || ( -t 0 && -t 1 ) ]] || mm_stop "no terminal on stdin and stdout: even a dry run is the user's, at one"
        mm_say "$mm_kla, $mm_name${mm_mode:+ $mm_mode}: a dry run (nothing is loaded, shown or called)"
    else
        mm_users_terminal
        [[ -z ${MM_TEST_NO_LIVE:-} ]] || mm_stop "a test's run (MM_TEST_NO_LIVE is set): never live"
        mm_say "$mm_kla, $mm_name${mm_mode:+ $mm_mode}"
    fi
    mm_say "scratch folder: $tool_scratch"
}

# On every exit: each job this run loaded booted out (an asking one only once its ask has ended, as mm_bootout), and
# the result line if none was printed yet.
mm_t4_finish() {
    mm_t4_bootout_all
    [[ $mm_result_done == 1 ]] || mm_t4_result STOPPED "ended before its result (an error, or the terminal closed)"
}

# Each job in mm_t4_labels ("LABEL ASKS") booted out as mm_bootout does: an asking one only once its ask has ended.
mm_t4_bootout_all() {
    local entry
    for entry in ${mm_t4_labels[@]+"${mm_t4_labels[@]}"}; do
        mm_label=${entry% *}
        mm_asks=${entry##* }
        mm_loaded=1
        mm_bootout
    done
    mm_t4_labels=()
}

# YOU WILL SEE [ID]: what the user will see or be asked to do, said before the go-ahead.
mm_t4_see() {
    local id=$1
    shift
    mm_t4_seen+="$id "
    mm_say "YOU WILL SEE [$id]: $*"
}

# The typed go-ahead: `go` and Return; anything else stops, nothing done.
mm_t4_goahead() {
    local answer=""
    mm_say ""
    [[ $mm_dry == 1 ]] || mm_drain
    printf 'Type go and Return to start (anything else stops, nothing done): '
    IFS= read -r answer || answer=""
    if [[ $mm_dry == 1 ]]; then printf '%s\n' "$answer"; fi
    [[ $answer == go ]] || mm_stop "no go-ahead (typed '$answer'): nothing done"
    mm_t4_go=1
    mm_say "GO-AHEAD given"
}

# A step that raises the dialog ID: refused unless ID was named first and the go-ahead given.
mm_t4_raise() {
    local id=$1
    shift
    [[ $mm_t4_seen == *" $id "* ]] || mm_stop "[$id] would be raised but was never named first"
    [[ $mm_t4_go == 1 ]] || mm_stop "[$id] would be raised before the go-ahead"
    mm_say "RAISES [$id]: $*"
}

# Return goes on (a dry run says what it would wait for).
mm_t4_next() {
    if [[ $mm_dry == 1 ]]; then mm_say "(dry run: here it waits for Return: $*)"; return 0; fi
    mm_go "$*"
}

# mm_t4_question VAR TEXT: one typed line into VAR (never a password), kept for the record. A dry run puts no question.
mm_t4_question() {
    local __var=$1 __answer=""
    shift
    if [[ $mm_dry == 1 ]]; then
        mm_say "(dry run: the question here: $*)"
    else
        mm_drain
        mm_say "$* (never a password)"
        printf '> '
        IFS= read -r __answer || __answer=""
    fi
    printf -v "$__var" '%s' "$__answer"
    printf '%s => %s\n' "$*" "${__answer:-(nothing typed)}" >> "$mm_out/answers.txt"
}

# mm_t4_build WHAT…: the probes into $mm_t4_bin, from this checkout: la (the node's own Approval code, as la-agent.sh),
# lookalike (the same, built again as another program, both named `vibeswitcher`), kc (the keychain probe, as programs
# A and B), lockwatch, idfacts, bport. A test's dry run (MM_DRY_SKIP_BUILD=1) only checks the sources are there.
mm_t4_build() {
    local probes=$mm_root/scripts/mac-measure/probes what
    local la_sources=("$probes/platform-stub.swift" "$mm_root/Sources/VibePlatform/Approval.swift"
        "$mm_root/Sources/VibePlatform/Approval+Darwin.swift" "$probes/la-main.swift")
    if [[ $mm_dry == 1 && ${MM_DRY_SKIP_BUILD:-} == 1 ]]; then
        for what in "${la_sources[@]}" "$probes"/t4-kc.swift "$probes"/t4-lockwatch.swift "$probes"/t4-idfacts.c "$probes"/t4-bport.c; do
            [[ -f $what ]] || mm_stop "$what is missing"
        done
        mm_say "(dry run: the probes aren't built: MM_DRY_SKIP_BUILD) $*"
        return 0
    fi
    /bin/mkdir -p "$mm_t4_bin/look" "$mm_t4_bin/words"
    for what in "$@"; do
        case $what in
            la) /usr/bin/swiftc -O -parse-as-library -o "$mm_t4_bin/words/vibeswitcher" "${la_sources[@]}" > "$mm_out/swiftc.log" 2>&1 ;;
            lookalike) /usr/bin/swiftc -O -parse-as-library -module-name Lookalike -D LOOKALIKE -o "$mm_t4_bin/look/vibeswitcher" "${la_sources[@]}" > "$mm_out/swiftc.log" 2>&1 ;;
            kc) /usr/bin/swiftc -O -o "$mm_t4_bin/kc-a" "$probes/t4-kc.swift" > "$mm_out/swiftc.log" 2>&1 \
                && /usr/bin/swiftc -O -module-name ProgramB -D PROGRAM_B -o "$mm_t4_bin/kc-b" "$probes/t4-kc.swift" > "$mm_out/swiftc.log" 2>&1 ;;
            lockwatch) /usr/bin/swiftc -O -o "$mm_t4_bin/lockwatch" "$probes/t4-lockwatch.swift" > "$mm_out/swiftc.log" 2>&1 ;;
            idfacts) /usr/bin/clang -O1 -Wall -o "$mm_t4_bin/idfacts" "$probes/t4-idfacts.c" > "$mm_out/swiftc.log" 2>&1 ;;
            bport) /usr/bin/clang -O1 -Wall -o "$mm_t4_bin/bport" "$probes/t4-bport.c" -lbsm > "$mm_out/swiftc.log" 2>&1 ;;
            *) mm_stop "no probe $what" ;;
        esac || { cat "$mm_out/swiftc.log" >&2; mm_stop "$what didn't build"; }
    done
    mm_say "probes built in $mm_t4_bin: $*"
}

# mm_t4_job NAME ASKS PROGRAM ARGS…: a throwaway job (mm_new_label, mm_write_plist: in the scratch folder) loaded into
# gui/<uid> and started; ASKS 1 when it puts a dialog up (then only through mm_t4_ask_job). A dry run says what it would
# load, with its program and arguments.
mm_t4_job() {
    local name=$1 asks=$2
    shift 2
    mm_new_label "$name"
    mm_write_plist "$@"
    mm_t4_args="$*"
    if [[ $mm_dry == 1 ]]; then
        mm_say "(dry run: would load $mm_label into gui/$mm_uid and start it: $mm_t4_args)"
        return 0
    fi
    /bin/launchctl bootstrap "gui/$mm_uid" "$mm_plist" || mm_stop "launchctl bootstrap refused $mm_label"
    mm_t4_labels+=("$mm_label $asks")
    /bin/launchctl kickstart "gui/$mm_uid/$mm_label" || mm_stop "launchctl kickstart of $mm_label failed"
}

# mm_t4_ask_job ID NAME PROGRAM REASON [TIMEOUT]: a job that asks LocalAuthentication once with REASON, raising ID.
mm_t4_ask_job() {
    local id=$1 name=$2 program=$3 reason=$4 timeout=${5:-60}
    mm_t4_raise "$id" "a job runs $program, which puts LocalAuthentication's dialog up with: $reason"
    mm_t4_job "$name" 1 "$program" ask "$reason" "$timeout"
}

# The job's outcome line (la prints `outcome=` last), within SECONDS; a dry run goes on.
mm_t4_outcome() {
    local file=$1 seconds=${2:-90} count=${3:-1}
    if [[ $mm_dry == 1 ]]; then mm_say "(dry run: here it waits for the dialog's outcome, at most ${seconds}s)"; return 0; fi
    mm_wait_for "$file" '^outcome=' "$seconds" "$count"
}

# The proposed login words (the design's "The dialog's words"): the console login's time, this checkout's build.
mm_t4_login_words() {
    local at build
    at=$(/usr/bin/who | /usr/bin/awk '$2 == "console" { print $5; exit }')
    build=$(/usr/bin/git -C "$mm_root" rev-parse --short=7 HEAD 2> /dev/null || echo 0000000)
    printf "open your VibeSwitcher node's record: you logged in at %s (build %s)" "${at:-$(/bin/date +%H:%M)}" "$build"
}

# The end of a run: the record (its files, the answers typed) saved and printed as mm_record does, then the result line;
# status 1 on a FAIL of K-LA-13 or K-LA-17. A dry run prints DRY-RUN as its result and saves no record.
mm_t4_end() {
    local status=$1 detail=$2
    shift 2
    if [[ $mm_dry == 1 ]]; then
        if [[ $status == DRY-RUN ]]; then mm_t4_result DRY-RUN "nothing shown or called; a real run decides: $detail"
        else mm_t4_result DRY-RUN "nothing shown or called"; fi
        return 0
    fi
    local files=() file
    for file in "$@" "$mm_out/answers.txt"; do [[ -f $file ]] && files+=("$file"); done
    printf 'RESULT %s: %s %s\n' "$mm_kla" "$status" "$detail" > "$mm_out/result.txt"
    mm_seen=""
    mm_record "$mm_out/result.txt" ${files[@]+"${files[@]}"}
    mm_t4_result "$status" "$detail"
    # A FAIL of K-LA-13 or K-LA-17 ends the script with status 1, so the sitting's chained paste (&&) stops there: the
    # build stops and the question goes back to the user (F4). Every other FAIL is a branch the design already answers,
    # recorded, and the paste goes on.
    [[ $status != FAIL || ($mm_kla != K-LA-13 && $mm_kla != K-LA-17) ]]
}

# Keychain. Ctrl-C (and ^\ and ^Z) ignored from here on, by this shell and so by every process it starts: nothing in a
# keychain call is ever interrupted, timed out or killed (a probe killed mid-call crashed securityd on 2026-11-26).
mm_kc_guard() {
    trap '' INT QUIT TSTP HUP
    mm_say "Ctrl-C is ignored from here on: no keychain call is interrupted, timed out or killed. Each ends by itself."
}

# mm_kc_setup N: N scratch keychains, each by scratch_keychain in its own folder of the scratch folder (never to lock, a
# scratch HOME of its own, deleted on exit), in mm_kc_files; a dry run only names them.
mm_kc_setup() {
    # shellcheck source=../lib/scratch-keychain.sh
    source "$mm_root/scripts/lib/scratch-keychain.sh"
    mm_kc_guard
    on_exit mm_kc_delete_all
    local i dir
    for ((i = 0; i < $1; i++)); do
        dir=$tool_scratch/kc$i
        /bin/mkdir -m 700 "$dir"
        if [[ $mm_dry == 1 ]]; then
            mm_kc_files+=("$dir/vs-scratch.keychain-db")
            mm_kc_homes+=("$dir/vs-keychain-home")
            mm_kc_passwords+=("")
            mm_say "(dry run: would make the scratch keychain $dir/vs-scratch.keychain-db, unlocked, never to lock)"
            continue
        fi
        # The helper keeps one keychain at a time: each made is kept here, and deleted on exit by mm_kc_delete_all.
        scratch_keychain=""
        scratch_keychain "$dir" || mm_stop "couldn't make a scratch keychain in $dir"
        mm_kc_files+=("$scratch_keychain")
        mm_kc_homes+=("$scratch_keychain_home")
        mm_kc_passwords+=("$scratch_keychain_password")
    done
}

# Makes keychain I the helper's current one (keychain_call names it).
mm_kc_use() {
    scratch_keychain=${mm_kc_files[$1]}
    scratch_keychain_home=${mm_kc_homes[$1]}
    scratch_keychain_password=${mm_kc_passwords[$1]}
}

mm_kc_delete_all() {
    local i
    # A keychain call still running in the background (t4-two's prompt) ends first: never deleted under it, never killed.
    if [[ -n $mm_kc_bg_pid ]] && /bin/kill -0 "$mm_kc_bg_pid" 2> /dev/null; then
        mm_say "A Keychain prompt may still be up: click Deny. Waiting for it to end (it is never killed)."
        wait "$mm_kc_bg_pid" || true
    fi
    for i in "${!mm_kc_files[@]}"; do
        [[ $mm_dry == 1 ]] && continue
        mm_kc_use "$i"
        scratch_keychain_delete
    done
    scratch_keychain=""
}

# mm_kc A|B ARGS…: the keychain probe (program A or B), stdin closed, never timed out. Every keychain it names must be
# one of this run's (refused before it runs otherwise). Its lines are printed and kept (kc.txt); the last one, its
# result (`status=…`), in kc-last.txt. MM_KC_HOME=I runs it on scratch keychain I's HOME (the search-list read).
mm_kc() {
    local program=$1 arg env=()
    shift
    for arg in "$@"; do
        case $arg in
            *keychain*) [[ " ${mm_kc_files[*]} " == *" $arg "* ]] || mm_stop "kc: $arg isn't one of this run's scratch keychains" ;;
        esac
    done
    if [[ -n ${MM_KC_HOME:-} ]]; then
        env=("HOME=${mm_kc_homes[$MM_KC_HOME]}" "CFFIXED_USER_HOME=${mm_kc_homes[$MM_KC_HOME]}")
    fi
    # MM_KC_ASK=1: `ask`, the one read with the UI allowed (K-LA-14's and K-LA-18's prompt), which the probe refuses
    # without MEASURE_ASK=yes; only after mm_t4_raise named its prompt.
    if [[ -n ${MM_KC_ASK:-} ]]; then env+=(MEASURE_ASK=yes); fi
    if [[ $mm_dry == 1 ]]; then
        mm_say "(dry run: would run ${env[*]+${env[*]} }kc $program $*)"
        echo "status=dry" > "$mm_out/kc-last.txt"
        return 0
    fi
    printf '== kc %s %s\n' "$program" "$*" >> "$mm_out/kc.txt"
    /usr/bin/env ${env[@]+"${env[@]}"} "$mm_t4_bin/kc-$(echo "$program" | /usr/bin/tr AB ab)" "$@" < /dev/null > "$mm_out/kc-run.txt" 2>&1 || true
    /bin/cat "$mm_out/kc-run.txt" | /usr/bin/tee -a "$mm_out/kc.txt"
    # The probe's lines are `kc-A: status=…` (or kc-B): the last one's result, the prefix taken off.
    /usr/bin/sed -n 's/^kc-[AB]: \(status=.*\)/\1/p' "$mm_out/kc-run.txt" | /usr/bin/tail -1 > "$mm_out/kc-last.txt"
    [[ -s $mm_out/kc-last.txt ]] || echo "status=none" > "$mm_out/kc-last.txt"
}

# The last kc call's status (errSecSuccess 0, errSecItemNotFound -25300, errSecInteractionNotAllowed -25308, …), or
# "dry" in a dry run.
mm_kc_status() { /usr/bin/sed -n 's/^status=\([^ ]*\).*/\1/p' "$mm_out/kc-last.txt"; }
# The value the last kc call read (`value=`), or nothing.
mm_kc_value() { /usr/bin/sed -n 's/.* value=\([^ ]*\).*/\1/p' "$mm_out/kc-last.txt"; }
