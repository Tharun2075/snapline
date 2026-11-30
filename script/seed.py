#!/usr/bin/env python3
"""Print "SEED_PRICE SEED_DEPTH" for the Snapline constructor from the pair's live reserves.

Same math as Snapline._observe: price = r1 * 1e18 / r0, depth = isqrt(r0 * r1).
Usage: python3 script/seed.py <pair> <rpc>   (stdlib only; one eth_call to getReserves())
"""
import json, math, sys, urllib.request

pair, rpc = sys.argv[1], sys.argv[2]
body = json.dumps({"jsonrpc": "2.0", "id": 1, "method": "eth_call",
                   "params": [{"to": pair, "data": "0x0902f1ac"}, "latest"]}).encode()
req = urllib.request.Request(rpc, body, {"Content-Type": "application/json", "User-Agent": "snapline-seed/1"})
out = json.load(urllib.request.urlopen(req, timeout=30))["result"][2:]
r0, r1 = int(out[0:64], 16), int(out[64:128], 16)
if r0 == 0 or r1 == 0:
    sys.exit("pair has empty reserves")
print(r1 * 10**18 // r0, math.isqrt(r0 * r1))
