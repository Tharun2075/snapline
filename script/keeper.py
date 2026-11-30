#!/usr/bin/env python3
"""Off-chain keeper bot: the baseline Snapline is compared against.

Watches the SAME Base Sepolia MockPair with the SAME rule as Snapline (src/Snapline.sol `_onSync`):
  price = r1 * 1e18 / r0, depth = isqrt(r0 * r1)
  trip when |price - refPrice| * 10000 / refPrice > PRICE_DEVIATION_BPS
         or (refDepth - depth) * 10000 / refDepth > DEPTH_DROP_BPS
  while armed, re-baseline every REFRESH_INTERVAL seconds (origin block time); after the vault is
  un-paused, re-baseline from the current reserves (Snapline does the same from its last observation).
On a trip it calls keeperPause(price, reason) on its own KeeperVault on Unichain Sepolia.

The keeper reads reserves with getReserves() at each tick instead of reading Sync logs: same data, one call.
Poll modes: --poll block (default) = check on every new Base block, head polled every --head-ms;
            --poll 12 = check every 12 seconds (hosted-keeper style cadence).
The pause tx is signed with a cached nonce and gas price (cast mktx) and pushed with eth_sendRawTransaction,
so the send path is as short as a well-built bot's.

Env: KEEPER_ACCOUNT keystore (+ KEEPER_PASSWORD_FILE) or KEEPER_KEY fallback (never printed),
     PAIR_ADDRESS, KEEPER_VAULT_ADDRESS, BASE_SEPOLIA_RPC, UNICHAIN_SEPOLIA_RPC,
     PRICE_DEVIATION_BPS (500), DEPTH_DROP_BPS (3000), REFRESH_INTERVAL (300).
Writes one JSON line per event to --log and the current state to --state (read by keeper_bench.py).
"""
import argparse
import json
import math
import os
import subprocess
import time
import urllib.request

from signer import KEEPER, signer_args

E = os.environ
RPC = {"base": E["BASE_SEPOLIA_RPC"], "uni": E["UNICHAIN_SEPOLIA_RPC"]}
PAIR = E["PAIR_ADDRESS"]
VAULT = E["KEEPER_VAULT_ADDRESS"]
PRICE_BPS = int(E.get("PRICE_DEVIATION_BPS", "500"))
DEPTH_BPS = int(E.get("DEPTH_DROP_BPS", "3000"))
REFRESH = int(E.get("REFRESH_INTERVAL", "300"))
BPS = 10_000
CAST = os.path.expanduser("~/.foundry/bin/cast")
_id = 0


def rpc(chain, method, params):
    global _id
    _id += 1
    body = json.dumps({"jsonrpc": "2.0", "id": _id, "method": method, "params": params}).encode()
    for attempt in range(4):
        try:
            req = urllib.request.Request(RPC[chain], body, {"Content-Type": "application/json",
                                                             "User-Agent": "snapline-keeper"})
            r = json.loads(urllib.request.urlopen(req, timeout=10).read())
            if "error" in r:
                raise RuntimeError(r["error"])
            return r["result"]
        except Exception:
            if attempt == 3:
                raise
            time.sleep(0.3 * (attempt + 1))


def reserves(block_hex):
    r = rpc("base", "eth_call", [{"to": PAIR, "data": "0x0902f1ac"}, block_hex])[2:]
    return int(r[0:64], 16), int(r[64:128], 16)


