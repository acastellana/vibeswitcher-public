#!/usr/bin/env python3 -I
"""Mean one-minute load per recorded sample, by held slots and live workers/verifiers."""
import argparse
from collections import Counter, defaultdict
import datetime as dt
from pathlib import Path
import runpy
from statistics import mean

review = runpy.run_path(str(Path(__file__).with_name("heavy-slot-load.py")))
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--stats", type=Path, default=Path.home() / ".vibeswitcher/stats")
parser.add_argument("--since", type=dt.datetime.fromisoformat, required=True)
parser.add_argument("--until", type=dt.datetime.fromisoformat, required=True)
args = parser.parse_args()

cells = defaultdict(list)
for row in review["backtest"].read_jsonl(sorted(args.stats.glob("load-*.jsonl"))):
    if not args.since <= dt.datetime.fromisoformat(row["t"]) < args.until:
        continue
    if not row.get("load") or "heavy" not in row or "sessions" not in row:
        continue
    sessions = sum(s["n"] for s in row["sessions"] if s["role"] in ("worker", "verifier"))
    if sessions:
        band = "1–3" if sessions <= 3 else "4–7" if sessions <= 7 else "8+"
        cells[len(row["heavy"]["held"]), band].append(row)

for (slots, band), rows in sorted(cells.items()):
    print(f"{slots} slots, {band} sessions: {mean(r['load'][0] for r in rows):.1f} ({len(rows)} samples)")
    if slots != 3:
        continue
    top = [r for r in rows if r.get("top")]
    cpu = Counter()
    for r in top:
        for g in r["top"]:
            cpu[review["phase_of"](g)] += g["cpu"]
    for name, group in (("top groups recorded", top),
                        ("all holders in VibeSwitcher", [r for r in rows if all(
                            h.get("project") == "vibeswitcher" for h in r["heavy"]["held"])]),
                        ("Nov 26", [r for r in rows if r["t"].startswith("2026-11-26")])):
        if group:
            print(f"  {name}: {len(group)} samples, mean load {mean(r['load'][0] for r in group):.1f}")
    if cpu:
        print("  share of named CPU:", {k: round(100 * v / sum(cpu.values()), 1) for k, v in cpu.items()})
    instrumented = [r for r in rows if "runnable" in r and all("runnable" in h for h in r["heavy"]["held"])]
    if instrumented:
        print(f"  runnable ({len(instrumented)} samples): "
              f"{mean(sum(h['runnable'] for h in r['heavy']['held']) for r in instrumented):.1f} inside, "
              f"{mean(r['runnable'] for r in instrumented):.1f} total")
    idle = [r["cpu_idle"] for r in rows if "cpu_idle" in r]
    if idle:
        print(f"  CPU idle ({len(idle)} samples): {mean(idle):.1f}%")
