#!/bin/bash
# K-LA-21, the budget item's compare-and-swap (the budget slice's audit): does SecItemUpdate matched on the old value
# give an atomic compare-and-swap, with no UI? In a scratch keychain of this run, for each way of matching the old
# value (its data; its generic attribute): a stale old value must be refused; then 10 rounds of 4 racers (fresh
# processes of program A, released together) each try to move the item from the round's value to their own: exactly one
# must succeed, and the item must hold the winner's value.
# Decides: whether T4d's real key store spends the budget by SecItemUpdate matched on the old value, and on which
# match (data or the generic attribute); neither atomic: the store needs another lock, back to the lead.
#
# Run in Terminal:  bash scripts/mac-measure/t4-cas.sh          (--dry-run: says what it would do, calls nothing)
# You see: nothing. About 1 minute.
# Result: PASS when at least one match refuses the stale value and has exactly one winner in every round, with nothing
# on screen; the line names which; FAIL otherwise.
source "$(dirname "$0")/lib.sh"
mm_t4_begin K-LA-21 -- "$@"
service=dev.vibeswitcher.measure.t4-cas
rounds=10 racers=4
mm_t4_see nothing "nothing on screen: about 90 keychain calls with no UI, in a scratch keychain of this run. If anything appears, Cancel it and say so."
mm_t4_goahead
mm_t4_build kc
mm_kc_setup 1
k=${mm_kc_files[0]}
results=()
passed=""
for on in data generic; do
    mm_kc A delete "$k" "$service" "$on"
    mm_kc A add "$k" "$service" "$on" v0 v0
    mm_kc A cas "$k" "$service" "$on" stale x "$on"
    stale=$(mm_kc_status)
    current=v0 one=0
    for ((round = 1; round <= rounds; round++)); do
        go=$tool_scratch/go-$on-$round
        if [[ $mm_dry == 1 ]]; then
            mm_say "(dry run: would run $racers racers: kc A race $go $k $service $on $current r$round-N $on, released by $go)"
            continue
        fi
        pids=()
        for ((n = 1; n <= racers; n++)); do
            [[ " ${mm_kc_files[*]} " == *" $k "* ]] || mm_stop "kc: $k isn't this run's scratch keychain"
            "$mm_t4_bin/kc-a" race "$go" "$k" "$service" "$on" "$current" "r$round-$n" "$on" < /dev/null > "$mm_out/race-$on-$round-$n.txt" 2>&1 &
            pids+=($!)
        done
        for ((n = 1; n <= racers; n++)); do mm_wait_for "$mm_out/race-$on-$round-$n.txt" '^kc-A: ready' 60; done
        : > "$go"
        # Each racer ends by itself (nothing is killed).
        for pid in "${pids[@]}"; do wait "$pid" || true; done
        /bin/cat "$mm_out"/race-"$on"-"$round"-*.txt >> "$mm_out/kc.txt"
        winners=$(/bin/cat "$mm_out"/race-"$on"-"$round"-*.txt | /usr/bin/grep -c 'status=0 cas' || true)
        mm_kc A read "$k" "$service" "$on"
        now=$(mm_kc_value)
        if [[ $winners == 1 && $now == "r$round-"* ]] && /usr/bin/grep -q "status=0 cas on=$on old=$current new=$now " "$mm_out"/race-"$on"-"$round"-*.txt; then
            one=$((one + 1))
        fi
        current=$now
    done
    results+=("$on: stale old value status $stale, one winner holding $one/$rounds rounds")
    if [[ $stale != 0 && $one == "$rounds" ]]; then passed+="$on "; fi
done
mm_t4_question shown "Did anything appear on screen? (no, or what)"
status=FAIL
if [[ -n $passed && $shown == [nN]* ]]; then status=PASS; fi
mm_t4_end "$status" "${results[*]}; atomic: ${passed:-neither}; on screen: ${shown:-?}" "$mm_out/kc.txt"
