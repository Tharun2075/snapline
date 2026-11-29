#!/usr/bin/env python3
"""Summary of deployments/latency.csv: n, failures, min/median/p95/max on both clocks and per hop."""
import csv
import sys
from datetime import datetime


def wall(s):
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%S.%fZ").timestamp()


def pct(xs, p):  # nearest-rank percentile
    xs = sorted(xs)
    return xs[max(0, -(-len(xs) * p // 100) - 1)]


def line(name, xs):
    xs = sorted(xs)
    med = (xs[(len(xs) - 1) // 2] + xs[len(xs) // 2]) / 2
    return f"| {name} | {len(xs)} | {xs[0]:.2f} | {med:.2f} | {pct(xs, 95):.2f} | {xs[-1]:.2f} |"


rows = list(csv.DictReader(open(sys.argv[1] if len(sys.argv) > 1 else "deployments/latency.csv")))
ok = [r for r in rows if r["status"] == "ok"]
print(f"loops: {len(rows)}  ok: {len(ok)}  failed: {len(rows) - len(ok)}  rearm() called: "
      f"{sum(r['rearm_called'] == 'yes' for r in rows)}")
print("| measure (seconds) | n | min | median | p95 | max |\n|---|---|---|---|---|---|")
print(line("chain clock: Unichain pause block ts - Base swap block ts", [float(r["chain_latency_s"]) for r in ok]))
print(line("wall clock: swap sent -> pause log seen", [float(r["wall_latency_s"]) for r in ok]))
print(line("wall hop 1: swap sent -> swap receipt seen", [wall(r["swap_receipt_wall"]) - wall(r["swap_sent_wall"]) for r in ok]))
print(line("wall hop 2: swap receipt -> Lasna react seen", [wall(r["react_seen_wall"]) - wall(r["swap_receipt_wall"]) for r in ok]))
print(line("wall hop 3: react seen -> Unichain pause seen", [wall(r["pause_seen_wall"]) - wall(r["react_seen_wall"]) for r in ok]))
print(line("chain: Lasna react ts - Base swap ts", [float(r["react_block_ts"]) - float(r["swap_block_ts"]) for r in ok]))
print(line("chain: Unichain pause ts - Lasna react ts", [float(r["pause_block_ts"]) - float(r["react_block_ts"]) for r in ok]))
