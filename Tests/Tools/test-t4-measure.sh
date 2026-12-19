#!/bin/bash
# The Mac login sitting's measurement scripts (scripts/mac-measure/t4-*.sh), run in their dry-run mode only, on a
# scratch HOME with an empty environment: nothing here loads a job, raises a dialog or calls the Keychain
# (MacLoginMeasureScriptTests runs each case).
#
#   test-t4-measure.sh CASE ROOT FOLDER
#     syntax    bash -n on every t4 script, and the thirteen are there
#     notty     a dry run with no terminal (and no stand-in for one) stops before anything, saying so
#     live      a real run (no --dry-run) with no terminal, or from an agent's process, stops before anything
#     nogo      a dry run whose go-ahead isn't the typed `go` stops before anything it would do
#     go        a dry run given `go`: every dialog (and lock, sleep, logout) named before the step that raises it, each
#               ask only through that step, exactly one RESULT line printed and written to the sitting's record, the
#               scratch HOME left empty
#     keychain  the Keychain ones name only scratch keychain files, ignore Ctrl-C before a keychain call; no t4 file
#               kills, times out, or changes an access list; the probe's every query comes from one place
#     searchlist  t4-searchlist stops before setting anything when the scratch HOME's list names a non-scratch file
#     parse     a real run's mm_kc reads the probe's result lines (a stand-in kc that only prints: no keychain)
#     build     the probes compile (a dry run that builds)
set -uo pipefail
case_name=$1 root=$2 folder=$3
measure=$root/scripts/mac-measure
failed=0
fail() { printf 'FAIL: %s\n' "$*"; failed=1; }

scripts=(t4-words t4-escape t4-route t4-two t4-locked t4-unlock t4-identity t4-login t4-keychain t4-allow t4-searchlist
    t4-bootstrap t4-cas)
keychain_scripts=(t4-two t4-keychain t4-allow t4-searchlist t4-cas)
# Each run: a script and its mode (install/record/remove for the two that span a logout and a restart).
runs() {
    local name
    for name in "${scripts[@]}"; do
        case $name in
            t4-identity | t4-login) printf '%s %s\n' "$name" install "$name" record "$name" remove ;;
            *) printf '%s\n' "$name" ;;
        esac
    done
}

# dry NAME MODE OUTPUT [ENV…]: the script's dry run on a scratch HOME, stdin from $input; its status.
dry() {
    local name=$1 mode=$2 out=$3
    shift 3
    local home=$folder/home-$name-${mode:-none}
    mkdir -p "$home"
    local args=()
    [[ -n $mode ]] && args+=("$mode")
    args+=(--dry-run)
    /usr/bin/env -i PATH=/usr/bin:/bin:/usr/sbin:/sbin HOME="$home" MM_SITTING="$folder/sitting-$name-${mode:-none}.txt" \
        "$@" /bin/bash "$measure/$name.sh" "${args[@]}" < "$input" > "$out" 2>&1
}

result_lines() { /usr/bin/grep -cE '^RESULT K-LA-[0-9]+: ' "$1"; }

