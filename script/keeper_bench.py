#!/usr/bin/env python3
"""Snapline vs off-chain keeper, on the SAME swap.

latency: per loop one tripping swap on the Base Sepolia MockPair; time swap -> VaultPaused on the
         Snapline-protected vault and swap -> VaultPaused on the keeper vault (Unichain Sepolia), both by block
         timestamp and by local wall clock (first time this script saw the log). Rows go to --out CSV.
race:    per run one tripping swap, and from the same instant t=0 the attacker withdraws STEP from the control,
         Snapline-protected and keeper-protected vaults every second for ROUNDS rounds (order rotates each round).
         All withdrawals are signed before t=0 with fixed nonces, so the attacker's send path is as fast as it
         can be. Loss per vault = attacker's vault balance before - after. Between runs: owner un-pauses (the human
         path) and the attacker tops the three balances back up to DEPOSIT.

Before every loop/run: Lasna check of Snapline's debt and balance (coverDebt() when debt > 0, top-up when the
balance is low); the tx hashes go to --events.
Env: SNAPLINE_ACCOUNT keystore or PRIVATE_KEY fallback (never printed), .env addresses, KEEPER_VAULT_ADDRESS. The keeper daemon (script/keeper-run.sh)
must be running; its state file tells us its mode and when it is armed.
"""
import argparse
import csv
import json
import os
import subprocess
import sys
import threading
import time

sys.path.insert(0, os.path.dirname(__file__))
import latency as L  # noqa: E402  (rpc, call_u, send, wait_receipt, poll_log, ...)

E = os.environ
CAST = os.path.expanduser("~/.foundry/bin/cast")
KVAULT = E["KEEPER_VAULT_ADDRESS"]
CONTROL = E["CONTROL_VAULT_ADDRESS"]
ASSET = "0x218A48C35FC4A5Dc865B2d864f69777B0f22c96e"  # svUSD on Unichain Sepolia (all three vaults)
SYSTEM = "0x8888888888888888888888888888888888888888"  # Lasna system contract: debt(address)
MIN_LASNA_BAL = 5 * 10**17  # top up below 0.5 REACT
TOPUP = "1ether"
STATE = ".keeper/state.json"
EV = None


def log(**kw):
    kw["wall"] = time.time()
    EV.write(json.dumps(kw) + "\n")
    EV.flush()
    print(json.dumps(kw), flush=True)


def me():
    return subprocess.run([CAST, "wallet", "address", *L.signer_args()], capture_output=True,
                          text=True, check=True).stdout.strip()


def bal_of(token, who):
    return L.call_u("uni", token, "0x70a08231" + who[2:].lower().rjust(64, "0"))


def paused(v):
    return L.call_u("uni", v, "0x5c975abb") == 1


def lasna_check(tag):
    debt = int(subprocess.run([CAST, "call", SYSTEM, "debt(address)(uint256)", L.SNAP, "--rpc-url", L.RPC["lasna"]],
                              capture_output=True, text=True, check=True).stdout.split()[0])
    bal = int(L.rpc("lasna", "eth_getBalance", [L.SNAP, "latest"]), 16)
    rec = {"ev": "lasna_check", "tag": tag, "debt_wei": debt, "balance_wei": bal}
    if bal < MIN_LASNA_BAL or bal < debt:
        out = subprocess.run([CAST, "send", "--async", "--rpc-url", L.RPC["lasna"], *L.signer_args(),
                              "--value", TOPUP, L.SNAP], capture_output=True, text=True)
        rec["topup_tx"] = out.stdout.strip().split()[-1] if out.returncode == 0 else "failed"
        if out.returncode == 0:
            L.wait_receipt("lasna", rec["topup_tx"])
    if debt > 0:
        txh = L.send("lasna", L.SNAP, "coverDebt()")
        L.wait_receipt("lasna", txh)
        rec["cover_tx"] = txh
    log(**rec)


def keeper_state():
    try:
        return json.load(open(STATE))
    except Exception:
        return {}


