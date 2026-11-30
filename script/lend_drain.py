#!/usr/bin/env python3
"""Lending-market drain, with vs without Snapline, all on Unichain Sepolia.

Two LendingVaults price collateral (pair token0) from the SPOT reserves of one MockPair and lend token1 up to 75 %
of that value. The protected vault is wired to a Snapline whose origin and destination are both Unichain Sepolia;
the control vault's reactive sender is 0x...dEaD, so nothing but its owner can pause it.

Per run (one attacker account, which is also the deployer and owner of both vaults and the pair):
  1. check Snapline ARMED and the protected vault unpaused; record the fair spot price P0
  2. deposit COLL collateral into each vault
  3. manipulation swap: token1 -> token0 worth half the pool's token1 reserve (price x ~2.25)
  4. ROUNDS rounds, ~1 per second: borrow(CHUNK) from the control vault, then from the protected vault, each with
     a fixed gas limit so a reverted borrow still lands on chain with a tx hash
  5. wait for receipts; find Snapline's TRIPPED log on Lasna (the react tx) and the vault's VaultPaused log
  6. reset: writeOff(attacker) on both vaults (books the debt as the lender's loss), restore the pool to P0 with
     addLiquidity(a0, 0), unpause the protected vault, wait until Snapline is ARMED again
Loss per vault = borrowed - COLL * P0 (debt the collateral can never cover at the fair price).

--worst (RateLimitedLendingVault pair, LENDCAP_* in .env): the worst-case attacker. No pacing and no sizing: right
after the swap, borrowMax() on both vaults every --gap seconds (default 0.3 s, several per 1 s block), so each vault
pays out the most it allows in the swap's own block and in every block after it. Records the outflow per block, the
blocks from swap to pause, and checks protected outflow <= maxBorrowPerBlock * (pause block - swap block + 1).

REAL_POOL=1: the same runs on a pair made by the official Uniswap V2 factory on Unichain Sepolia (REAL_ROUTER for
the swap; see deployments/REAL-POOL.md). LEND_CHAIN=sep does the same on Ethereum Sepolia (12 s blocks).

Env: SNAPLINE_ACCOUNT keystore (or PRIVATE_KEY), LEND_PAIR, LEND_CONTROL, LEND_VAULT, LEND_SNAPLINE,
     UNICHAIN_SEPOLIA_RPC, LASNA_RPC (latency.py also reads BASE_SEPOLIA_RPC).
"""
import argparse
import json
import os
import re
import time

import latency as L  # same RPC and send helpers as drain.py

E = os.environ
CAP = 0
# Real pair (REAL_POOL=1 or LEND_CHAIN=sep, deployments/REAL-POOL.md): made by the official Uniswap V2 factory.
# The swap goes through the official Router02 and the restore is a token0 transfer + pair.sync(), since the
# MockPair calls are not there. Sepolia has 12 s blocks, so the waits for the pause and the re-arm are longer.
SEP = E.get("LEND_CHAIN") == "sep"
REAL = SEP or E.get("REAL_POOL") == "1"
CH = "sep" if SEP else "uni"
CHAIN_NAME = {"sep": "Ethereum Sepolia (11155111)", "uni": "Unichain Sepolia (1301)"}[CH]
ROUTER = E.get("REAL_ROUTER", "")
WAIT = 300 if SEP else 90
# Ethereum Sepolia prices new storage slots far higher than Unichain (a fresh approve() estimates ~129k gas), so the
# 200k/250k limits that fit on Unichain run out of gas there. A Router02 swap needs more than a MockPair swap.
GAS_SW, GAS_B, GAS_TX = ((1_500_000, 1_000_000, 1_500_000) if SEP else
                         (400_000, 200_000, 400_000) if REAL else (250_000, 200_000, 400_000))
PAIR, CTL, PROT, SNAP = E["LEND_PAIR"], E["LEND_CONTROL"], E["LEND_VAULT"], E["LEND_SNAPLINE"]
WAD = 10**18
UINT_MAX = 2**256 - 1
COLL_OF = "0x" + L.subprocess.run(["cast", "sig", "collateralOf(address)"], capture_output=True,
                                 text=True).stdout.strip()[2:]
