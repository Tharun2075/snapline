# Snapline swap -> pause latency (live testnets, 2026-11-29)

Swap on MockPair (Base Sepolia) -> Snapline `react()` (Lasna) -> `pause()` on ProtectedVault (Unichain Sepolia).
Raw rows, every hash: `latency.csv`. Method: `script/latency.py` (README "Latency").

loops 24, ok 23, failed 1, `rearm()` called 0. Chain clock: 16 loops at 2 s, 7 at 3 s.
| measure (s), n=23 | min | median | p95 | max |
|---|---|---|---|---|
| chain: pause block ts - swap block ts | 2 | 2 | 3 | 3 |
| wall: swap sent -> pause log seen | 3.83 | 5.21 | 6.03 | 6.20 |
| wall hop 1: Base inclusion | 1.18 | 1.21 | 1.25 | 1.31 |
| wall hop 2: to Lasna react | 0.48 | 1.17 | 1.90 | 2.50 |
| wall hop 3: to Unichain pause | 1.49 | 2.35 | 3.25 | 3.29 |

p95 is nearest-rank (22nd of 23). Block times are whole seconds and sequencer clocks skew (Lasna is often
stamped 1 s before Base): read chain numbers +-1-2 s. Wall clock includes our 0.25-0.4 s polling: an upper bound.

## First 10 ok loops