def send_retry(chain, to, sig, *args):
    """L.send with retries: a just-mined tx can leave the node's pending nonce one behind ("nonce too low")."""
    for attempt in range(4):
        try:
            return L.send(chain, to, sig, *args)
        except RuntimeError as ex:
            if attempt == 3 or "nonce" not in str(ex):
                raise
            time.sleep(2)


NO_KEEPER = False


def reset(tag):
    """Human path: owner un-pauses both protected vaults; wait for Snapline ARMED and the keeper re-armed."""
    lasna_check(tag)
    t_unpause = time.time()
    if not paused(KVAULT):
        t_unpause = 0  # keeper vault already live: an ARMED keeper needs no fresh state write
    for v in (L.VAULT, KVAULT):
        if paused(v):
            txh = send_retry("uni", v, "unpause()")
            L.wait_receipt("uni", txh)
            log(ev="unpause", tag=tag, vault=v, tx=txh)
    if L.snap_state() == L.TRIPPED_S:
        txh = send_retry("lasna", L.SNAP, "rearm()")
        L.wait_receipt("lasna", txh)
        log(ev="rearm", tag=tag, tx=txh)
    if not L.wait_state(L.ARMED):
        raise RuntimeError(f"Snapline did not re-arm (state {L.snap_state()})")
    if NO_KEEPER:  # keeper-outage run: refuse if a keeper daemon is still alive, skip the keeper re-arm wait
        if subprocess.run(["pgrep", "-f", "script/keeper.py --poll"], capture_output=True).returncode == 0:
            raise RuntimeError("--no-keeper but a keeper.py process is running")
        time.sleep(3)
        return {"mode": "down"}
    t_end = time.time() + 60
    while time.time() < t_end:
        ks = keeper_state()
        if ks.get("state") == "ARMED" and (ks.get("updated", 0) >= t_unpause or ks.get("trip_block") is None):
            break
        time.sleep(0.5)
    else:
        raise RuntimeError(f"keeper not ARMED: {keeper_state().get('state')}")
    time.sleep(3)  # both baselines settle on the same reserves
    return keeper_state()


def reserves():
    r = L.rpc("base", "eth_call", [{"to": L.PAIR, "data": "0x0902f1ac"}, "latest"])[2:]
    return int(r[0:64], 16), int(r[64:128], 16)


def swap(direction, who):
    r0, r1 = reserves()
    zfo = direction == 0
    amt = (r0 if zfo else r1) // 10
    t_sent = time.time()
    txh = L.send("base", L.PAIR, "swapExactIn(bool,uint256,address)", str(zfo).lower(), amt, who)
    return txh, t_sent, ("token0->token1" if zfo else "token1->token0"), amt


def first_pause(vault, from_block, out, key):
    lg, t_seen = L.poll_log("uni", vault, [L.VAULT_PAUSED], from_block)
    out[key] = (lg, t_seen)