DEBT_OF = "0x" + L.subprocess.run(["cast", "sig", "debtOf(address)"], capture_output=True,
                                 text=True).stdout.strip()[2:]


def word(a):
    return (hex(a)[2:] if isinstance(a, int) else a[2:].lower()).rjust(64, "0")


def reserves():
    r = L.rpc(CH, "eth_call", [{"to": PAIR, "data": "0x0902f1ac"}, "latest"])[2:]
    return int(r[0:64], 16), int(r[64:128], 16)


def tok(i):
    return "0x" + L.rpc(CH, "eth_call", [{"to": PAIR, "data": ("0x0dfe1681", "0xd21220a7")[i]},
                                            "latest"])[-40:]


def lsnap_state():
    return L.call_u("lasna", SNAP, "0xc19d93fb")  # state()


def paused(v):
    return L.call_u(CH, v, "0x5c975abb") == 1


def debt(v, me):
    return L.call_u(CH, v, DEBT_OF + word(me))


TRANSFER = "0xddf252ad1be2c89b69c2b068fc378daa952ba7f163c4a11628f55a4df523b3ef"


def outflow(rc, v):
    """token1 paid out by vault v in this receipt (ERC20 Transfer from v)."""
    return sum(int(lg["data"], 16) for lg in rc.get("logs", [])
               if lg["topics"] and lg["topics"][0].startswith(TRANSFER) and lg["topics"][1][-40:].lower() == v[2:].lower())


def compact(borrows):
    """worst mode sends ~70 borrows per run: keep every successful one and the first revert of each kind per vault
    (enough to prove the pause and the cap on chain); the counts stay in run[side]["ok"/"reverted"]."""
    seen, out = set(), []
    for b in borrows:
        key = (b["vault"], b["status"])
        if b["status"] == "ok" or key not in seen:
            seen.add(key)
            out.append({k: b[k] for k in ("round", "vault", "tx", "block", "status", "amount") if k in b})
    return out


def send_n(to, nonce, sig, *args, gas=200_000):
    """cast send --async with an explicit nonce and gas limit, so a tx that will revert still lands on chain."""
    out = L.subprocess.run(["cast", "send", "--async", "--rpc-url", L.RPC[CH], *L.signer_args(),
                            "--gas-limit", str(gas), "--nonce", str(nonce), to, sig, *[str(x) for x in args]],
                           capture_output=True, text=True)
    # cast errors can echo the RPC URL (which may carry an API key): redact before it reaches logs or the json
    err = re.sub(r"https?://\S+", "<rpc>", out.stderr.strip())[-200:]
    return (out.stdout.strip().split()[-1], "") if out.returncode == 0 else ("", err)