def observe(r0, r1):
    return (0 if r0 == 0 else r1 * 10**18 // r0), math.isqrt(r0 * r1)


def vault_paused():
    return int(rpc("uni", "eth_call", [{"to": VAULT, "data": "0x5c975abb"}, "latest"]), 16) == 1


class Sender:
    """Signs keeperPause locally with cached nonce/gas and pushes the raw tx."""

    def __init__(self):
        self.addr = subprocess.run([CAST, "wallet", "address", *signer_args(KEEPER)],
                                   capture_output=True, text=True, check=True).stdout.strip()
        self.refresh()

    def refresh(self):
        self.nonce = max(int(rpc("uni", "eth_getTransactionCount", [self.addr, t]), 16) for t in ("pending", "latest"))
        self.gas_price = max(int(rpc("uni", "eth_gasPrice", []), 16) * 2, 10**6)
        self.at = time.time()

    def pause(self, price, reason):
        if time.time() - self.at > 60:
            self.refresh()
        raw = subprocess.run([CAST, "mktx", *signer_args(KEEPER), "--chain", "1301",
                              "--nonce", str(self.nonce), "--gas-limit", "120000",
                              "--gas-price", str(self.gas_price), "--priority-gas-price", str(self.gas_price // 2),
                              VAULT, "keeperPause(uint256,uint8)", str(price), str(reason)],
                             capture_output=True, text=True, check=True).stdout.strip()
        txh = rpc("uni", "eth_sendRawTransaction", [raw])
        self.nonce += 1
        return txh


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--poll", default="block", help="'block' (every new Base block) or seconds, e.g. 12")
    ap.add_argument("--head-ms", type=int, default=250, help="head polling period in block mode")
    ap.add_argument("--log", default="runs/keeper-log.jsonl")  # new runs never touch deployments/
    ap.add_argument("--state", default=".keeper/state.json")
    a = ap.parse_args()
    every = None if a.poll == "block" else float(a.poll)
    sender = Sender()
    os.makedirs(os.path.dirname(a.log) or ".", exist_ok=True)
    logf = open(a.log, "a")

    def log(**kw):
        kw["wall"] = time.time()
        logf.write(json.dumps(kw) + "\n")
        logf.flush()

    st = {"mode": a.poll, "state": "ARMED", "ref_price": 0, "ref_depth": 0, "ref_ts": 0, "block": 0,
          "keeper": sender.addr, "vault": VAULT, "pid": os.getpid()}

    def save():
        st["updated"] = time.time()
        tmp = a.state + ".tmp"
        json.dump(st, open(tmp, "w"))
        os.replace(tmp, a.state)

    def baseline(r0, r1, ts, why):
        p, d = observe(r0, r1)
        st.update(ref_price=p, ref_depth=d, ref_ts=ts)
        log(ev="baseline", why=why, price=p, depth=d, block=st["block"], block_ts=ts)

    if vault_paused():
        st["state"] = "PAUSED"
    head = int(rpc("base", "eth_blockNumber", []), 16)
    blk = rpc("base", "eth_getBlockByNumber", [hex(head), False])
    st["block"] = head
    baseline(*reserves(hex(head)), int(blk["timestamp"], 16), "start")
    log(ev="start", mode=a.poll, keeper=sender.addr, vault=VAULT, price_bps=PRICE_BPS, depth_bps=DEPTH_BPS,
        refresh=REFRESH)
    save()
    last_vault_check, next_tick, tripped_at = 0.0, time.time(), 0.0
    while True:
        try:
            now = time.time()
            # vault state (keeper only needs it to know when the human un-paused): every 1 s
            if st["state"] != "ARMED" and now - last_vault_check > 1.0:
                last_vault_check = now
                p = vault_paused()
                if st["state"] == "TRIPPED" and p:
                    st["state"] = "PAUSED"
                    log(ev="vault_paused_seen")
                elif st["state"] == "TRIPPED" and now - tripped_at > 30:
                    sender.refresh()  # pause did not land: retry once more with fresh nonce/gas
                    tripped_at = now
                    log(ev="retry", tx=sender.pause(st["trip_price"], st["trip_reason"]))
                elif st["state"] == "PAUSED" and not p:
                    st["state"] = "ARMED"
                    h = int(rpc("base", "eth_blockNumber", []), 16)
                    st["block"] = h
                    b = rpc("base", "eth_getBlockByNumber", [hex(h), False])
                    baseline(*reserves(hex(h)), int(b["timestamp"], 16), "unpaused")
                save()
            # tick
            if every is None:
                h = int(rpc("base", "eth_blockNumber", []), 16)
                if h <= st["block"]:
                    time.sleep(a.head_ms / 1000)
                    continue
            else:
                if now < next_tick:
                    time.sleep(min(0.2, next_tick - now))
                    continue
                next_tick += every
                h = int(rpc("base", "eth_blockNumber", []), 16)
            t_seen = time.time()
            st["block"] = h
            if st["state"] != "ARMED":
                continue
            r0, r1 = reserves(hex(h))
            price, depth = observe(r0, r1)
            rp, rd = st["ref_price"], st["ref_depth"]
            move = 0 if rp == 0 else abs(price - rp) * BPS // rp
            drop = 0 if depth >= rd else (rd - depth) * BPS // rd
            reason = (1 if move > PRICE_BPS else 0) | (2 if drop > DEPTH_BPS else 0)
            if reason:
                txh = sender.pause(price, reason)
                tripped_at = time.time()
                st.update(state="TRIPPED", trip_price=price, trip_reason=reason, trip_block=h, trip_tx=txh)
                log(ev="trip", block=h, price=price, depth=depth, move_bps=move, drop_bps=drop, reason=reason,
                    tx=txh, seen_wall=t_seen, sent_wall=tripped_at)
                save()
            else:
                b = None
                if time.time() - st["ref_ts"] >= REFRESH:  # cheap wall-clock pre-check before fetching the block
                    b = rpc("base", "eth_getBlockByNumber", [hex(h), False])
                    ts = int(b["timestamp"], 16)
                    if ts >= st["ref_ts"] + REFRESH and price and depth:
                        baseline(r0, r1, ts, "refresh")
                        save()
        except Exception as ex:  # RPC hiccup: log and keep watching
            log(ev="error", err=str(ex)[-200:])
            time.sleep(1)


if __name__ == "__main__":
    main()
