#!/usr/bin/env python3
"""Live swap -> pause latency loops for Snapline (Base Sepolia -> Reactive Lasna -> Unichain Sepolia).

Per loop:
  1. owner un-pauses the vault on Unichain (skipped when it is already unpaused)
  2. wait until Snapline's state() == ARMED (it re-arms from the vault's VaultUnpaused event, feedback hop)
  3. one swapExactIn on the MockPair that moves the price ~20% (direction alternates so the price stays put)
  4. poll the three chains for: swap receipt, Lasna Tripped(originTxHash == swap), Unichain VaultPaused(epoch),
     then wait for Snapline to report PAUSED (VaultPauseSeen) before the next loop
Records chain block timestamps and local wall-clock time when each receipt/log was first seen.

Env: SNAPLINE_ACCOUNT keystore, or PRIVATE_KEY as fallback (sends only, via cast; never printed), PAIR_ADDRESS, SNAPLINE_ADDRESS, VAULT_ADDRESS,
     BASE_SEPOLIA_RPC, LASNA_RPC, UNICHAIN_SEPOLIA_RPC. Args: --loops N (default 20), --out CSV path.
"""
import argparse
import csv
import json
import os
import subprocess
import sys
import time
import urllib.request

from signer import signer_args

TRIPPED = "0xc1ba3562edd5162e552653c87bb6100739a70282c35f972745e1687e5fa88907"
VAULT_PAUSED = "0x72d59f370233fb9b9615c3200e340b7acabce0264cc2fd5b8b6dc09f8908942e"
PAUSE_SEEN = "0x1adec746c2c0d6306e5aeeab624fbf102b9b965b2dab7ce7ee6e557e46c6c9a6"
ARMED, TRIPPED_S, PAUSED = 0, 1, 2
TIMEOUT = 120  # seconds per wait before the loop is counted as failed

E = os.environ
PAIR, SNAP, VAULT = E["PAIR_ADDRESS"], E["SNAPLINE_ADDRESS"], E["VAULT_ADDRESS"]
RPC = {"base": E["BASE_SEPOLIA_RPC"], "lasna": E["LASNA_RPC"], "uni": E["UNICHAIN_SEPOLIA_RPC"],
       "sep": E.get("SEPOLIA_RPC", "https://ethereum-sepolia-rpc.publicnode.com")}
_id = 0


def rpc(chain, method, params):
    global _id
    _id += 1
    body = json.dumps({"jsonrpc": "2.0", "id": _id, "method": method, "params": params}).encode()
    for attempt in range(5):
        try:
            req = urllib.request.Request(RPC[chain], body, {"Content-Type": "application/json",
                                                             "User-Agent": "snapline-latency"})
            r = json.loads(urllib.request.urlopen(req, timeout=20).read())
            if "error" in r:
                raise RuntimeError(r["error"])
            return r["result"]
        except Exception as ex:  # transient RPC trouble: back off and retry
            if attempt == 4:
                raise
            time.sleep(1 + attempt)


def call_u(chain, to, data):
    return int(rpc(chain, "eth_call", [{"to": to, "data": data}, "latest"]), 16)


def snap_state():
    return call_u("lasna", SNAP, "0xc19d93fb")  # state()


def snap_epoch():
    return call_u("lasna", SNAP, "0x900cf0cf")  # epoch()


def vault_paused():
    return call_u("uni", VAULT, "0x5c975abb") == 1  # paused()


def block_ts(chain, num_hex):
    return int(rpc(chain, "eth_getBlockByNumber", [num_hex, False])["timestamp"], 16)


def head(chain):
    return int(rpc(chain, "eth_blockNumber", []), 16)


def send(chain, to, sig, *args):
    """cast send --async: returns the tx hash at once so wall-clock starts at submission."""
    cmd = ["cast", "send", "--async", "--rpc-url", RPC[chain], *signer_args(), to, sig,
           *[str(a) for a in args]]
    out = subprocess.run(cmd, capture_output=True, text=True)
    if out.returncode != 0:
        raise RuntimeError(f"cast send {sig} failed: {out.stderr.strip()[-300:]}")
    return out.stdout.strip().split()[-1]


