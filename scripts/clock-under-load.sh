#!/bin/bash
# Samples this machine's clocks while it runs, to see whether they hold under sustained load (W0 of the three-node
# study: in November this WSL2 machine fell about 5 s a minute behind under load, which breaks timing tests, token
# lifetimes and link freshness checks). Every --interval seconds (10) it reads, back to back in one process: the wall
# clock (CLOCK_REALTIME, what `date +%s.%N` reads), /proc/uptime, CLOCK_MONOTONIC, CLOCK_BOOTTIME, and the 1-minute
# load, and /proc/stat's btime (the boot time the kernel derives from the wall clock: it moves when the wall clock is
# set, as WSL2's time sync does). At the start, the middle and the end it also takes an outside reference: the HTTP Date header of two
# independent HTTPS hosts (1 s resolution; curl, no install). At the end it writes a summary: each clock pair's max and
# final drift (the change in their difference since the first sample), the wall clock's offset from each reference,
# in total and in seconds per minute, the peak and mean load and the minutes at or above the core count, and a verdict: PASS when no pair drifts more than
# 1 s and the wall clock stays within 2 s of the references, else FAIL with the rate. It exits 0 on PASS and 1 on FAIL.
# A verdict holds for the boot it ran on: this machine passed on 2026-12-03 and failed after its next restart.
#
# It makes no load of its own beyond a small disk writer (--no-io turns it off); run it beside a CPU load, e.g.
#   vs-heavy --timeout 1h scripts/test-under-load.sh --load 32 --max-time 1800 -- bash scripts/clock-under-load.sh
# Safe to rerun: each run writes a new folder, .build/clock-under-load/<UTC time>/ (samples.tsv, refs.tsv,
# summary.txt), and changes nothing else; the disk writer's file is in that folder and is removed when it ends.
#
# scripts/clock-under-load.sh [--duration S] [--interval S] [--no-io] [--hosts "HOST HOST"]
#   --duration S: how long to sample (1320, 22 minutes).  --interval S: seconds between samples (10).
#   --hosts: the reference hosts (www.google.com www.cloudflare.com).
set -uo pipefail
cd "$(dirname "$0")/.."
source scripts/lib/scratch.sh

duration=1320 interval=10 io=1 hosts="www.google.com www.cloudflare.com"
while [[ $# -gt 0 ]]; do
    case $1 in
        --duration) duration=${2:?--duration needs seconds}; shift 2 ;;
        --interval) interval=${2:?--interval needs seconds}; shift 2 ;;
        --no-io) io=0; shift ;;
        --hosts) hosts=${2:?--hosts needs host names}; shift 2 ;;
        *) echo "usage: scripts/clock-under-load.sh [--duration S] [--interval S] [--no-io] [--hosts \"HOST HOST\"]"; exit 64 ;;
    esac
done
[[ $duration =~ ^[0-9]+$ && $interval =~ ^[0-9]+$ && $interval -gt 0 ]] || { echo "--duration and --interval take whole seconds"; exit 64; }

out=.build/clock-under-load/$(date -u +%Y%m%dT%H%M%SZ)
[[ -e $out ]] && { echo "$out exists already; run again in a second"; exit 1; }
mkdir -p "$out" || exit 1
echo "logging to $out"

writer=""
stop_writer() {
    [[ -n $writer ]] && kill "$writer" 2>/dev/null && wait "$writer" 2>/dev/null
    writer=""
    rm -f "$out/io.bin"
}
on_exit stop_writer
trap 'exit 130' INT TERM
if [[ $io -eq 1 ]]; then
    # A small, steady disk load: write 256 MB with an fsync, read it back, again (stops with this script).
    ( while kill -0 $$ 2>/dev/null; do
          dd if=/dev/zero of="$out/io.bin" bs=1M count=256 conv=fsync status=none
          dd if="$out/io.bin" of=/dev/null bs=1M status=none
      done ) &
    writer=$!
fi

# journald's "Time jumped backwards" lines this boot (as far as this account may read the journal), before and after.
jumps() { journalctl -b --no-pager 2>/dev/null | grep -c 'Time jumped backwards'; }
jumps_before=$(jumps)

python3 -I - "$out" "$duration" "$interval" "$(getconf _NPROCESSORS_ONLN)" $hosts <<'PY'
import subprocess, sys, time, email.utils

out, duration, interval, cores = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4])
hosts = sys.argv[5:]
R, M, B = time.CLOCK_REALTIME, time.CLOCK_MONOTONIC, time.CLOCK_BOOTTIME

def read():
    wall = time.clock_gettime(R)
    with open("/proc/uptime") as f: up = float(f.read().split()[0])
    mono = time.clock_gettime(M)
    boot = time.clock_gettime(B)
    with open("/proc/loadavg") as f: load = float(f.read().split()[0])
    with open("/proc/stat") as f: btime = int(next(l for l in f if l.startswith("btime")).split()[1])
    return wall, up, mono, boot, load, btime

