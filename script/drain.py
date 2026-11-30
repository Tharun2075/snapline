#!/usr/bin/env python3
"""With vs without Snapline: the same multi-step drain against two vaults on Unichain Sepolia.

Both vaults are the same ProtectedVault code holding the same asset. The protected vault is wired to Snapline;
the control vault's authorized reactive sender is 0x...dEaD, so no callback can ever pause it.

Sequence (one attacker account, which deposited DEPOSIT into each vault beforehand):
  t=0  bad-price swap on the Base Sepolia pair (what Snapline watches)
  then STEPS rounds, one per ~second: withdraw(STEP) from the control vault and withdraw(STEP) from the protected
  vault, each with a fixed gas limit so a reverted withdrawal still lands on chain with a tx hash.
Writes a JSON record of every tx with its status, block and timestamp.

Env: SNAPLINE_ACCOUNT keystore (or PRIVATE_KEY as fallback), PAIR_ADDRESS, VAULT_ADDRESS, CONTROL_VAULT_ADDRESS, BASE_SEPOLIA_RPC, UNICHAIN_SEPOLIA_RPC.
"""
import argparse
import json
import os
import time

import latency as L  # same RPC helpers

E = os.environ


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--steps", type=int, default=10)
    ap.add_argument("--step", type=int, default=10 * 10**18)
    ap.add_argument("--out", default="runs/drain-demo.json")
    a = ap.parse_args()
    ctl, prot = E["CONTROL_VAULT_ADDRESS"], E["VAULT_ADDRESS"]
    me = L.subprocess.run(["cast", "wallet", "address", *L.signer_args()],
                          capture_output=True, text=True).stdout.strip()
    bal_sel = "0x70a08231" + me[2:].lower().rjust(64, "0")  # balanceOf(me) on each vault
    rec = {"attacker": me, "control_vault": ctl, "protected_vault": prot, "step_wei": a.step,
           "before": {"control": L.call_u("uni", ctl, bal_sel), "protected": L.call_u("uni", prot, bal_sel),
                      "protected_paused": L.vault_paused(), "snapline_state": L.snap_state()},
           "txs": []}
    assert not rec["before"]["protected_paused"] and rec["before"]["snapline_state"] == L.ARMED, rec["before"]

    r = L.rpc("base", "eth_call", [{"to": L.PAIR, "data": "0x0902f1ac"}, "latest"])[2:]
    r0 = int(r[0:64], 16)
    uni_from = L.head("uni")
    t_swap = time.time()
    sw = L.send("base", L.PAIR, "swapExactIn(bool,uint256,address)", "true", r0 // 10, me)
    rec["swap"] = {"tx": sw, "sent_wall": L.iso(t_swap)}

    # public Unichain RPC is load-balanced and can lag a block: take the highest count it reports
    nonce = max(int(L.rpc("uni", "eth_getTransactionCount", [me, tag]), 16) for tag in ("pending", "latest", "pending"))
    for k in range(a.steps):
        for name, v in (("control", ctl), ("protected", prot)):
            out = L.subprocess.run(["cast", "send", "--async", "--rpc-url", L.RPC["uni"], *L.signer_args(),
                                    "--gas-limit", "150000", "--nonce", str(nonce), v,
                                    "withdraw(uint256)", str(a.step)], capture_output=True, text=True)
            nonce += 1
            txh = out.stdout.strip().split()[-1] if out.returncode == 0 else ""
            rec["txs"].append({"round": k + 1, "vault": name, "tx": txh, "sent_wall": L.iso(time.time()),
                               "err": out.stderr.strip()[-200:] if out.returncode else ""})
        time.sleep(1.0)

    rc, _ = L.wait_receipt("base", sw)
    rec["swap"].update(block=int(rc["blockNumber"], 16), block_ts=L.block_ts("base", rc["blockNumber"]))
    for t in rec["txs"]:
        if not t["tx"]:
            t["status"] = "not sent"
            continue
        rc, _ = L.wait_receipt("uni", t["tx"])
        t.update(status="ok" if rc["status"] == "0x1" else "reverted", block=int(rc["blockNumber"], 16),
                 block_ts=L.block_ts("uni", rc["blockNumber"]))
    # the pause that stopped the protected vault
    lg, _ = L.poll_log("uni", prot, [L.VAULT_PAUSED], uni_from, timeout=60)
    if lg:
        rec["pause"] = {"tx": lg["transactionHash"], "block": int(lg["blockNumber"], 16),
                        "block_ts": L.block_ts("uni", lg["blockNumber"]), "epoch": int(lg["topics"][2], 16)}
    rec["after"] = {"control": L.call_u("uni", ctl, bal_sel), "protected": L.call_u("uni", prot, bal_sel),
                    "protected_paused": L.vault_paused()}
    os.makedirs(os.path.dirname(a.out) or ".", exist_ok=True)
    json.dump(rec, open(a.out, "w"), indent=1)
    for name in ("control", "protected"):
        ok = sum(1 for t in rec["txs"] if t["vault"] == name and t.get("status") == "ok")
        print(f"{name}: {ok}/{a.steps} withdrawals succeeded; balance {rec['before'][name]} -> {rec['after'][name]}")
    print("pause:", rec.get("pause"))


if __name__ == "__main__":
    main()