def run_latency(a, who):
    fields = ["loop", "keeper_mode", "status", "direction", "amount_in_wei", "swap_tx", "swap_block", "swap_block_ts",
              "swap_sent_wall", "snap_pause_tx", "snap_pause_block", "snap_pause_block_ts", "snap_chain_s",
              "snap_wall_s", "keeper_pause_tx", "keeper_pause_block", "keeper_pause_block_ts", "keeper_chain_s",
              "keeper_wall_s", "keeper_trip_base_block", "note"]
    new = not os.path.exists(a.out)
    f = open(a.out, "a", newline="")
    w = csv.DictWriter(f, fieldnames=fields)
    if new:
        w.writeheader()
    start = 1 if new else sum(1 for _ in open(a.out))
    direction = a.start_dir
    for i in range(start, start + a.loops):
        row = {k: "" for k in fields}
        row["loop"] = i
        try:
            ks = reset(f"latency-{i}")
            row["keeper_mode"] = ks.get("mode")
            uni_from = L.head("uni")
            txh, t_sent, row["direction"], row["amount_in_wei"] = swap(direction, who)
            direction ^= 1
            got = {}
            th = [threading.Thread(target=first_pause, args=(v, uni_from, got, k))
                  for v, k in ((L.VAULT, "snap"), (KVAULT, "keeper"))]
            [t.start() for t in th]
            rc, _ = L.wait_receipt("base", txh)
            if rc["status"] != "0x1":
                raise RuntimeError("swap reverted")
            sb_ts = L.block_ts("base", rc["blockNumber"])
            row.update(swap_tx=txh, swap_block=int(rc["blockNumber"], 16), swap_block_ts=sb_ts,
                       swap_sent_wall=L.iso(t_sent))
            [t.join() for t in th]
            ok = True
            for k in ("snap", "keeper"):
                lg, t_seen = got.get(k, (None, None))
                if not lg:
                    ok = False
                    row["note"] += f"no {k} pause; "
                    continue
                pts = L.block_ts("uni", lg["blockNumber"])
                row.update({f"{k}_pause_tx": lg["transactionHash"], f"{k}_pause_block": int(lg["blockNumber"], 16),
                            f"{k}_pause_block_ts": pts, f"{k}_chain_s": pts - sb_ts,
                            f"{k}_wall_s": round(t_seen - t_sent, 2)})
            row["keeper_trip_base_block"] = keeper_state().get("trip_block", "")
            row["status"] = "ok" if ok else "partial"
            if not L.wait_state(L.PAUSED, timeout=60):
                row["note"] += "Snapline did not reach PAUSED; "
        except Exception as ex:
            row["status"] = "fail"
            row["note"] += str(ex)[-200:]
        w.writerow(row)
        f.flush()
        print(f"loop {i}: {row['status']} snap {row['snap_chain_s']}s/{row['snap_wall_s']}s "
              f"keeper {row['keeper_chain_s']}s/{row['keeper_wall_s']}s {row['note']}", flush=True)


def ensure_deposits(who, target):
    if bal_of(ASSET, who) < 10**24:
        L.wait_receipt("uni", send_retry("uni", ASSET, "mint(address,uint256)", who, 10**25))
    for v in (CONTROL, L.VAULT, KVAULT):
        allow = L.call_u("uni", ASSET, "0xdd62ed3e" + who[2:].lower().rjust(64, "0") + v[2:].lower().rjust(64, "0"))
        if allow < 10**30:
            L.wait_receipt("uni", send_retry("uni", ASSET, "approve(address,uint256)", v, 2**256 - 1))
        have = bal_of(v, who)
        if have < target:
            txh = send_retry("uni", v, "deposit(uint256)", target - have)
            rc, _ = L.wait_receipt("uni", txh)
            log(ev="deposit", vault=v, amount=target - have, tx=txh, status=rc["status"])


