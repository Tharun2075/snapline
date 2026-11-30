#!/usr/bin/env python3
"""Summary of deployments/keeper-race.json: loss per vault (svUSD) from ok_withdrawals x step.

  python3 script/keeper_race_stats.py                 # print tables
  python3 script/keeper_race_stats.py --merge a.json b.json --batch r6 [--scenario keeper-down]

Interval: 95% percentile bootstrap of the mean (10 000 resamples, seed 1), stdlib only.
Loss uses ok_withdrawals, not the raw `lost` field (a stale before-balance read can make it wrong).
"""
import argparse
import json
import random

PATH = "deployments/keeper-race.json"
VAULTS = ("snapline", "keeper", "control")


def loss(r, v):
    return r["ok_withdrawals"][v] * r["step"] // 10**18


def boot(xs, n=10_000, seed=1):
    rnd = random.Random(seed)
    ms = sorted(sum(rnd.choices(xs, k=len(xs))) / len(xs) for _ in range(n))
    return ms[int(0.025 * n)], ms[int(0.975 * n) - 1]


def table(rows, title):
    print(f"\n{title} (n = {len(rows)} runs)\n")
    print("| Vault | n | min | median | mean | max | 95% CI of mean (bootstrap) | runs with 0 loss |")
    print("|---|---|---|---|---|---|---|---|")
    for v in VAULTS:
        xs = sorted(loss(r, v) for r in rows)
        med = (xs[(len(xs) - 1) // 2] + xs[len(xs) // 2]) / 2
        lo, hi = boot(xs)
        print(f"| {v} | {len(xs)} | {xs[0]} | {med:g} | {sum(xs) / len(xs):.1f} | {xs[-1]} | {lo:.1f} to {hi:.1f} |"
              f" {sum(1 for x in xs if x == 0)} |")
    d = [r["keeper_pause_block"] - r["snap_pause_block"] for r in rows
         if r.get("keeper_pause_block") and r.get("snap_pause_block")]
    paused = {k: sum(1 for r in rows if r.get(f"{k}_pause_tx")) for k in ("snap", "keeper")}
    print(f"\npaused: snapline {paused['snap']}/{len(rows)}, keeper {paused['keeper']}/{len(rows)}"
          + (f"; keeper pause block minus Snapline pause block: min {min(d)}, max {max(d)}" if d else ""))
    diff = [loss(r, "keeper") - loss(r, "snapline") for r in rows]
    print(f"keeper minus snapline loss per run: wins for snapline {sum(x > 0 for x in diff)}, "
          f"ties {sum(x == 0 for x in diff)}, wins for keeper {sum(x < 0 for x in diff)}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--merge", nargs="*", default=[])
    ap.add_argument("--batch")
    ap.add_argument("--scenario", default="race")
    a = ap.parse_args()
    rows = json.load(open(PATH))
    for r in rows:
        r.setdefault("batch", "r4")
        r.setdefault("scenario", "race")
    for f in a.merge:
        for r in json.load(open(f)):
            r["batch"], r["scenario"] = a.batch, a.scenario
            rows.append(r)
    if a.merge:
        json.dump(rows, open(PATH, "w"), indent=1)
    table([r for r in rows if r["scenario"] == "race"], "Race, keeper running (all batches)")
    down = [r for r in rows if r["scenario"] == "keeper-down"]
    if down:
        table(down, "Race, keeper down")


if __name__ == "__main__":
    main()
