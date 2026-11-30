#!/usr/bin/env python3
"""How each guard's cost grows with the number of covered pools (read-only: no txs are sent).

keeper-load: a per-block keeper watching N pools on Base Sepolia. On every new block it reads getReserves()
             for all N pools, either one eth_call per pool (what script/keeper.py does for its one pool) or one
             Multicall3 aggregate3 call. Head is polled every 250 ms, as keeper.py does. Per (N, mode) it records
             requests, RPC errors and how long the check took; "on time" = all N reads answered within 2 s
             with no error. s_between_checks = how stale each pool's view gets (Base Sepolia blocks are 0.2 s,
             measured, so a 250 ms poll sees a new head on nearly every tick). Reads are sequential in per-pool mode, as in keeper.py. Pools: the live MockPair repeated N times (same RPC work as N distinct pools).
react-gas:   gasUsed of every Snapline react() execution on Lasna (receipts read over LASNA_RPC), split into
             "no callback" (a Sync that did not trip) and "callback" (a trip that emitted a pause request),
             plus Lasna eth_gasPrice. Input: reactscan-export-full.json (release data-2026-11-30).
Env: BASE_SEPOLIA_RPC, LASNA_RPC, PAIR_ADDRESS. RPC URLs are never printed or saved.
"""
import argparse
import json
import os
import statistics as st
import time
import urllib.request

E = os.environ
MULTICALL3 = "0xcA11bde05977b3631167028862bE2a173976CA11"
GET_RESERVES = "0x0902f1ac"
_id = 0


class RpcError(Exception):
    pass


def rpc(url, method, params):
    """One JSON-RPC call, no retry: errors are counted by the caller, not hidden."""
    global _id
    _id += 1
    body = json.dumps({"jsonrpc": "2.0", "id": _id, "method": method, "params": params}).encode()
    req = urllib.request.Request(url, body, {"Content-Type": "application/json", "User-Agent": "snapline-bench"})
    try:
        with urllib.request.urlopen(req, timeout=10) as r:
            out = json.loads(r.read())
    except Exception as ex:  # HTTP 429/5xx, timeouts
        raise RpcError(type(ex).__name__ + ": " + str(ex)[:80]) from None
    if "error" in out:
        raise RpcError(str(out["error"])[:120])
    return out["result"]


def aggregate3(pools):
    """ABI-encode Multicall3.aggregate3((address,bool,bytes)[]) with getReserves() on every pool."""
    w = lambda n: format(n, "064x")  # noqa: E731
    n = len(pools)
    head = w(32) + w(n)
    elem_size = 32 * 3 + 32 + 32  # target, allowFailure, offset, len, 4-byte data padded to 32
    offs = "".join(w(32 * n + i * elem_size) for i in range(n))
    body = ""
    for p in pools:
        body += w(int(p, 16)) + w(1) + w(96) + w(4) + GET_RESERVES[2:].ljust(64, "0")
    return "0x82ad56cb" + head + offs + body


def keeper_load(a):
    url = E["BASE_SEPOLIA_RPC"]
    rows = []
    for n in [int(x) for x in a.pools.split(",")]:
        for mode in a.modes.split(","):
            pools = [E["PAIR_ADDRESS"]] * n
            req = err = head_req = 0
            checks, late, skipped = [], 0, 0
            last = int(rpc(url, "eth_blockNumber", []), 16)
            seen = 0
            t_start = time.time()
            t_end = t_start + a.max_s
            while seen < a.blocks and time.time() < t_end:
                time.sleep(0.25)
                head_req += 1
                try:
                    h = int(rpc(url, "eth_blockNumber", []), 16)
                except RpcError:
                    err += 1
                    continue
                if h <= last:
                    continue
                skipped += max(0, h - last - 1)
                last = h
                seen += 1
                t0 = time.time()
                ok = True
                if mode == "multicall":
                    req += 1
                    try:
                        rpc(url, "eth_call", [{"to": MULTICALL3, "data": aggregate3(pools)}, hex(h)])
                    except RpcError:
                        err += 1
                        ok = False
                else:
                    for p in pools:
                        req += 1
                        try:
                            rpc(url, "eth_call", [{"to": p, "data": GET_RESERVES}, hex(h)])
                        except RpcError:
                            err += 1
                            ok = False
                dt = time.time() - t0
                checks.append(dt)
                # on time = all N reads answered within one Base block (2 s) with no RPC error
                if dt > 2.0 or not ok:
                    late += 1
            q = sorted(checks)
            row = {
                "pools": n, "mode": mode, "blocks": seen,
                "check_requests": req, "head_requests": head_req, "rpc_errors": err,
                "check_requests_per_block": round(req / max(seen, 1), 2),
                "check_s_median": round(st.median(q), 3) if q else None,
                "check_s_p95": round(q[min(len(q) - 1, int(0.95 * len(q)))], 3) if q else None,
                "head_blocks_skipped": skipped,
                "s_between_checks": round((time.time() - t_start) / max(seen, 1), 3), "on_time_pct": round(100 * (seen - late) / max(seen, 1), 1),
                "read_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            }
            print(json.dumps(row), flush=True)
            rows.append(row)
    return rows


def react_gas(a):
    url = E["LASNA_RPC"]
    d = json.load(open(a.full))
    out = {"source": "Lasna receipts via eth_getTransactionReceipt; hashes from " + d["source"], "instances": []}
    for inst in d["instances"]:
        g0, g1, miss = [], [], 0
        for x in inst["executions"]:
            try:
                r = rpc(url, "eth_getTransactionReceipt", [x["hash"]])
            except RpcError:
                miss += 1
                continue
            if not r:
                miss += 1
                continue
            (g1 if x.get("callback_count", 0) else g0).append(int(r["gasUsed"], 16))
        s = lambda g: {"n": len(g), "min": min(g), "median": int(st.median(g)), "max": max(g)} if g else {"n": 0}  # noqa: E731
        row = {"instance": inst["instance"], "snapline": inst["snapline"], "no_callback": s(g0),
               "callback": s(g1), "receipts_missing": miss}
        print(json.dumps(row), flush=True)
        out["instances"].append(row)
    out["lasna_gas_price_wei"] = int(rpc(url, "eth_gasPrice", []), 16)
    out["read_at_utc"] = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("mode", choices=["keeper-load", "react-gas"])
    ap.add_argument("--pools", default="1,10,50,100")
    ap.add_argument("--modes", default="per-pool,multicall")
    ap.add_argument("--blocks", type=int, default=30)
    ap.add_argument("--max-s", type=float, default=180)
    ap.add_argument("--full", help="reactscan-export-full.json (react-gas)")
    ap.add_argument("--out", required=True)
    a = ap.parse_args()
    res = keeper_load(a) if a.mode == "keeper-load" else react_gas(a)
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    json.dump(res, open(a.out, "w"), indent=1)


if __name__ == "__main__":
    main()