case $case_name in
    syntax)
        for name in "${scripts[@]}"; do
            [[ -f $measure/$name.sh ]] || { fail "$name.sh is missing"; continue; }
            /bin/bash -n "$measure/$name.sh" || fail "$name.sh: bash -n"
        done
        /bin/bash -n "$measure/lib.sh" || fail "lib.sh: bash -n"
        ;;
    notty)
        input=/dev/null
        while read -r name mode; do
            out=$folder/notty-$name-${mode:-none}.txt
            dry "$name" "${mode:-}" "$out" MM_DRY_SKIP_BUILD=1 && fail "$name $mode: ran with no terminal"
            /usr/bin/grep -q '^STOPPED: no terminal' "$out" || fail "$name $mode: no 'no terminal' stop: $(cat "$out")"
            /usr/bin/grep -qE 'YOU WILL SEE|GO-AHEAD|RAISES|dry run: would' "$out" && fail "$name $mode: went on with no terminal: $(cat "$out")"
            [[ $(result_lines "$out") == 1 ]] || fail "$name $mode: not one RESULT line: $(cat "$out")"
        done < <(runs)
        ;;
    live)
        input=/dev/null
        while read -r name mode; do
            out=$folder/live-$name-${mode:-none}.txt
            home=$folder/live-home
            mkdir -p "$home"
            args=()
            [[ -n ${mode:-} ]] && args+=("$mode")
            # A real run: refused for want of a terminal; MM_TEST_NO_LIVE refuses it after that check too, so a broken
            # check still can't go live here.
            /usr/bin/env -i PATH=/usr/bin:/bin HOME="$home" MM_TEST_NO_LIVE=1 MM_SITTING="$folder/live-sitting.txt" \
                /bin/bash "$measure/$name.sh" ${args[@]+"${args[@]}"} < /dev/null > "$out" 2>&1 && fail "$name $mode: a real run went on"
            /usr/bin/grep -q '^STOPPED: no terminal' "$out" || fail "$name $mode: real run, no 'no terminal' stop: $(cat "$out")"
            /usr/bin/env -i PATH=/usr/bin:/bin HOME="$home" CLAUDECODE=1 MM_TEST_NO_LIVE=1 MM_SITTING="$folder/live-sitting.txt" \
                /bin/bash "$measure/$name.sh" ${args[@]+"${args[@]}"} < /dev/null > "$out" 2>&1 && fail "$name $mode: an agent's real run went on"
            /usr/bin/grep -q "^STOPPED: this runs from an agent's process" "$out" || fail "$name $mode: agent's run not refused: $(cat "$out")"
            /usr/bin/grep -qE 'probes built|YOU WILL SEE|RAISES|would' "$out" && fail "$name $mode: did something: $(cat "$out")"
            [[ -z $(ls -A "$home") ]] || fail "$name $mode: wrote into HOME: $(ls -A "$home")"
        done < <(runs)
        ;;
    nogo)
        input=$folder/nogo.txt
        printf 'no\n' > "$input"
        while read -r name mode; do
            out=$folder/nogo-$name-${mode:-none}.txt
            dry "$name" "${mode:-}" "$out" MM_DRY_SKIP_BUILD=1 MM_DRY_TTY=1 && fail "$name $mode: went on without 'go'"
            /usr/bin/grep -q '^STOPPED: no go-ahead' "$out" || fail "$name $mode: no go-ahead stop: $(cat "$out")"
            /usr/bin/grep -qE 'RAISES|dry run: would' "$out" && fail "$name $mode: acted before the go-ahead: $(cat "$out")"
            [[ $(result_lines "$out") == 1 ]] || fail "$name $mode: not one RESULT line: $(cat "$out")"
        done < <(runs)
        ;;
    go)
        input=$folder/go.txt
        printf 'go\n' > "$input"
        while read -r name mode; do
            out=$folder/go-$name-${mode:-none}.txt
            dry "$name" "${mode:-}" "$out" MM_DRY_SKIP_BUILD=1 MM_DRY_TTY=1 || fail "$name $mode: the dry run failed: $(cat "$out")"
            [[ $(result_lines "$out") == 1 ]] || fail "$name $mode: not one RESULT line: $(cat "$out")"
            sitting=$folder/sitting-$name-${mode:-none}.txt
            [[ -f $sitting && $(/usr/bin/grep -c 'RESULT K-LA-' "$sitting") == 1 ]] || fail "$name $mode: the sitting's record hasn't its one line"
            /usr/bin/grep -q "$(/usr/bin/grep -E '^RESULT K-LA-' "$out")" "$sitting" 2> /dev/null || fail "$name $mode: the record's line isn't the printed one"
            # Every dialog (lock, sleep, logout) is named, then the typed go-ahead, then the step that raises it; an ask
            # (la's, the look-alike's, the keychain probe's) is only ever such a step.
            /usr/bin/awk -v who="$name $mode" '
                /^YOU WILL SEE \[/ { id = $0; sub(/^YOU WILL SEE \[/, "", id); sub(/\].*/, "", id); seen[id] = 1; next }
                /^GO-AHEAD given/ { go = 1; next }
                /^RAISES \[/ {
                    id = $0; sub(/^RAISES \[/, "", id); sub(/\].*/, "", id)
                    if (!seen[id]) { print "FAIL: " who ": raises [" id "] never named before"; bad = 1 }
                    if (!go) { print "FAIL: " who ": raises [" id "] before the go-ahead"; bad = 1 }
                    pending = 1
                    next
                }
                /^\(dry run: would/ && / ask / {
                    if (!pending) { print "FAIL: " who ": an ask not right after its RAISES step: " $0; bad = 1 }
                    pending = 0
                }
                END { exit bad }' "$out" || failed=1
            /usr/bin/grep -q '^GO-AHEAD given' "$out" || fail "$name $mode: no go-ahead line"
            [[ -z $(ls -A "$folder/home-$name-${mode:-none}") ]] || fail "$name $mode: the dry run wrote into HOME"
        done < <(runs)
        # The ones that ask say so: each raises at least one dialog.
        for name in t4-words t4-escape t4-two t4-locked t4-allow; do
            /usr/bin/grep -q '^RAISES \[' "$folder/go-$name-none.txt" || fail "$name: raises nothing in its dry run"
        done
        ;;
    keychain)
        input=$folder/go.txt
        printf 'go\n' > "$input"
        for name in "${keychain_scripts[@]}"; do
            out=$folder/kc-$name.txt
            dry "$name" "" "$out" MM_DRY_SKIP_BUILD=1 MM_DRY_TTY=1 || fail "$name: the dry run failed: $(cat "$out")"
            scratch=$(/usr/bin/sed -n 's/^scratch folder: //p' "$out" | head -1)
            [[ $scratch == /tmp/mac-measure.* ]] || { fail "$name: no scratch folder line"; continue; }
            # Every keychain file a keychain call would name is in this run's scratch folder; none is the login one.
            /usr/bin/awk -v scratch="$scratch" -v who="$name" '
                /Ctrl-C is ignored/ { guarded = 1 }
                /dry run: would/ && (/ kc / || /keychain/) {
                    if (!guarded && / kc /) { print "FAIL: " who ": a keychain call before Ctrl-C is ignored: " $0; bad = 1 }
                    for (i = 1; i <= NF; i++) if ($i ~ /keychain-db|\.keychain/ && index($i, scratch) != 1 && $i !~ /^(HOME|CFFIXED_USER_HOME)=/) {
                        print "FAIL: " who ": names a keychain outside its scratch folder: " $i; bad = 1
                    }
                    if (/login\.keychain/) { print "FAIL: " who ": names the login keychain: " $0; bad = 1 }
                    if (/ kc read-list / && !/HOME=/) { print "FAIL: " who ": a search-list read not on the scratch HOME: " $0; bad = 1 }
                }
                END { exit bad }' "$out" || failed=1
            /usr/bin/grep -q 'dry run: would.* kc ' "$out" || fail "$name: no keychain call in its dry run"
        done
        # No t4 file kills a process, puts one under a timeout, or changes an access list or partition list; no
        # access-list call or keychain creation in the probe; every SecItem query is made by its one query builder.
        for file in "$measure"/t4-*.sh "$measure"/probes/t4-*; do
            /usr/bin/grep -nE '(^|[^A-Za-z_])(kill|pkill|killall|g?timeout|alarm)([^A-Za-z_]|$)|-T |partition-list|SecAccess|SecACL|SecTrustedApplication|SetAccess|SecKeychainSetSearchList|SecKeychainCreate|SecKeychainDelete|kSecAttrAccess\b' "$file" \
                | /usr/bin/grep -vE '^[0-9]+:[[:space:]]*(#|//)' && fail "${file#"$root"/}: kills, times out or touches an access list"
        done
        kc=$measure/probes/t4-kc.swift
        [[ $(/usr/bin/grep -c 'kSecClass as String' "$kc") == 1 ]] || fail "t4-kc.swift: a query made outside query(...)"
        /usr/bin/grep -q 'kSecMatchSearchList' "$kc" && /usr/bin/grep -q 'kSecUseKeychain' "$kc" || fail "t4-kc.swift: its queries don't name the keychain"
        /usr/bin/grep -q 'signal(SIGINT, SIG_IGN)' "$kc" || fail "t4-kc.swift: doesn't ignore Ctrl-C"
        ;;
    searchlist)
        # t4-searchlist stops, before it sets anything, when the scratch HOME's search list would name a file outside
        # its scratch folder (a dry run checks MM_DRY_SEARCHLIST in place of that HOME's list).
        input=$folder/go.txt
        printf 'go\n' > "$input"
        out=$folder/searchlist-outside.txt
        dry t4-searchlist "" "$out" MM_DRY_SKIP_BUILD=1 MM_DRY_TTY=1 MM_DRY_SEARCHLIST=/Library/Keychains/System.keychain \
            && fail "t4-searchlist went on with a non-scratch file in the list"
        /usr/bin/grep -q "^STOPPED: the scratch HOME's search list names /Library/Keychains/System.keychain, outside the scratch folder: nothing set" "$out" \
            || fail "t4-searchlist: no stop naming the file: $(cat "$out")"
        /usr/bin/grep -qE 'would set|kc A read' "$out" && fail "t4-searchlist: set or read after the stop: $(cat "$out")"
        [[ $(result_lines "$out") == 1 ]] || fail "t4-searchlist: not one RESULT line: $(cat "$out")"
        out=$folder/searchlist-scratch.txt
        dry t4-searchlist "" "$out" MM_DRY_SKIP_BUILD=1 MM_DRY_TTY=1 || fail "t4-searchlist: an empty list stopped it: $(cat "$out")"
        ;;
    parse)
        # mm_kc reads the probe's own lines (`kc-A: status=… value=…`): a stand-in kc-a that only prints captured lines
        # (no keychain), run through mm_kc as a real run would, its status and value read back.
        stub=$folder/bin
        mkdir -p "$stub"
        printf '%s\n' '#!/bin/bash' 'echo "kc-A: status=0 value=count-1 (read, explicit list)"' > "$stub/kc-a"
        printf '%s\n' '#!/bin/bash' 'echo "kc-B: status=-25308 value= (read, explicit list)"' > "$stub/kc-b"
        chmod 700 "$stub/kc-a" "$stub/kc-b"
        got=$(/usr/bin/env -i PATH=/usr/bin:/bin HOME="$folder" /bin/bash -c '
            source "$1/scripts/mac-measure/lib.sh"
            mm_t4_bin=$2 mm_kc_files=("$3/x.keychain-db")
            mm_kc A read "$3/x.keychain-db" s a > /dev/null
            printf "%s %s;" "$(mm_kc_status)" "$(mm_kc_value)"
            mm_kc B read "$3/x.keychain-db" s a > /dev/null
            printf "%s [%s]" "$(mm_kc_status)" "$(mm_kc_value)"' _ "$root" "$stub" "$folder")
        [[ $got == "0 count-1;-25308 []" ]] || fail "mm_kc read the probe's lines as: $got"
        ;;
    build)
        input=$folder/go.txt
        printf 'go\n' > "$input"
        for run in t4-cas t4-words t4-unlock "t4-identity install" t4-bootstrap; do
            read -r name mode <<< "$run"
            out=$folder/build-$name.txt
            dry "$name" "${mode:-}" "$out" MM_DRY_TTY=1 || fail "$name: the probes didn't build: $(cat "$out")"
            /usr/bin/grep -q 'probes built' "$out" || fail "$name: no 'probes built': $(cat "$out")"
        done
        ;;
    *) fail "no case $case_name" ;;
esac
exit $failed
