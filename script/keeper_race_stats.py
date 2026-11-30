#!/usr/bin/env python3
"""Summary of deployments/keeper-race.csv: loss per vault (svUSD) from ok_withdrawals x step.

  python3 script/keeper_race_stats.py                 # print tables
  python3 script/keeper_race_stats.py --merge a.json b.json --batch r6 [--scenario keeper-down]
  python3 script/keeper_race_stats.py --compact keeper-race.json   # raw json -> fixed json + compact csv

The csv has one row per run. The full raw json (every withdrawal tx) is the release asset
https://github.com/Tharun2075/snapline/releases/tag/data-2026-11-30 (keeper-race.json).

Interval: 95% percentile bootstrap of the mean (10 000 resamples, seed 1), stdlib only.
Loss uses ok_withdrawals, not the raw `lost` field (a stale before-balance read can make it wrong).
"""
import argparse
import csv
import json
import random

PATH = "deployments/keeper-race.csv"
VAULTS = ("snapline", "keeper", "control")
COLS = ["batch", "scenario", "run", "keeper_mode", "direction", "deposit_svusd", "step_svusd", "rounds",
        "ok_control", "ok_snapline", "ok_keeper", "lost_control", "lost_snapline", "lost_keeper",
        "swap_tx", "snap_pause_block", "snap_pause_tx", "keeper_pause_block", "keeper_pause_tx", "note"]
LOST_NOTE = ("lost = ok_withdrawals x step. The raw before/after balance diff is kept as lost_raw_balance_diff;"
             " it is wrong when the before-balance read was stale (e.g. keeper -70 in r4 run 1).")


def loss(r, v):
    return r["ok_withdrawals"][v] * r["step"] // 10**18


def to_row(r):
    row = {"batch": r.get("batch", "r4"), "scenario": r.get("scenario", "race"), "run": r["run"],
           "keeper_mode": r["keeper_mode"], "direction": r["direction"], "deposit_svusd": r["deposit"] // 10**18,
           "step_svusd": r["step"] // 10**18, "rounds": r["rounds"], "note": r.get("note", "")}
    for v in VAULTS:
        row[f"ok_{v}"] = r["ok_withdrawals"][v]
        row[f"lost_{v}"] = loss(r, v)
    for k in ("swap_tx", "snap_pause_block", "snap_pause_tx", "keeper_pause_block", "keeper_pause_tx"):
        row[k] = r.get(k) or ""
    return row


def from_row(row):
    r = {k: row[k] for k in ("batch", "scenario", "keeper_mode", "direction", "swap_tx", "snap_pause_tx",
                             "keeper_pause_tx", "note")}
    r["run"], r["rounds"] = int(row["run"]), int(row["rounds"])
    r["step"] = int(row["step_svusd"]) * 10**18
    r["ok_withdrawals"] = {v: int(row[f"ok_{v}"]) for v in VAULTS}
    for k in ("snap_pause_block", "keeper_pause_block"):
        r[k] = int(row[k]) if row[k] else None
    return r


def compact(raw):
    rows = json.load(open(raw))
    for r in rows:
        r.setdefault("batch", "r4")
        r.setdefault("scenario", "race")
        if "lost_raw_balance_diff" not in r:
            r["lost_raw_balance_diff"] = r["lost"]
        r["lost"] = {v: r["ok_withdrawals"][v] * r["step"] for v in VAULTS}
        r["lost_note"] = LOST_NOTE
        r.pop("lost_raw_note", None)
        r.pop("lost_from_ok_withdrawals", None)
    json.dump(rows, open(raw, "w"), indent=1)
    with open(PATH, "w", newline="") as f:
        w = csv.DictWriter(f, COLS)
        w.writeheader()
        w.writerows(to_row(r) for r in rows)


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
    ap.add_argument("--compact", metavar="RAW_JSON")
    a = ap.parse_args()
    if a.compact:
        compact(a.compact)
    rows = [from_row(x) for x in csv.DictReader(open(PATH))]
    if a.merge:
        new = []
        for f in a.merge:
            for r in json.load(open(f)):
                r["batch"], r["scenario"] = a.batch, a.scenario
                new.append(to_row(r))
        with open(PATH, "a", newline="") as fh:
            csv.DictWriter(fh, COLS).writerows(new)
        rows += [from_row(x) for x in new]
    table([r for r in rows if r["scenario"] == "race"], "Race, keeper running (all batches)")
    down = [r for r in rows if r["scenario"] == "keeper-down"]
    if down:
        table(down, "Race, keeper down")


if __name__ == "__main__":
    main()