def wait_receipt(chain, txh, timeout=TIMEOUT):
    t_end = time.time() + timeout
    while time.time() < t_end:
        r = rpc(chain, "eth_getTransactionReceipt", [txh])
        if r:
            return r, time.time()
        time.sleep(0.25)
    raise TimeoutError(f"no receipt for {txh} on {chain}")


def poll_log(chain, addr, topics, from_block, match=None, timeout=TIMEOUT):
    t_end = time.time() + timeout
    while time.time() < t_end:
        logs = rpc(chain, "eth_getLogs", [{"address": addr, "topics": topics, "fromBlock": hex(from_block),
                                           "toBlock": "latest"}])
        for lg in logs:
            if match is None or match(lg):
                return lg, time.time()
        time.sleep(0.4)
    return None, None


def wait_state(want, timeout=TIMEOUT):
    t_end = time.time() + timeout
    while time.time() < t_end:
        if snap_state() == want:
            return True
        time.sleep(1)
    return False


def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%S", time.gmtime(t)) + f".{int((t % 1) * 1000):03d}Z"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--loops", type=int, default=20)
    ap.add_argument("--out", default="deployments/latency.csv")
    ap.add_argument("--close", action="store_true",
                    help="only un-pause the vault and wait for ARMED (closes the last loop's cycle)")
    ap.add_argument("--start-dir", type=int, default=1, help="1: first swap sells token1 (price up)")
    a = ap.parse_args()
    if a.close:
        if vault_paused():
            wait_receipt("uni", send("uni", VAULT, "unpause()"))
        ok = wait_state(ARMED)
        print(f"close: Snapline state {snap_state()} ({'ARMED' if ok else 'not ARMED'})")
        sys.exit(0 if ok else 1)

    me = subprocess.run(["cast", "wallet", "address", *signer_args()], capture_output=True,
                        text=True).stdout.strip()
    t0 = "0x" + rpc("base", "eth_call", [{"to": PAIR, "data": "0x0dfe1681"}, "latest"])[-40:]  # token0()
    t1 = "0x" + rpc("base", "eth_call", [{"to": PAIR, "data": "0xd21220a7"}, "latest"])[-40:]  # token1()
    # One-time setup: plenty of test tokens and unlimited approvals (TestToken.mint is a public faucet).
    for tok in (t0, t1):
        bal = call_u("base", tok, "0x70a08231" + me[2:].lower().rjust(64, "0"))
        if bal < 10**26:
            wait_receipt("base", send("base", tok, "mint(address,uint256)", me, 10**27))
        allow = call_u("base", tok, "0xdd62ed3e" + me[2:].lower().rjust(64, "0") + PAIR[2:].lower().rjust(64, "0"))
        if allow < 10**30:
            wait_receipt("base", send("base", tok, "approve(address,uint256)", PAIR, 2**256 - 1))

    fields = ["loop", "status", "direction", "amount_in_wei", "unpause_tx", "rearm_seen_wall", "rearm_called",
              "swap_tx", "swap_block", "swap_block_ts", "swap_sent_wall", "swap_receipt_wall",
              "react_tx", "react_block", "react_block_ts", "react_seen_wall", "epoch",
              "pause_tx", "pause_block", "pause_block_ts", "pause_seen_wall",
              "chain_latency_s", "wall_latency_s", "note"]
    new = not os.path.exists(a.out)
    f = open(a.out, "a", newline="")
    w = csv.DictWriter(f, fieldnames=fields)
    if new:
        w.writeheader()
    start_loop = 1
    if not new:
        with open(a.out) as rf:
            start_loop = sum(1 for _ in rf)  # header + rows -> next loop number
    direction = a.start_dir
    for i in range(start_loop, start_loop + a.loops):
        row = {k: "" for k in fields}
        row["loop"] = i
        row["rearm_called"] = "no"
        try:
            # 1-2. un-pause and wait for the feedback re-arm
            if vault_paused():
                ut = send("uni", VAULT, "unpause()")
                wait_receipt("uni", ut)
                row["unpause_tx"] = ut
            st = snap_state()
            if st == TRIPPED_S:  # a trip the vault never confirmed: close it by hand (owner-only rearm)
                wait_receipt("lasna", send("lasna", SNAP, "rearm()"))
                row["rearm_called"] = "yes"
            if not wait_state(ARMED):
                raise RuntimeError(f"Snapline did not re-arm (state {snap_state()})")
            row["rearm_seen_wall"] = iso(time.time())
            time.sleep(2)  # let the Rearmed baseline settle before the swap

            # 3. the tripping swap: 10% of the input-side reserve (~20% price move), alternate direction
            r = rpc("base", "eth_call", [{"to": PAIR, "data": "0x0902f1ac"}, "latest"])[2:]
            r0, r1 = int(r[0:64], 16), int(r[64:128], 16)
            zero_for_one = direction == 0
            amt = (r0 if zero_for_one else r1) // 10
            row["direction"] = "token0->token1" if zero_for_one else "token1->token0"
            row["amount_in_wei"] = amt
            epoch_before = snap_epoch()
            lasna_from, uni_from = head("lasna"), head("uni")
            t_sent = time.time()
            sw = send("base", PAIR, "swapExactIn(bool,uint256,address)", str(zero_for_one).lower(), amt, me)
            rc, t_rc = wait_receipt("base", sw)
            if rc["status"] != "0x1":
                raise RuntimeError("swap reverted")
            row.update(swap_tx=sw, swap_block=int(rc["blockNumber"], 16),
                       swap_block_ts=block_ts("base", rc["blockNumber"]),
                       swap_sent_wall=iso(t_sent), swap_receipt_wall=iso(t_rc))
            direction ^= 1

            # 4. Lasna react() that tripped on this swap (originTxHash is the 5th data word)
            want = sw[2:].lower()
            lg, t_rx = poll_log("lasna", SNAP, [TRIPPED], lasna_from,
                                lambda l: l["data"][2 + 64 * 3: 2 + 64 * 4].lower() == want)
            if not lg:
                raise RuntimeError("no Tripped log on Lasna for this swap")
            ep = int(lg["topics"][1], 16)
            row.update(react_tx=lg["transactionHash"], react_block=int(lg["blockNumber"], 16),
                       react_block_ts=block_ts("lasna", lg["blockNumber"]), react_seen_wall=iso(t_rx), epoch=ep)
            if ep <= epoch_before:
                row["note"] += f"epoch did not advance ({epoch_before}->{ep}); "
            # Unichain callback pause for that epoch
            lg2, t_px = poll_log("uni", VAULT, [VAULT_PAUSED, None, "0x" + format(ep, "064x")], uni_from)
            if not lg2:
                raise RuntimeError(f"no VaultPaused(epoch {ep}) on Unichain")
            row.update(pause_tx=lg2["transactionHash"], pause_block=int(lg2["blockNumber"], 16),
                       pause_block_ts=block_ts("uni", lg2["blockNumber"]), pause_seen_wall=iso(t_px))
            row["chain_latency_s"] = row["pause_block_ts"] - row["swap_block_ts"]
            row["wall_latency_s"] = round(t_px - t_sent, 2)
            row["status"] = "ok"
            # feedback hop: wait for PAUSED so the next un-pause re-arms cleanly
            # A loop counts as ok only with the full ARMED -> TRIPPED -> PAUSED cycle (the next loop's
            # rearm_seen_wall, or --close for the last loop, records PAUSED -> ARMED).
            if not wait_state(PAUSED):
                row["status"] = "fail"
                row["note"] += "Snapline not PAUSED within timeout (feedback hop missing); "
        except Exception as ex:
            row["status"] = "fail"
            row["note"] += str(ex)[:200]
        w.writerow(row)
        f.flush()
        print(f"loop {i}: {row['status']} chain={row['chain_latency_s']}s wall={row['wall_latency_s']}s "
              f"epoch={row['epoch']} {row['note']}", flush=True)
    f.close()


if __name__ == "__main__":
    sys.exit(main())