def run_race(a, who):
    names = {CONTROL: "control", L.VAULT: "snapline", KVAULT: "keeper"}
    out = []
    direction = a.start_dir
    for n in range(1, a.runs + 1):
        rec = {"run": n, "deposit": a.deposit, "step": a.step, "rounds": a.rounds, "txs": [], "note": ""}
        ks = reset(f"race-{n}")
        rec["keeper_mode"] = ks.get("mode")
        ensure_deposits(who, a.deposit)
        rec["before"] = {names[v]: bal_of(v, who) for v in names}
        # pre-sign every withdrawal: nonces nonce0.., order rotates each round
        nonce = max(int(L.rpc("uni", "eth_getTransactionCount", [who, t]), 16) for t in ("pending", "latest"))
        gp = max(int(L.rpc("uni", "eth_gasPrice", []), 16) * 2, 10**6)
        order = list(names)
        signed = []
        for k in range(a.rounds):
            rot = order[k % 3:] + order[:k % 3]
            for v in rot:
                raw = subprocess.run([CAST, "mktx", *L.signer_args(), "--chain", "1301", "--nonce",
                                      str(nonce), "--gas-limit", "150000", "--gas-price", str(gp),
                                      "--priority-gas-price", str(gp // 2), v, "withdraw(uint256)", str(a.step)],
                                     capture_output=True, text=True, check=True).stdout.strip()
                signed.append((k + 1, v, nonce, raw))
                nonce += 1
        uni_from = L.head("uni")
        sw = {}
        t0 = time.time()
        swt = threading.Thread(target=lambda: sw.update(zip(("tx", "sent", "dir", "amt"), swap(direction, who))))
        swt.start()
        direction ^= 1
        for k in range(a.rounds):
            target = t0 + k * a.interval
            while time.time() < target:
                time.sleep(0.01)
            for rnd, v, nn, raw in signed[k * 3:(k + 1) * 3]:
                ts = time.time()
                try:
                    txh = L.rpc("uni", "eth_sendRawTransaction", [raw])
                except Exception as ex:
                    txh = f"send-error:{str(ex)[-80:]}"
                rec["txs"].append({"round": rnd, "vault": names[v], "nonce": nn, "tx": txh, "t": round(ts - t0, 3)})
        swt.join()
        rec["swap_tx"], rec["direction"] = sw.get("tx"), sw.get("dir")
        for t in rec["txs"]:
            if t["tx"].startswith("0x"):
                try:
                    r, _ = L.wait_receipt("uni", t["tx"])
                    t["status"], t["block"] = ("ok" if r["status"] == "0x1" else "reverted"), int(r["blockNumber"], 16)
                except Exception as ex:
                    t["status"] = f"no-receipt {str(ex)[-60:]}"
        for v, k in ((L.VAULT, "snap"), (KVAULT, "keeper")):
            lg, _ = L.poll_log("uni", v, [L.VAULT_PAUSED], uni_from, timeout=20 if NO_KEEPER and v == KVAULT else 60)
            rec[f"{k}_pause_tx"] = lg["transactionHash"] if lg else None
            rec[f"{k}_pause_block"] = int(lg["blockNumber"], 16) if lg else None
        rec["after"] = {names[v]: bal_of(v, who) for v in names}
        rec["lost"] = {k: rec["before"][k] - rec["after"][k] for k in rec["before"]}
        rec["ok_withdrawals"] = {nm: sum(1 for t in rec["txs"] if t["vault"] == nm and t.get("status") == "ok")
                                 for nm in names.values()}
        out.append(rec)
        json.dump(out, open(a.race_out, "w"), indent=1)
        print(f"race {n}: lost {[(k, v / 1e18) for k, v in rec['lost'].items()]} ok {rec['ok_withdrawals']}",
              flush=True)
        L.wait_state(L.PAUSED, timeout=60)


def main():
    global EV, NO_KEEPER
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["latency", "race"])
    ap.add_argument("--loops", type=int, default=10)
    ap.add_argument("--out", default="deployments/keeper-latency.csv")
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--deposit", type=int, default=100 * 10**18)
    ap.add_argument("--step", type=int, default=10 * 10**18)
    ap.add_argument("--rounds", type=int, default=10)
    ap.add_argument("--interval", type=float, default=1.0)
    ap.add_argument("--race-out", default="runs/keeper-race.json")
    ap.add_argument("--events", default="runs/keeper-bench-events.jsonl")
    ap.add_argument("--start-dir", type=int, default=1)
    ap.add_argument("--no-keeper", action="store_true", help="keeper-outage run: no keeper daemon may be running")
    a = ap.parse_args()
    NO_KEEPER = a.no_keeper
    for f in (a.events, a.race_out):  # new runs go to runs/, never over the committed deployments/ data
        os.makedirs(os.path.dirname(f) or ".", exist_ok=True)
    EV = open(a.events, "a")
    who = me()
    if a.mode == "latency":
        run_latency(a, who)
    else:
        run_race(a, who)


if __name__ == "__main__":
    main()
