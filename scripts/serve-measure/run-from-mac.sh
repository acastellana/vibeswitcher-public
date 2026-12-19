#!/usr/bin/env bash
# Slice 1's serve measurements, started from the Mac: copies scripts/serve-measure/ to linuxhost
# (~/.cache/vs-serve-measure/scripts), runs serve-measure.sh there in this terminal (it asks before every change, and
# sudo asks for linuxhost's password here), and meanwhile answers its requests for a second client pass from this Mac
# (another tailnet device than linuxhost itself), whose results it copies into linuxhost's run folder.
#
#   bash scripts/serve-measure/run-from-mac.sh            (HOST=linuxhost by default)
#
# Changes nothing on the Mac; the Mac only sends https requests to linuxhost's scratch entry on 47899.
set -u

HOST=${HOST:-linuxhost}
HERE=$(cd "$(dirname "$0")" && pwd)
DEST=.cache/vs-serve-measure/scripts
LOCAL=$(mktemp -d "${TMPDIR:-/tmp}/vs-serve-measure.XXXXXX")

ssh "$HOST" "mkdir -p $DEST" || { echo "can't reach $HOST"; exit 1; }
scp -q "$HERE/holder.py" "$HERE/client.py" "$HERE/spike-passer.py" "$HERE/summarize.py" "$HERE/serve-measure.sh" "$HOST:$DEST/" \
    || { echo "couldn't copy the scripts to $HOST"; exit 1; }

# The Mac's pass, in the background: whenever linuxhost's run folder asks (want-mac-<mode>), run the client from here,
# put its output in that folder and say done. Quiet: the terminal is serve-measure.sh's.
RUN_ID=$(date +%Y%m%d-%H%M%S)-mac
RUN=.cache/vs-serve-measure/run-$RUN_ID
mac_pass() {
    local mode want name="" start=$SECONDS done_modes=" "
    while (( SECONDS - start < 3600 )) && [[ $done_modes != " https tcp " && $done_modes != " tcp https " ]]; do
        want=$(ssh -o BatchMode=yes "$HOST" "cd $RUN 2>/dev/null && for m in https tcp; do [ -e want-mac-\$m ] && [ ! -e mac-done-\$m ] && echo \$m; done" 2>/dev/null | head -1)
        if [[ -z $want ]]; then sleep 2; continue; fi
        mode=$want
        [[ -n $name ]] || name=$(ssh -o BatchMode=yes "$HOST" "/usr/bin/tailscale status --json" \
            | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["Self"]["DNSName"].rstrip("."))')
        python3 -I "$HERE/client.py" --mode "$mode" --name "$name" --label mac > "$LOCAL/mac-$mode.jsonl" 2>&1
        ssh -o BatchMode=yes "$HOST" "cat > $RUN/mac-$mode.jsonl && touch $RUN/mac-done-$mode" < "$LOCAL/mac-$mode.jsonl"
        done_modes="$done_modes$mode "
    done
}
mac_pass > "$LOCAL/mac-pass.log" 2>&1 &
mac_pid=$!

ssh -t "$HOST" "VS_MAC_PASS=1 VS_RUN_ID=$RUN_ID bash $DEST/serve-measure.sh"
rc=$?
kill "$mac_pid" 2>/dev/null
wait "$mac_pid" 2>/dev/null
echo "The Mac's copies: $LOCAL"
exit "$rc"
