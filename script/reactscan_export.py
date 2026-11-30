#!/usr/bin/env python3
"""Export Snapline's reactive executions from Reactscan into deployments/reactscan-export.json.

Reads the public Reactscan API that the explorer page itself uses
(https://lasna-api.reactscan.net/reactive/transactions?contract=<addr>&page=<n>), pages through every
reactive execution of each Snapline instance and writes, per instance: total, success / failed counts,
callbacks emitted, the Lasna debt at read time, and every execution (tx hash, block, timestamp, status,
callback_count). The README cites this file instead of a hand reading of the explorer.

Stdlib only. Usage: python3 script/reactscan_export.py [--out deployments/reactscan-export.json] [--full FILE]
--out keeps the counts plus every execution that sent a callback (small enough for the repo);
--full also writes every execution (published as a release asset, data-2026-11-30).
Instances come from deployments/testnet.json (v1) and deployments/testnet-v2.json (v2), if present.
"""
import argparse
import json
import os
import sys
import time
import urllib.request

API = "https://lasna-api.reactscan.net/reactive/transactions"
EXPLORER = "https://lasna.reactscan.net/address/{}?screen=reactive_executions"
LASNA_RPC = os.environ.get("LASNA_RPC", "https://lasna-rpc.rnk.dev/")
SYSTEM = "0x8888888888888888888888888888888888888888"  # Lasna system contract (AbstractReactive.SYSTEM)
UA = {"User-Agent": "snapline-reactscan-export/1", "Content-Type": "application/json"}


def get(url, body=None):
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, body, UA)
            return json.load(urllib.request.urlopen(req, timeout=30))
        except Exception:  # transient explorer/RPC errors: back off and retry
            if attempt == 3:
                raise
            time.sleep(2 * (attempt + 1))


def debt(addr):
    """debt(address) on the Reactive system contract; None if the call fails."""
    data = "0x9b6c56ec" + addr[2:].lower().rjust(64, "0")  # bytes4(keccak256("debt(address)"))
    body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "eth_call",
                       "params": [{"to": SYSTEM, "data": data}, "latest"]}).encode()
    res = get(LASNA_RPC, body).get("result")
    return int(res, 16) if res and res != "0x" else None


def executions(contract):
    rows, page = [], 1
    while True:
        d = get(f"{API}?contract={contract}&page={page}")
        txs = d.get("transactions") or []
        rows += txs
        total = int(d.get("pagination", {}).get("total", len(rows)))
        if not txs or len(rows) >= total:
            return rows, total
        page += 1


def instance(name, contract):
    rows, total = executions(contract)
    keep = [{"hash": t["hash"], "block": int(t["block_number"]), "timestamp": int(t["block_timestamp"]),
             "status": t["status"], "callback_count": int(t.get("callback_count") or 0)} for t in rows]
    keep.sort(key=lambda r: r["block"])
    ok = sum(r["status"] == "success" for r in keep)
    return {
        "instance": name,
        "snapline": contract,
        "explorer": EXPLORER.format(contract),
        "total": total,
        "exported": len(keep),
        "success": ok,
        "failed": len(keep) - ok,
        "callbacks": sum(r["callback_count"] for r in keep),
        "debt_wei": debt(contract),
        "executions": keep,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="deployments/reactscan-export.json")
    ap.add_argument("--full")
    a = ap.parse_args()
    out = {"source": API, "read_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()), "instances": []}
    for name, path in (("v1", "deployments/testnet.json"), ("v2", "deployments/testnet-v2.json"),
                       ("lending-demo", "deployments/lending-demo.json")):
        if not os.path.exists(path):
            continue
        d = json.load(open(path))
        addr = d["snapline"] if name == "lending-demo" else d["reactiveLasna"]["snapline"]["address"]
        inst = instance(name, addr)
        out["instances"].append(inst)
        print(f"{name} {addr}: {inst['total']} react() runs, {inst['success']} success, "
              f"{inst['failed']} failed, {inst['callbacks']} callbacks, debt {inst['debt_wei']} wei")
    if a.full:
        with open(a.full, "w") as f:
            json.dump(out, f, indent=2)
            f.write("\n")
        print(f"wrote {a.full}")
    for i in out["instances"]:
        i["executions_with_callbacks"] = [r for r in i.pop("executions") if r["callback_count"]]
    out["full_list"] = "https://github.com/Tharun2075/snapline/releases/tag/data-2026-11-30 (reactscan-export-full.json)"
    with open(a.out, "w") as f:
        json.dump(out, f, indent=1)
        f.write("\n")
    print(f"wrote {a.out}")
    return 0 if all(i["exported"] == i["total"] for i in out["instances"]) else 1


if __name__ == "__main__":
    sys.exit(main())
