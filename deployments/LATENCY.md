# Tripwire swap -> pause latency (live testnets)

Path measured: a price-moving swap on the MockPair on **Base Sepolia** -> `react()` of the Tripwire reactive
contract on **Reactive Lasna** -> callback `pause()` on the ProtectedVault on **Unichain Sepolia**.
Addresses are in `deployments/testnet.json`. Raw data, one row per loop with every tx hash: `deployments/latency.csv`.

## Result (run of 2026-11-29, 22 loops)

loops: 22  ok: 22  failed: 0  rearm() called: 0
| measure (seconds) | n | min | median | p95 | max |
|---|---|---|---|---|---|
| chain clock: Unichain pause block ts - Base swap block ts | 22 | 1.00 | 2.00 | 3.00 | 3.00 |
| wall clock: swap sent -> pause log seen | 22 | 4.16 | 5.22 | 6.16 | 6.24 |
| wall hop 1: swap sent -> swap receipt seen | 22 | 1.20 | 1.21 | 1.24 | 1.26 |
| wall hop 2: swap receipt -> Lasna react seen | 22 | 0.49 | 1.15 | 1.85 | 1.88 |
| wall hop 3: react seen -> Unichain pause seen | 22 | 1.54 | 2.41 | 3.24 | 3.28 |
| chain: Lasna react ts - Base swap ts | 22 | -2.00 | -1.00 | 0.00 | 0.00 |
| chain: Unichain pause ts - Lasna react ts | 22 | 3.00 | 3.00 | 3.00 | 4.00 |

Headline: **median 2 s, p95 3 s on block timestamps; median 5.2 s, p95 6.2 s on the wall clock** from the moment
the swap was submitted to the moment the pause log was first visible on Unichain over public RPC.
No loop failed, none was dropped, and the owner-only `rearm()` was never needed: every loop re-armed through
the vault's own `VaultUnpaused` feedback event.

## Method

Each loop (`script/latency.py`):
1. The owner calls `unpause()` on the vault (Unichain). The vault emits `VaultUnpaused`; Tripwire subscribes to
   it and re-arms with a fresh price baseline. The script waits until Tripwire's `state()` reads ARMED (0).
   If it were stuck in TRIPPED the script would call `rearm()` and mark the row `rearm_called=yes` (0 times here).
2. One `swapExactIn` of 10% of the input-side reserve (about a 20% price move, threshold is 5%). The direction
   alternates every loop so the pool price oscillates instead of drifting.
3. The script polls all three chains: the swap receipt (Base), the `Tripped` log on Lasna whose
   `originTxHash` equals this swap, and the `VaultPaused` log on Unichain for that epoch. It then waits for
   Tripwire to read PAUSED (it sees `VaultPaused` through the feedback subscription) before the next loop.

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

Percentiles: median is the usual middle value; p95 is nearest-rank (with n=22 it is the 21st value).
Failures: a loop that times out (120 s per wait) or reverts is written as `status=fail` with a note and still
counts in n; this run had 0.

## Reproduce

Needs the deployed contracts in `.env`, Foundry on PATH and the deployer key in the secret store
(`secret-get tripwire-deployer privkey`; the key goes straight into the child process and is never printed).

    make latency            # LOOPS=20 by default; appends rows to deployments/latency.csv, then prints the table
    make latency-stats      # table only, read-only

Each loop costs testnet gas only (one unpause and one pause callback on Unichain, one swap on Base, one react on Lasna).