def mk_n(to, nonce, sig, *args, gas=200_000, gas_price=None):
    """Sign offline (cast mktx) so the worst-case attacker can broadcast with no signing delay after the swap."""
    out = L.subprocess.run(["cast", "mktx", "--rpc-url", L.RPC[CH], *L.signer_args(), "--gas-limit", str(gas),
                            "--gas-price", str(gas_price), "--priority-gas-price", str(gas_price // 2),
                            "--nonce", str(nonce), to, sig, *[str(x) for x in args]], capture_output=True, text=True)
    if out.returncode:
        raise RuntimeError("mktx: " + re.sub(r"https?://\S+", "<rpc>", out.stderr.strip())[-200:])
    return out.stdout.strip().split()[-1]


def pub(raw):
    try:
        return L.rpc(CH, "eth_sendRawTransaction", [raw]), ""
    except Exception as ex:  # noqa: BLE001 - a retried send can say "already known": keep its hash anyway
        h = L.subprocess.run(["cast", "keccak", raw], capture_output=True, text=True).stdout.strip()
        return h, re.sub(r"https?://\S+", "<rpc>", str(ex))[-200:]


NONCE = {}


def next_nonce(me):
    """The public RPC is load-balanced and can lag a block, so nonces are tracked here, never re-read mid-run."""
    if "n" not in NONCE:
        NONCE["n"] = max(int(L.rpc(CH, "eth_getTransactionCount", [me, t]), 16) for t in ("pending", "latest"))
    NONCE["n"] += 1
    return NONCE["n"] - 1


def tx(to, sig, *args):
    """Send with a tracked nonce, wait, require status 1; returns the tx hash."""
    h, err = send_n(to, next_nonce(ME), sig, *args, gas=GAS_TX)
    if not h:
        raise RuntimeError(f"{sig} not sent: {err}")
    rc, _ = L.wait_receipt(CH, h)
    if rc["status"] != "0x1":
        raise RuntimeError(f"{sig} reverted: {h}")
    return h


def swap_call(pump, me, t0, t1):
    """(to, sig, args) of the manipulation swap token1 -> token0: MockPair.swapExactIn, or Router02 on a real pair."""
    if REAL:
        return (ROUTER, "swapExactTokensForTokens(uint256,uint256,address[],address,uint256)",
                (pump, 0, f"[{t1},{t0}]", me, int(time.time()) + 3600))
    return PAIR, "swapExactIn(bool,uint256,address)", ("false", pump, me)


def wait_armed(timeout=300 if SEP else 180):
    t_end = time.time() + timeout
    while time.time() < t_end:
        if lsnap_state() == 0:
            return True
        time.sleep(2)
    return False


def one_run(k, a, me, t0, t1):
    run = {"run": k}
    assert lsnap_state() == 0 and not paused(PROT), "Snapline must be ARMED and the protected vault unpaused"
    for v in (CTL, PROT):  # leftovers from an aborted run
        if debt(v, me) or L.call_u(CH, v, COLL_OF + word(me)):
            tx(v, "writeOff(address)", me)
    r0, r1 = reserves()
    p0 = r1 * WAD // r0
    pump = r1 // 2
    run.update(p0=p0, reserves_before=[r0, r1], coll=a.coll, pump=pump)
    if a.worst:
        run.update(mode="worst-case: borrowMax() on both vaults every %.1f s from the swap on" % a.gap, cap=CAP)
    else:
        run.update(chunk=a.chunk)

    # setup (not part of the attack window): collateral in both vaults, swap input minted and approved
    tx(t0, "mint(address,uint256)", me, 2 * a.coll)
    for v in (CTL, PROT):
        tx(t0, "approve(address,uint256)", v, a.coll)
        tx(v, "depositCollateral(uint256)", a.coll)
    tx(t1, "mint(address,uint256)", me, pump)
    tx(t1, "approve(address,uint256)", ROUTER if REAL else PAIR, pump)
    sw_to, sw_sig, sw_args = swap_call(pump, me, t0, t1)

    if a.worst:  # pre-sign the swap and every borrowMax(), so after the swap nothing waits on keystore decryption
        gp = 3 * int(L.rpc(CH, "eth_gasPrice", []), 16) + 10**6
        raw_sw = mk_n(sw_to, next_nonce(me), sw_sig, *sw_args, gas=GAS_SW, gas_price=gp)
        raws = [(i, name, mk_n(v, next_nonce(me), "borrowMax()", gas=GAS_B, gas_price=gp))
                for i in range(a.rounds) for name, v in (("control", CTL), ("protected", PROT))]
    uni_from, lasna_from = L.head(CH), L.head("lasna")
    t_swap = time.time()
    if a.worst:
        sw, err = pub(raw_sw)
    else:
        sw, err = send_n(sw_to, next_nonce(me), sw_sig, *sw_args, gas=GAS_SW)
    if not sw:
        raise RuntimeError(f"swap not sent: {err}")
    run["swap"] = {"tx": sw, "sent_wall": L.iso(t_swap)}
    borrows = []
    for i, name, raw in (raws if a.worst else []):
        h, err = pub(raw)
        borrows.append({"round": i + 1, "vault": name, "sent_wall": L.iso(time.time()), "tx": h, "err": err})
        if name == "protected":
            time.sleep(a.gap)
    for i in range(0 if a.worst else a.rounds):
        for name, v in (("control", CTL), ("protected", PROT)):
            n = next_nonce(me)
            h, err = send_n(v, n, "borrow(uint256)", a.chunk)
            if not h:
                NONCE["n"] = n  # not sent: reuse the nonce
            borrows.append({"round": i + 1, "vault": name, "sent_wall": L.iso(time.time()), "tx": h, "err": err})
        time.sleep(a.gap)

    rc, _ = L.wait_receipt(CH, sw)
    run["swap"].update(status=int(rc["status"], 16), block=int(rc["blockNumber"], 16),
                       block_ts=L.block_ts(CH, rc["blockNumber"]))
    r0s, r1s = reserves()
    run["spot_after_swap"] = r1s * WAD // r0s
    lg, _ = L.poll_log(CH, PROT, [L.VAULT_PAUSED], uni_from, timeout=WAIT)
    if lg:
        prc, _ = L.wait_receipt(CH, lg["transactionHash"])
        run["pause"] = {"tx": lg["transactionHash"], "status": int(prc["status"], 16),
                        "block": int(lg["blockNumber"], 16), "block_ts": L.block_ts(CH, lg["blockNumber"]),
                        "epoch": int(lg["topics"][2], 16)}
    lg, _ = L.poll_log("lasna", SNAP, [L.TRIPPED], lasna_from, timeout=WAIT)
    if lg:
        rrc, _ = L.wait_receipt("lasna", lg["transactionHash"])
        run["react"] = {"tx": lg["transactionHash"], "status": int(rrc["status"], 16),
                        "block": int(lg["blockNumber"], 16)}
    pause_block = run.get("pause", {}).get("block", UINT_MAX)
    for b in borrows:
        if not b["tx"]:
            b["status"] = "not sent"
            continue
        rc, _ = L.wait_receipt(CH, b["tx"])
        b.update(block=int(rc["blockNumber"], 16), block_ts=L.block_ts(CH, rc["blockNumber"]))
        if rc["status"] == "0x1":
            b["status"] = "ok"
            b["amount"] = outflow(rc, CTL if b["vault"] == "control" else PROT)
        elif b["vault"] == "protected" and b["block"] >= pause_block:
            b["status"] = "reverted: paused"
        else:
            b["status"] = "reverted: over limit" if not a.worst else "reverted: nothing left (limit or block cap)"
    run["borrows"] = compact(borrows) if a.worst else borrows

    fair = a.coll * p0 // WAD
    for name, v in (("control", CTL), ("protected", PROT)):
        d = debt(v, me)
        run[name] = {"borrowed": d, "ok": sum(1 for b in borrows if b["vault"] == name and b["status"] == "ok"),
                     "reverted": sum(1 for b in borrows if b["vault"] == name and b["status"].startswith("rev")),
                     "fair_limit": fair * 7500 // 10_000, "collateral_value": fair, "bad_debt": max(d - fair, 0),
                     "over_fair_limit": max(d - fair * 7500 // 10_000, 0)}
        if a.worst:
            per = {}
            for b in borrows:
                if b["vault"] == name and b.get("amount"):
                    per[b["block"]] = per.get(b["block"], 0) + b["amount"]
            run[name]["per_block"] = {str(k - run["swap"]["block"]): x for k, x in sorted(per.items())}
    if a.worst and "pause" in run:
        w = run["pause"]["block"] - run["swap"]["block"]
        run["window_blocks"] = w
        run["bound"] = CAP * (w + 1)
        run["within_bound"] = run["protected"]["borrowed"] <= run["bound"]

    # reset for the next run
    reset = {"writeoff_control": tx(CTL, "writeOff(address)", me), "writeoff_protected": tx(PROT, "writeOff(address)", me)}
    r0n, r1n = reserves()
    a0 = r1n * WAD // p0 - r0n
    if REAL:  # V2: donate token0 to the pair, then sync() books it into the reserves (and emits Sync)
        tx(t0, "mint(address,uint256)", PAIR, a0)
        reset["restore_price"] = tx(PAIR, "sync()")
    else:
        tx(t0, "mint(address,uint256)", me, a0)
        tx(t0, "approve(address,uint256)", PAIR, a0)
        reset["restore_price"] = tx(PAIR, "addLiquidity(uint256,uint256)", a0, 0)
    for _ in range(15):  # the load-balanced RPC can serve the pre-restore block for a moment
        r0n2, r1n2 = reserves()
        if r0n2 != r0n:
            break
        time.sleep(2)
    r0n, r1n = r0n2, r1n2
    reset["price_after_restore"] = r1n * WAD // r0n
    time.sleep(36 if SEP else 8)  # let Snapline see the restoring Sync before the unpause rebaselines it
    if paused(PROT):
        reset["unpause"] = tx(PROT, "unpause()")
    reset["armed_again"] = wait_armed()
    run["reset"] = reset
    return run


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--rounds", type=int, default=36)
    ap.add_argument("--chunk", type=int, default=10_000 * WAD)
    ap.add_argument("--coll", type=int, default=100 * WAD)
    ap.add_argument("--gap", type=float, default=None, help="seconds between rounds (1.0, or 0.3 with --worst)")
    ap.add_argument("--worst", action="store_true", help="worst-case attacker: borrowMax() on capped vaults")
    ap.add_argument("--out", default=None, help="default runs/lending-{demo,worstcase}.json")
    a = ap.parse_args()
    if a.gap is None:
        a.gap = 0.3 if a.worst else 1.0
    if a.out is None:
        a.out = "runs/lending-%s.json" % ("worstcase" if a.worst else "demo")
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    global CAP
    if a.worst:
        CAP = L.call_u(CH, PROT, "0x" + L.subprocess.run(["cast", "sig", "maxBorrowPerBlock()"],
                                                             capture_output=True, text=True).stdout.strip()[2:])
        assert CAP == L.call_u(CH, CTL, "0x" + L.subprocess.run(
            ["cast", "sig", "maxBorrowPerBlock()"], capture_output=True, text=True).stdout.strip()[2:])
    global ME
    me = ME = L.subprocess.run(["cast", "wallet", "address", *L.signer_args()],
                               capture_output=True, text=True).stdout.strip()
    t0, t1 = tok(0), tok(1)
    rec = {"chain": CHAIN_NAME, "snapline_chain": "Reactive Lasna", "attacker": me, "pair": PAIR,
           "token0": t0, "token1": t1, "control_vault": CTL, "protected_vault": PROT, "snapline": SNAP,
           "ltv_bps": 7500, "runs": []}
    if a.worst:
        rec["max_borrow_per_block"] = CAP
    if os.path.exists(a.out):
        rec["runs"] = json.load(open(a.out)).get("runs", [])
    for _ in range(a.runs):
        k = len(rec["runs"]) + 1
        run = one_run(k, a, me, t0, t1)
        rec["runs"].append(run)
        json.dump(rec, open(a.out, "w"), indent=1)
        c, p = run["control"], run["protected"]
        print(f"run {k}: control borrowed {c['borrowed'] / WAD:.0f} (bad debt {c['bad_debt'] / WAD:.0f}); "
              f"protected borrowed {p['borrowed'] / WAD:.0f} (bad debt {p['bad_debt'] / WAD:.0f}); "
              f"pause {run.get('pause', {}).get('tx', 'none')} window {run.get('window_blocks')} blocks "
              f"bound {run.get('bound', 0) / WAD:.0f}; armed again {run['reset']['armed_again']}",
              flush=True)
        if not run["reset"]["armed_again"]:
            print("Snapline not ARMED after reset; stopping", flush=True)
            break


if __name__ == "__main__":
    main()