def reference(label):
    rows = []
    for host in hosts:
        before = time.clock_gettime(R)
        try:
            p = subprocess.run(["curl", "-sSI", "--max-time", "10", "-o", "/dev/null", "-D", "-", "https://" + host],
                               capture_output=True, text=True, timeout=15)
            after = time.clock_gettime(R)
            date = next((l.split(":", 1)[1].strip() for l in p.stdout.splitlines() if l.lower().startswith("date:")), "")
            server = email.utils.parsedate_to_datetime(date).timestamp() if date else None
        except Exception as e:
            after, date, server = time.clock_gettime(R), "error: %s" % e, None
        mid = (before + after) / 2
        # The header is truncated to the second: the server's time was in [server, server + 1) when it answered,
        # so wall - server time is in (mid - server - 1, mid - server], plus at most half the round trip either way.
        off = None if server is None else mid - server - 0.5
        rows.append((label, host, mid, after - before, date, off))
    return rows

samples, refs = [], []
start_mono = time.clock_gettime(M)
refs += reference("start")
mid_done = False
k = 0
while True:
    target = start_mono + k * interval
    now = time.clock_gettime(M)
    if target > now: time.sleep(target - now)
    s = read()
    samples.append(s)
    with open(out + "/samples.tsv", "a") as f:
        if k == 0: f.write("wall\tuptime\tmonotonic\tboottime\tload1\tbtime\n")
        f.write("%.6f\t%.2f\t%.6f\t%.6f\t%.2f\t%d\n" % s)
    if not mid_done and s[2] - start_mono >= duration / 2:
        refs += reference("middle"); mid_done = True
    if s[2] - start_mono >= duration: break
    k += 1
refs += reference("end")
with open(out + "/refs.tsv", "w") as f:
    f.write("when\thost\twall_mid\tround_trip\tdate_header\twall_minus_server\n")
    for r in refs:
        f.write("%s\t%s\t%.3f\t%.3f\t%s\t%s\n" % (r[0], r[1], r[2], r[3], r[4], "-" if r[5] is None else "%.3f" % r[5]))

# Each pair's drift: how much their difference moved since the first sample.
names = ["wall", "uptime", "monotonic", "boottime"]
pairs = [(0, 1), (0, 2), (0, 3), (1, 2), (1, 3), (2, 3)]
first, last = samples[0], samples[-1]
span = last[2] - first[2]
lines = []
worst = 0.0
for a, b in pairs:
    d = [(s[a] - s[b]) - (first[a] - first[b]) for s in samples]
    mx = max(d, key=abs)
    worst = max(worst, abs(mx))
    lines.append("%-22s max %+8.3f s   final %+8.3f s   rate %+.4f s/min" % (names[a] + " - " + names[b], mx, d[-1], d[-1] / span * 60 if span else 0))
loads = [s[4] for s in samples]
above = sum(1 for l in loads if l >= cores) * interval / 60
good = [r for r in refs if r[5] is not None]
ref_worst = max((abs(r[5]) + 0.5 for r in good), default=None)
summary = []
summary.append("samples: %d every %d s over %.1f min (monotonic), %d cores" % (len(samples), interval, span / 60, cores))
summary.append("load (1-minute): peak %.2f, mean %.2f, at or above %d for %.1f min" % (max(loads), sum(loads) / len(loads), cores, above))
summary.append("btime (/proc/stat; it moves when the wall clock is set): first %d, last %d, %d distinct values" % (first[5], last[5], len({s[5] for s in samples})))
summary.append("clock pairs (drift = change in their difference since the first sample; uptime has 0.01 s resolution):")
summary += ["  " + l for l in lines]
summary.append("outside reference (HTTP Date, 1 s resolution; wall - server = value +/- 0.5 s, plus half the round trip):")
for r in refs:
    summary.append("  %-6s %-20s rtt %.3f s  %s" % (r[0], r[1], r[3], "wall - server %+.3f s" % r[5] if r[5] is not None else "no reading (" + r[4] + ")"))
ok_pairs = worst <= 1.0
ok_ref = ref_worst is not None and ref_worst <= 2.0 and {r[0] for r in good} == {"start", "middle", "end"}
rate = (last[0] - first[0]) - (last[2] - first[2])
if ok_pairs and ok_ref:
    verdict = "PASS: no clock pair drifted more than %.3f s over %.1f min; wall within %.1f s of the outside reference" % (worst, span / 60, ref_worst)
else:
    why = []
    if not ok_pairs: why.append("a clock pair drifted %.3f s (wall - monotonic %+.4f s/min)" % (worst, rate / span * 60 if span else 0))
    if not ok_ref: why.append("wall vs outside reference: %s" % ("up to %.1f s" % ref_worst if ref_worst is not None else "missing readings"))
    verdict = "FAIL: " + "; ".join(why)
summary.append("verdict: " + verdict)
open(out + "/summary.txt", "w").write("\n".join(summary) + "\n")
print("\n".join(summary))
sys.exit(0 if ok_pairs and ok_ref else 1)
PY
status=$?
jumps_after=$(jumps)
line="journald 'Time jumped backwards' lines this boot (this account's view): $jumps_before before, $jumps_after after"
echo "$line" | tee -a "$out/summary.txt"
echo "log: $out"
exit $status
