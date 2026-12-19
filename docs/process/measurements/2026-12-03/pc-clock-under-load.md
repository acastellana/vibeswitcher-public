# The PC's clock under load (2026-12-03, and the next boot on 2026-12-04)

W0 of the three-node study: do this machine's clocks (Ubuntu under WSL2, 24 cores) hold under 20 minutes of sustained
load, so that more than one full suite could run at a time?

**Verdict: FAIL on the current boot (2026-12-04, `btime` 1796380254 to 1796380288 and rising): the wall clock gains
2.5 s a minute on the monotonic clock, at a load of only 9 to 18. The one-heavy-run rule stays until a 20-minute load
run on the current boot passes.**

| Boot | Run | Load (1-minute) | Worst pair drift | Wall against the outside reference | Result |
| --- | --- | --- | --- | --- | --- |
| 2026-12-03, `btime` 1796294910 | 22.0 min, load run | peak 37.55, mean 30.95 | 0.008 s (0.0004 s/min) | within 1.0 s | PASS, for that boot only |
| 2026-12-04, `btime` 1796380254 at first | 5.0 min, whatever load there was | peak 18.03, mean 12.72 | 12.548 s (2.5126 s/min) | up to 2.2 s behind | FAIL |

A PASS says nothing about the next boot: the machine restarted between the two and the fault was there afterwards, at
less than half the load. So load alone doesn't explain it, and one passing run can't lift the rule for good.

## 2026-12-03: the 22-minute load run (that boot: PASS)

No clock pair drifted more than 0.008 s over 22.0 minutes at a mean 1-minute load of 31 on 24 cores; the wall clock
stayed within 1.0 s of two outside references at start, middle and end; `btime` never moved. November's fault (the
wall clock set back about 5 s a minute under load, `docs/lead-v2/decisions.md`, 2026-11-20 12:20) did not show on this
boot.

### Method

```sh
vs-heavy --timeout 1h scripts/test-under-load.sh --load 32 --max-time 1800 --wait 900 -- bash scripts/clock-under-load.sh
```

- Load: `scripts/test-under-load.sh`'s busy loops on their own (no test suite), topping the 1-minute load up to 32
  (21.9 loops on average), plus `scripts/clock-under-load.sh`'s disk writer (256 MB written with an fsync and read
  back, in a loop). One other project's job held another heavy slot when it started; no suite of this task ran beside it.
- Sampler: `scripts/clock-under-load.sh`, every 10 s on a monotonic schedule, 133 samples from 17:41:55 to 18:03:55
  UTC. Each sample reads, back to back in one process: CLOCK_REALTIME (what `date +%s.%N` reads), `/proc/uptime`,
  CLOCK_MONOTONIC, CLOCK_BOOTTIME, the 1-minute load and `/proc/stat`'s `btime` (it moves when the wall clock is set).
- Drift of a pair: how much their difference changed since the first sample.
- Outside reference: the HTTP `Date` header of two independent HTTPS hosts (Google, Cloudflare) at start, middle and
  end, by `curl -sSI`. Its resolution is 1 s (the header is truncated to the second), so wall − server is the value
  below ± 0.5 s, plus up to half the round trip.
- Raw log: the worktree's `.build/clock-under-load/20261203T174155Z/` (`samples.tsv`, `refs.tsv`, `summary.txt`); not
  committed.

### Numbers

