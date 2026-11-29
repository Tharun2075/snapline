# Snapline swap -> pause latency (live testnets)

Path measured: a price-moving swap on the MockPair on **Base Sepolia** -> `react()` of the Snapline reactive
contract on **Reactive Lasna** -> callback `pause()` on the ProtectedVault on **Unichain Sepolia**.
Addresses are in `deployments/testnet.json`. Raw data, one row per loop with every tx hash: `deployments/latency.csv`.

## Result (run of 2026-11-29, 24 loops)

loops: 24  ok: 23  failed: 1  rearm() called: 0
| measure (seconds) | n | min | median | p95 | max |
|---|---|---|---|---|---|
| chain clock: Unichain pause block ts - Base swap block ts | 23 | 2.00 | 2.00 | 3.00 | 3.00 |
| wall clock: swap sent -> pause log seen | 23 | 3.83 | 5.21 | 6.03 | 6.20 |
| wall hop 1: swap sent -> swap receipt seen | 23 | 1.18 | 1.21 | 1.25 | 1.31 |
| wall hop 2: swap receipt -> Lasna react seen | 23 | 0.48 | 1.17 | 1.90 | 2.50 |
| wall hop 3: react seen -> Unichain pause seen | 23 | 1.49 | 2.35 | 3.25 | 3.29 |
| chain: Lasna react ts - Base swap ts | 23 | -1.00 | -1.00 | 0.00 | 0.00 |
| chain: Unichain pause ts - Lasna react ts | 23 | 2.00 | 3.00 | 3.00 | 3.00 |

Headline: **median 2 s, p95 3 s on block timestamps; median 5.2 s, p95 6.0 s on the wall clock** from the moment
the swap was submitted to the moment the pause log was first visible on Unichain over public RPC
(chain clock: 16 loops at 2 s, 7 at 3 s). The owner-only `rearm()` was never needed: every loop re-armed through
the vault's own `VaultUnpaused` feedback event.

Two rows need a word:
- **Loop 1 failed by design, not by fault.** The pool was seeded before Snapline was deployed, so loop 1's swap
  (`0xa08c07acd7cad86c3f47d6c4ee2f2f4b8e16c229c4ad82fc7571dd78cec0983f`) was the first price Snapline ever saw. It
  recorded it as the `Baseline` (Lasna tx `0x16cebcb00789e6dbc5a0f7f6e2eb75fd2ea91174a220f57f50d164b4406a2930`)
  instead of tripping, which is the intended first-event behaviour. It stays in the CSV as `status=fail`.
- **Loop 24 paused the vault** (Unichain `0xf66408b0725198a9a86b3172574a8ff635095ee0cecb716d85c620d9a99a24a2`,
  2 s on the chain clock) but the `VaultPaused` feedback never reached Snapline, so it stayed TRIPPED. Cause:
  Snapline's gas debt on Lasna (0.017 REACT owed, 0.012 held, from 1 REACT funded at deploy, about 50 reactive txs)
  passed its balance, and the network stops running a contract in debt. Missed events are not replayed.
  Fix: funded 3 REACT (`0xa0c3be234dbad3155ed21e51bbc4d70d79ce885d8a1b0ff501292f5b9a0a4ce1`), `coverDebt()`
  (`0x866a968927eefe41758f3fd250314dd797a50bbf6afd2442aea017f85a26a46e`), then one owner pause/unpause cycle
  (`0xfd5cb4688377672c5339a8e6e27a37b8f9bb38cec2348ea571d99fc7d3c80889`,
  `0x06abe4c4d2acfd7f12a156c5d2eb7fb1feb551c09d9783c1bd6184828c4759ac`): Snapline went PAUSED, then ARMED.
  The vault stayed protected throughout. Lesson: watch `debt()` on the Lasna system contract and keep funding.

## Method

Each loop (`script/latency.py`):
1. The owner calls `unpause()` on the vault (Unichain). The vault emits `VaultUnpaused`; Snapline subscribes to
   it and re-arms with a fresh price baseline. The script waits until Snapline's `state()` reads ARMED (0).
   If it were stuck in TRIPPED the script would call `rearm()` and mark the row `rearm_called=yes` (0 times here).
2. One `swapExactIn` of 10% of the input-side reserve (about a 20% price move, threshold is 5%). The direction
   alternates every loop so the pool price oscillates instead of drifting.
3. The script polls all three chains: the swap receipt (Base), the `Tripped` log on Lasna whose
   `originTxHash` equals this swap, and the `VaultPaused` log on Unichain for that epoch. It then waits for
   Snapline to read PAUSED (it sees `VaultPaused` through the feedback subscription) before the next loop.

Two clocks, both recorded per loop:
- **Chain clock**: `pause_block_ts - swap_block_ts`, block timestamps of two different chains. These are whole
  seconds, and each chain's sequencer stamps blocks with its own clock. They are only roughly comparable: the
  Lasna react block is often stamped 1 s *before* the Base swap block that caused it (see the "Lasna react ts -
  Base swap ts" row), which is impossible in real time and shows a skew of at least a second between sequencers.
  Read the chain numbers as +-1-2 s.
- **Wall clock**: one local clock (this Mac, UTC), from just before the swap was submitted to the moment the pause
  log was first returned by a Unichain RPC poll (0.25-0.4 s poll interval). It includes our own polling delay,
  the public RPCs' lag and the Base block time, so it is an upper bound on what an on-chain observer would see.
  The per-hop wall rows split it into: Base inclusion (~1.2 s), Lasna react (~1.1 s), Unichain callback (~2.4 s).

Percentiles: median is the usual middle value; p95 is nearest-rank (with n=23 it is the 22nd value).
Failures: a loop that times out (120 s per wait) or reverts is written as `status=fail` with a note and still
counts in the loop total but not in n; this run had 1 (loop 1, see above).

## Reproduce

Needs the deployed contracts in `.env`, Foundry on PATH and the deployer key in the secret store
(`secret-get tripwire-deployer privkey`; the key goes straight into the child process and is never printed).

    make latency            # LOOPS=20 by default; appends rows to deployments/latency.csv, then prints the table
    make latency-stats      # table only, read-only

Each loop costs testnet gas only (one unpause and one pause callback on Unichain, one swap on Base, one react on Lasna).