| loop | swap (Base) | react (Lasna) | pause (Unichain) | chain s | wall s |
|---|---|---|---|---|---|
| 2 | [bcaa18](https://sepolia.basescan.org/tx/0xbcaa1849ee2a67d6801762f761428ec23ef2ac88f53c57099cdd2d04696044ab) | [e6d8b8](https://lasna.reactscan.net/tx/0xe6d8b8ad0b0ef8fec6e3ea9b2526373c02d31b42508fdb5440df14f374145232) | [d94634](https://sepolia.uniscan.xyz/tx/0xd9463451f5f7231b82352c93345250e38f4a34805edded1ed1d153b944c5cfb9) | 2 | 5.41 |
| 3 | [f3adcb](https://sepolia.basescan.org/tx/0xf3adcba96a40f319565507dae349e240aad970aab800c8750fe2b1bce5d28e4f) | [d4c49a](https://lasna.reactscan.net/tx/0xd4c49a92b6933817cfa40ddf666dff24248b0820cb372643f50c7ac2522bf09a) | [ff3ff1](https://sepolia.uniscan.xyz/tx/0xff3ff189e23398fb119b97bbfdea85812234ef3faec6ddf79d4b62c59f27d65c) | 2 | 5.59 |
| 4 | [2b516e](https://sepolia.basescan.org/tx/0x2b516e5abd499db5a613d9ee6d2d5a41ccafbdb56486aab5926ea2a5f9faaaa9) | [afb9aa](https://lasna.reactscan.net/tx/0xafb9aabcbf589c3440bbf0bb97625a318090874128ad193fa79f7c4c73ece1dd) | [552226](https://sepolia.uniscan.xyz/tx/0x5522261d902b8c375185e576f9fefe761f917b559f53453f68eb2f8801b0ac62) | 3 | 5.32 |
| 5 | [d3ddf6](https://sepolia.basescan.org/tx/0xd3ddf6bd2045add3fb5758b892637b35dea39ab71901cae0b2f2a44e7178d375) | [a85dd6](https://lasna.reactscan.net/tx/0xa85dd6ae96683c1074692c2be9681d6c3858347575d1257214b983292161055b) | [c258d0](https://sepolia.uniscan.xyz/tx/0xc258d0c97715a3daf2f1b41f05c84be20f8618b4986301468a55864d31faf9b0) | 2 | 5.25 |
| 6 | [ee3343](https://sepolia.basescan.org/tx/0xee3343d66644d2f70943dc14274f7057b7f1a3b6ceef155514d3d818570bfb66) | [4f5632](https://lasna.reactscan.net/tx/0x4f5632b620dc232a326f421647f9510b59b6676fbffa355cacbbb32b96854264) | [51ff66](https://sepolia.uniscan.xyz/tx/0x51ff669eae5cdffd31396291f72d987e213f97724db49cd1af0ca5c1e0494cae) | 2 | 5.57 |
| 7 | [67b6c9](https://sepolia.basescan.org/tx/0x67b6c9c7fe689216c11e8c6542fea66257779160f282cd95f288db0a9eddb25e) | [9fee12](https://lasna.reactscan.net/tx/0x9fee1232149bc10a8a13284c3467d3a439871de6471dd717ec8e6702c6c98b27) | [38db7e](https://sepolia.uniscan.xyz/tx/0x38db7effd29da3918a34ff6286892c35ffac51440dad0b52480b9177010dd4a3) | 2 | 5.49 |
| 8 | [adfb63](https://sepolia.basescan.org/tx/0xadfb638853bc5a9d74965dbad440acb366530746fd0e92aa08320d46ee79f4e0) | [770503](https://lasna.reactscan.net/tx/0x770503ea15e775811b5390476825a86d007050746e447b5baaecac9443edb942) | [d5eb1e](https://sepolia.uniscan.xyz/tx/0xd5eb1e65adaceea0c77f778fa9b475754047b090ad582696ca4321a8b8d6f9b0) | 2 | 4.81 |
| 9 | [ee160d](https://sepolia.basescan.org/tx/0xee160d3d7d07b17b5d92e624d03e062ec36af0eeaefe0202db47c493b8986d9e) | [de0d5b](https://lasna.reactscan.net/tx/0xde0d5b7958e60b556c1779fe47b51435d5b8760a282421d2c5863f65be31b1da) | [8108fd](https://sepolia.uniscan.xyz/tx/0x8108fd0b193c71e466ac34b0ecb2e58d2cbc4e2350e9ef541f66494919320977) | 3 | 4.71 |
| 10 | [d04bf3](https://sepolia.basescan.org/tx/0xd04bf389489dbd5131d08fffb6da7fe338dc522aff4f22559ff7e55ded25a4a0) | [ebd6f6](https://lasna.reactscan.net/tx/0xebd6f6a32d877ae50a00aefbb61a48ff4b334389a1c0694ad60e1f6f7ee90627) | [41a023](https://sepolia.uniscan.xyz/tx/0x41a023a199756949915b541aabf12b3b410258937cd0506429e65775df310e7f) | 2 | 4.9 |
| 11 | [bf1c9d](https://sepolia.basescan.org/tx/0xbf1c9d7d4defe825996a3ffcf3960fb468bbce3f2e15652aba23a39cc9b29253) | [07de7d](https://lasna.reactscan.net/tx/0x07de7d6cce0532677b0a899ab2463a65bfab1d0e578aec47d1a1068c3c957430) | [6ecec6](https://sepolia.uniscan.xyz/tx/0x6ecec62834dd18bce4be812ef2d37755589420092ecb7cf37606e71eb73ba735) | 2 | 4.56 |

## Snapline on Reactscan

Counts come from [reactscan-export.json](reactscan-export.json), written by [script/reactscan_export.py](../script/reactscan_export.py) from the public Reactscan API (every execution, with tx hash, block and status). Export of 2026-11-30 after the v2 batch:
- v1 [`0x97e8…1306`](https://lasna.reactscan.net/address/0x97e89A6C2E71c94fDb3819A1F1fBd29FC8361306?screen=reactive_executions): **241 `react()` runs, 241 success, 0 failed, 73 callbacks, debt 0**. v1 watches the same pool, so it keeps receiving the v2 swaps; it was left `PAUSED` and only read.
- v2 [`0xb595…040c`](https://lasna.reactscan.net/address/0xb595314aDD863B90d01D68f4475827F5637f040c?screen=reactive_executions): **66 runs, 66 success, 0 failed, 22 callbacks, debt 0** (22 loops x swap + pause feedback + unpause feedback).

## Two rows

- **Loop 1**: the pool was seeded before Snapline existed, so this swap was the first price it saw and set the
  `Baseline` instead of tripping (by design; README "Protection starts at the second Sync").
- **Loop 24** paused the vault (2 s) but the feedback was missed: gas debt on Lasna (0.017 owed, 0.012 held)
  passed the balance and missed events are not replayed. Fixed by funding 3 REACT, `coverDebt()`
  (`0x866a96...a46e`), one owner pause/unpause. Guard now: `make debt-guard` runs before every loop.

## v2 (seeded), 2026-11-30

v2 Snapline [`0xb595314aDD863B90d01D68f4475827F5637f040c`](https://lasna.reactscan.net/address/0xb595314aDD863B90d01D68f4475827F5637f040c) was deployed with a reference price and depth read from the pool just before deploy ([script/seed.py](../script/seed.py)), guarding a fresh ProtectedVault `0x6A555913a93d57a7656D8D48F426f7db21Ac350A` on Unichain Sepolia. Addresses and txs: [testnet-v2.json](testnet-v2.json). Raw rows: [latency-v2.csv](latency-v2.csv).

**Loop 1 tripped.** The first swap after deploy paused the vault (epoch 1): swap [`0xcd6a…1d93`](https://sepolia.basescan.org/tx/0xcd6a9cfed63954b3b56bf185b8971893c227a8456d4a294bd2616735bf741d93) -> Lasna react [`0x4125…0b85`](https://lasna.reactscan.net/tx/0x41255d1d4a5246ccbb2e1202b6e4b630caf83609a354d53ca922479320bb0b85) -> Unichain pause [`0x847b…122d`](https://sepolia.uniscan.xyz/tx/0x847b521c3b061d7c610cfdcf95dd36dc988acf7ce9a41b6cc807a16ae860122d), all status 1. v1 could not do this (its loop 1 only set the reference).

22 loops ran, **22 ok, 0 failed, `rearm()` never called**, every loop counted (13 at 2 s, 9 at 3 s chain clock). The batch ended with Snapline `ARMED`. Debt guard ran before every loop: debt 0 throughout.

| measure (seconds) | n | min | median | p95 | max |
|---|---|---|---|---|---|
| chain clock: Unichain pause block ts - Base swap block ts | 22 | 2 | 2 | 3 | 3 |
| wall clock: swap sent -> pause log seen | 22 | 3.67 | 5.15 | 6.14 | 6.21 |
| wall hop 1: swap sent -> swap receipt seen | 22 | 1.10 | 1.16 | 1.32 | 1.62 |
| wall hop 2: swap receipt -> Lasna react seen | 22 | 1.02 | 1.23 | 1.80 | 1.83 |
| wall hop 3: react seen -> Unichain pause seen | 22 | 1.49 | 2.37 | 3.20 | 3.21 |

p95 is nearest-rank (21st of 22). Per-hop chain-clock splits are not shown: Lasna block timestamps run about 1 s behind Base's, so "react minus swap" comes out as -1 to 0 s; only the end-to-end chain clock and the wall-clock hops are meaningful. Stats: `python3 script/latency_stats.py deployments/latency-v2.csv`.

## Reproduce

`make latency LOOPS=20` (signs with the encrypted keystore `SNAPLINE_ACCOUNT` in `.env`, PRIVATE_KEY only as a warned fallback; testnet gas only), `make latency-stats` (read-only).