Load (1-minute): peak 37.55, mean 30.95, at or above 24 (the cores) for 21.3 of the 22 minutes (it crossed 24 at
the run's sixth sample, 50 s in).

| Pair | Max drift | Final drift | Rate |
| --- | --- | --- | --- |
| wall − uptime | +0.008 s | +0.008 s | +0.0004 s/min |
| wall − monotonic | +0.002 s | +0.002 s | +0.0001 s/min |
| wall − boottime | +0.002 s | +0.002 s | +0.0001 s/min |
| uptime − monotonic | −0.006 s | −0.006 s | −0.0003 s/min |
| uptime − boottime | −0.006 s | −0.006 s | −0.0003 s/min |
| monotonic − boottime | 0.000 s | 0.000 s | 0.0000 s/min |

(The uptime pairs' few milliseconds are `/proc/uptime`'s 0.01 s truncation.)

| When | Host | Round trip | Wall − server (± 0.5 s) |
| --- | --- | --- | --- |
| start | Google | 0.290 s | +0.047 s |
| start | Cloudflare | 0.141 s | +0.263 s |
| middle | Google | 0.245 s | +0.024 s |
| middle | Cloudflare | 0.122 s | +0.208 s |
| end | Google | 0.509 s | +0.156 s |
| end | Cloudflare | 0.173 s | −0.502 s |

`btime`: 1796294910 in all 133 samples. journald "Time jumped backwards" lines this boot: 0 before, 0 after, in this
account's view of the journal only (it isn't in `adm` or `systemd-journal`, so the system journal, where November's
141 lines were, isn't readable from it).

Earlier that day two short runs (6 and 8 minutes, peak load 19, `~/work/trial-run.sh`) showed wall and uptime equal to
0.01 s too.

## 2026-12-04: the next boot (FAIL)

### Method

```sh
bash scripts/clock-under-load.sh --duration 300 --interval 10 --no-io
```

The same sampler, 31 samples from 14:56:58 UTC, with no load of its own beside whatever the machine was running. It is
not a 20-minute load run: the heavy slot was needed for merges, and the fault shows without one. Raw log:
`.build/clock-under-load/20261204T145658Z/`, not committed.

### Numbers

Load (1-minute): peak 18.03, mean 12.72, never at or above 24.

| Pair | Max drift | Final drift | Rate |
| --- | --- | --- | --- |
| wall − uptime | +12.545 s | +12.545 s | +2.5120 s/min |
| wall − monotonic | +12.548 s | +12.548 s | +2.5126 s/min |
| wall − boottime | +12.548 s | +12.548 s | +2.5126 s/min |
| uptime − monotonic | +0.003 s | +0.003 s | +0.0006 s/min |
| uptime − boottime | +0.003 s | +0.003 s | +0.0006 s/min |
| monotonic − boottime | 0.000 s | 0.000 s | 0.0000 s/min |

| When | Host | Round trip | Wall − server (± 0.5 s) |
| --- | --- | --- | --- |
| start | Google | 0.201 s | −0.541 s |
| start | Cloudflare | 0.152 s | −0.364 s |
| middle | Google | 0.285 s | −1.660 s |
| middle | Cloudflare | 0.317 s | −1.359 s |
| end | Google | 0.222 s | −0.982 s |
| end | Cloudflare | 0.136 s | −0.803 s |

`btime` took 10 values, 1796380276 to 1796380288. Two shorter runs of the sampler the same afternoon failed too: 1.0
minute at load 7 to 9, +2.317 s; 1.5 minutes at load 14 to 15, +2.647 s.

### What steps the clock

Read without `sudo`: `timedatectl timesync-status`, and a 180 s loop reading, each second, the wall clock,
CLOCK_MONOTONIC, CLOCK_MONOTONIC_RAW (which clock steering doesn't touch) and the kernel's steering values
(`adjtimex` with no modes set, which only reads).

- **The kernel's clock is being steered about 4% slow.** The tick was between 9601 and 9616 throughout (10000 is
  nominal; one earlier reading was 9000), rewritten about every 8 s. Over the loop CLOCK_MONOTONIC advanced 180.031 s
  while CLOCK_MONOTONIC_RAW advanced 187.374 s. Uptime and boottime are steered with it, so they agree with
  each other and all run slow: timeouts measured on them last about 4% too long.
- **`systemd-timesyncd` then steps the wall clock forward.** The wall clock jumped +1.316 to +1.320 s at 31, 63, 95,
  127 and 160 s, so about every 32 s: timesyncd's poll interval (32 s), and the offset it reported (+1.322 s).
- **What rewrites the tick isn't known.** No other time service shows in this distribution (chrony and ntp aren't
  installed). A time service outside it, such as one in WSL's own system distribution following the Windows host's
  clock, would fit, since the kernel is shared, but nothing read here shows it. Nor is it known why the 2026-12-03 boot
  was free of it. No time setting was changed.

## Before the rule can change

On the current boot, `vs-heavy --timeout 1h scripts/test-under-load.sh --load 32 --max-time 1800 --wait 900 -- bash
scripts/clock-under-load.sh` must print PASS (it exits 1 on FAIL). After a restart, it has to be run again.
