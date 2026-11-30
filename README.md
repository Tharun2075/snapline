# Snapline

[![CI](https://github.com/Tharun2075/snapline/actions/workflows/ci.yml/badge.svg)](https://github.com/Tharun2075/snapline/actions/workflows/ci.yml) (GitHub Actions on every push: `forge build`, 54 offline tests, docs link check)

**Demo video (2:36):** https://youtu.be/iBYbAQhViaQ

**Snapline cuts price-manipulation drains short.** It is for lending and vault protocols whose collateral price comes from a pool: when a swap moves that pool too far, Snapline pauses the vault on another chain a median **2 s** later (chain clock, 22 of 22 live loops on the seeded v2 deployment; 23 on v1 before it), with no off-chain bot or hot key to keep alive.
The loss it avoids is the multi-step drain that runs for minutes after the price moves: Harvest was drained over about 8 minutes of repeated pool-price swings, and Moonwell saw its mispriced oracle within minutes but liquidations ran on through a 5-day timelock and left $1.78M of bad debt. Slow response is common in other hacks too (Nomad was drained over about 8 hours, Euler shut its module the day after a $197M loss), but those were not pool-price attacks and Snapline would not have seen them.
In our live drain demo, the same attack took 100 of 100 tokens from an unprotected vault and 0 from the Snapline vault. Sources and limits below; Snapline does **not** stop single-transaction flash-loan attacks.

Reactive Network, Track 1 ("Every Second Counts"). Base Sepolia pool -> Reactive Lasna -> Unichain Sepolia vault. Snapline is not a stop-loss: it holds no user funds, makes no trades and can only call `pause()`. Only a human can unpause the vault.

**Why it needs Omni's ~1 s blocks.** The loop has three block inclusions (Base swap, Reactive `react()`, Unichain `pause()`), and every second of it is a second the attacker keeps withdrawing. On Omni we measured swap-to-pause at median 2 s, p95 3 s (chain clock). On the legacy 7 s Reactive chain, or a keeper polling at Ethereum's 12 s blocks, the middle hop alone could wait 7-12 s; at our demo attacker's pace (one withdrawal every 1.2-1.5 s) that is about 5-9 more withdrawals before the pause. We measured the keeper case on the same pool: a bot checking every 12 s paused a median **7 s** after the swap (p95 9 s, 11 loops) against Snapline's 2 s; a self-run bot checking every block tied Snapline (median 3 s). See [Keeper comparison](#keeper-comparison-measured).

## How it works

```mermaid
flowchart LR
    A["Base Sepolia (84532)<br/>MockPair: swap emits Sync"] -->|"Sync log"| B["Reactive Lasna (5318007)<br/>Snapline.react()<br/>price / depth check"]
    B -->|"callback: pause(watchId, epoch, ...)"| C["Unichain Sepolia (1301)<br/>callback proxy -> ProtectedVault.pause()"]
    C -->|"VaultPaused / VaultUnpaused logs"| B
    H["Human owner"] -->|"unpause() (only way out)"| C
```

1. A swap on the watched pool emits `Sync(reserve0, reserve1)`.
2. Snapline's `react()` runs on Lasna. It recomputes price and depth from the reserves and compares them with its reference values. If price moves more than 5% or depth drops more than 30% (the deployed settings, readable on chain as `priceDeviationBps()` and `depthDropBps()`), it opens a new epoch and requests a `pause()` callback.
3. Reactive Network delivers the callback through the Unichain Sepolia callback proxy. The vault checks who sent it and pauses.
4. The vault's `VaultPaused` event goes back to Snapline, which then stands down (state `PAUSED`). Snapline re-arms only after the vault's `VaultUnpaused` event, which only the owner can cause.

## Proof of loop (loop 1, 2026-11-29)

| hop | chain | tx | block | chain time |
|---|---|---|---|---|
| 1. attack swap (90.93e18 snETH, 10% of the reserve) | Base Sepolia | [0xbcaa18...44ab](https://sepolia.basescan.org/tx/0xbcaa1849ee2a67d6801762f761428ec23ef2ac88f53c57099cdd2d04696044ab) | 65225231 | 1795966915 |
| 2. `react()` emits `Tripped` (epoch 1, reason 1 = price) | Reactive Lasna | [0xe6d8b8...5232](https://lasna.reactscan.net/tx/0xe6d8b8ad0b0ef8fec6e3ea9b2526373c02d31b42508fdb5440df14f374145232) | 9546382 | 1795966914 |
| 3. callback `pause()` emits `VaultPaused` | Unichain Sepolia | [0xd94634...cfb9](https://sepolia.uniscan.xyz/tx/0xd9463451f5f7231b82352c93345250e38f4a34805edded1ed1d153b944c5cfb9) | 69114489 | 1795966917 |
| 4. feedback: `VaultPauseSeen`, Snapline goes to `PAUSED` | Reactive Lasna | [0x55fd61...2b39](https://lasna.reactscan.net/tx/0x55fd61e427b9f3a04a7b04e690c9646d0e9ab56c0976037300315190a7572b39) | 9546384 | 1795966916 |

From swap to pause took 2 s of chain time (5.41 s wall clock). Lasna's sequencer stamps blocks about 1 s behind Base, which is why hop 2 shows an earlier time. All tx hashes and the full write-up are in [deployments/LOOP-1.md](deployments/LOOP-1.md).

Demo: https://youtu.be/iBYbAQhViaQ (2:36). Explorer views in the video: hop 1 swap at 0:52, hop 2 `react()` at 1:02, hop 3 `pause()` at 1:12, hop 4 feedback at 1:19, the 2 s chain-clock callout at 1:23; drain demo crash swap at 1:36, protected-vault `pause()` at 2:00, reverted withdrawals at 2:01.

### Keeper comparison (measured)

The alternative a protocol would pick is an off-chain keeper bot with a pause role. We ran one (script/keeper.py, same trip rule, pre-signed pause tx) against its own vault on the same pool and swaps. Full data and every tx: [deployments/KEEPER-BASELINE.md](deployments/KEEPER-BASELINE.md).

| | n | swap to pause, chain s median / p95 | wall s median / p95 |
|---|---|---|---|
| Snapline, run 1 (same swaps as the per-block keeper) | 12 | 2 / 3 | 5.07 / 6.27 |
| keeper checking every Base block | 12 | 3 / 4 | 5.19 / 6.81 |
| Snapline, run 2 (same swaps as the 12 s keeper) | 11 | 2 / 3 | 5.06 / 5.96 |
| keeper checking every 12 s | 11 | 7 / 9 | 9.61 / 11.40 |

Concurrent race (one tripping swap, drainer withdraws 10 of 100 per round from all three vaults at once), loss in svUSD:

| Vault | keeper running, n = 23: median (min-max), mean [95% CI] | keeper stopped, n = 3: median (min-max) |
|---|---|---|
| unprotected | 100 (100-100), 100.0 | 100 (100-100) |
| Snapline | 20 (20-20), 20.0 | 20 (20-20) |
| per-block keeper | 30 (10-30), 22.2 [18.7-25.7] | 100 (100-100), never paused |

CI: bootstrap of the mean, 10 000 resamples. With the keeper running, Snapline lost less in 12 runs, the keeper in 7, tie in 4: a keeper that checks every block is about as fast as Snapline, so speed is not our edge against it. With the keeper process stopped, its vault was drained like the unprotected one while Snapline still paused. What Snapline removes is the 24/7 server, the hot key with pause rights, and the single operator, and it leaves an on-chain record of every decision on Lasna. Not tested: RPC outages, gas spikes, a redundant hosted keeper.

You can check the vault's state yourself. The latency runs and the drain demo have paused and unpaused it many times since, so `paused()` may return either value. The tx logs above are the proof.

```sh
cast call 0x4aB87A99Cb6fD46251c209a27F7Dad36E7743721 "paused()(bool)" --rpc-url https://sepolia.unichain.org
```

## Contract addresses

All sources are verified on free explorers: Blockscout and Sourcify for Base Sepolia and Unichain Sepolia, Sourcify for Lasna.

| chain | contract | address |
|---|---|---|
| Base Sepolia (84532) | MockPair (watched pool) | [0xc81d938Ae751830f4ee5f0421313835Ce4129bdb](https://sepolia.basescan.org/address/0xc81d938Ae751830f4ee5f0421313835Ce4129bdb) |
| Base Sepolia | token0 / token1 (snETH / snUSD) | `0x49EA532c44dcA954A9db57E520eF1aA46A2422b3` / `0x1003915255026Dd34FF25eC1bf3CA8Be21606701` |
| Reactive Lasna (5318007) | Snapline (reactive contract) | [0x97e89A6C2E71c94fDb3819A1F1fBd29FC8361306](https://lasna.reactscan.net/address/0x97e89A6C2E71c94fDb3819A1F1fBd29FC8361306) |
| Unichain Sepolia (1301) | ProtectedVault | [0x4aB87A99Cb6fD46251c209a27F7Dad36E7743721](https://sepolia.uniscan.xyz/address/0x4aB87A99Cb6fD46251c209a27F7Dad36E7743721) |
| Unichain Sepolia | vault asset (svUSD) | `0x218A48C35FC4A5Dc865B2d864f69777B0f22c96e` |
| Unichain Sepolia | Reactive callback proxy | `0x775c9B990ADe401060B78D0e98684eEf8d2466C1` |
| Unichain Sepolia | control vault (drain demo, never pausable) | `0xaB48a578bBD168E900f1DE90D58e91B73bE77037` |

Deployer: `0x6e67dCa9C4B869407588dB8F125B92139790423F`. Deploy txs and verification links are in [deployments/testnet-v2.json](deployments/testnet-v2.json) (v2, seeded, current) and [deployments/testnet.json](deployments/testnet.json) (v1). The first deployment under the old name is kept, marked superseded, in [deployments/superseded-tripwire/](deployments/superseded-tripwire/).

## Latency (measured, v2: 22 live loops)

Latency is measured on live testnets, in two ways. Current numbers are from the seeded v2 deployment ([deployments/testnet-v2.json](deployments/testnet-v2.json)), 2026-11-30:

| measure (seconds) | min | median | p95 | max |
|---|---|---|---|---|
| chain clock: pause block time minus swap block time | 2 | 2 | 3 | 3 |
| wall clock: swap sent until the pause log is seen | 3.67 | 5.15 | 6.14 | 6.21 |
| hop 1: Base inclusion | 1.10 | 1.16 | 1.32 | 1.62 |
| hop 2: to Lasna `react()` | 1.02 | 1.23 | 1.80 | 1.83 |
| hop 3: to Unichain `pause()` | 1.49 | 2.37 | 3.20 | 3.21 |

v2: 22 loops ran, 22 paused the vault, all 22 are in the statistics (13 at 2 s, 9 at 3 s chain clock). Loop 1, the first swap after deploy, already tripped, because the deploy seeded the reference price ([first trip txs](deployments/LATENCY.md#v2-seeded-2026-11-30)). The owner never had to call `rearm()`, and the batch ended with Snapline `ARMED`.

v1 (history, 2026-11-29/30, [deployments/latency.csv](deployments/latency.csv)): 24 loops ran and 23 paused the vault (chain clock median 2 s, p95 3 s; wall median 5.21 s, max 6.20 s). v1 had no seed, so loop 1 only set the reference price. Loop 24 paused the vault, but Snapline then missed the feedback because it had run out of gas credit on Lasna (see Honest limits); every later run, on v1 and v2, starts with a debt check (`make debt-guard`, or the same check in `script/keeper_bench.py`). The keeper benchmark is a separate set of 23 runs ([deployments/KEEPER-BASELINE.md](deployments/KEEPER-BASELINE.md)).

Reactscan counts are exported, not read by hand: [deployments/reactscan-export.json](deployments/reactscan-export.json) ([script/reactscan_export.py](script/reactscan_export.py), public Reactscan API, every execution with its tx hash). Export of 2026-11-30: v1 **241 `react()` runs, 241 success, 0 failed, 73 callbacks, debt 0**; v2 **66 runs, 66 success, 0 failed, 22 callbacks, debt 0**.

**Fix for loop 24: the debt guard.** `make debt-guard` ([script/debt_guard.sh](script/debt_guard.sh)) reads Snapline's debt on Lasna (`debt(address)` on the system contract `0x8888...8888`) and calls the public `coverDebt()` when it is non-zero; it stops with a message if the balance is below the debt. `make latency` runs it before every loop. Read on 2026-11-30: debt 0, balance 2.925 REACT.

**Method** ([script/latency.py](script/latency.py)). Each loop does the following:
1. The owner unpauses the vault.
2. The script waits until Snapline is `ARMED` again.
3. It sends a swap of 10% of the reserve, about a 20% price move. Swaps alternate direction.
4. It polls all three chains until Snapline is `PAUSED`.

p95 is nearest-rank (v2: the 21st of 22 values). Raw rows are in [deployments/latency-v2.csv](deployments/latency-v2.csv) (v2) and [deployments/latency.csv](deployments/latency.csv) (v1).

**Caveats.**
- Block timestamps are whole seconds, and the three sequencers' clocks are skewed (Lasna is often stamped 1 s before Base). Read chain-clock numbers as ±1-2 s.
- The wall clock includes 0.25-0.4 s of polling and RPC lag, so it is an upper bound.

Full write-up: [deployments/LATENCY.md](deployments/LATENCY.md). Explorer count (150 `react()` runs, 150 SUCCESS, 0 failed): [Snapline on Reactscan](deployments/LATENCY.md#snapline-on-reactscan).

## Drain demo: with and without Snapline

This demo uses two vaults with the same code, each holding 100 svUSD.
- The **control** vault names `0x...dEaD` as its allowed callback sender, so Snapline can never pause it.
- The **protected** vault names Snapline.

One swap trips Snapline, and then an attacker tries 10 withdrawals from each vault.

| | swap (Base Sepolia) | pause (Unichain Sepolia) | withdrawals that worked | balance after |
|---|---|---|---|---|
| control vault | [0x587313...85ad](https://sepolia.basescan.org/tx/0x587313370c2ab130a912e260d7d98f8c2ae5a4b40ba78e418ae4a8a363b085ad) | none | 10 / 10 ([round 1](https://sepolia.uniscan.xyz/tx/0x28c43e40ee9b17d70f6ef4cca755fb26e5248f5d9b93e70ece840f9fb176abcb)) | 100 -> **0** |
| protected vault | same swap | [0xb5d3df...b6d7](https://sepolia.uniscan.xyz/tx/0xb5d3dfbe8fba7dc08ca12a352398567a4a8cf0b5891e3a253b8d8f0ffca5b6d7) (epoch 24, 2 s after the swap) | 0 / 10, all reverted with `EnforcedPause()` ([round 1](https://sepolia.uniscan.xyz/tx/0x50a77147c25ab7d5730b16070bf8318adbc9ab5bb4b3ca2f2e7d3961086a28b3)) | 100 -> **100** |

**Before/after:** without Snapline the attacker took 100% of the deposit; with Snapline, 0%. This was one run on testnets. The attacker script started withdrawing straight after the swap, about one tx every 1.2-1.5 s. The pause landed 2 s after the swap (chain clock), before the first protected withdrawal at 4 s, so the pause won. An attacker who exits in the same block as the swap would still win (see Honest limits). These are simple deposit vaults that stand in for a real drain. Details and every tx: [deployments/DRAIN-DEMO.md](deployments/DRAIN-DEMO.md).

## Lending-market drain: with and without Snapline

A lending vault ([`src/LendingVault.sol`](src/LendingVault.sol)) prices its collateral from the **spot reserves** of
the pool Snapline watches and lends up to 75% of that value. One manipulation swap raises the collateral price from
2,000 to 4,495.5, so 100 slETH of collateral (really worth 200,000 slUSD) suddenly backs 337,162 slUSD of loans.
Pool, both vaults and Snapline's origin and destination are all on Unichain Sepolia, as a lending market reads its
price on its own chain. The attacker deposits 100 slETH in each vault, swaps, then borrows 10,000 slUSD from each
vault about once per second (36 rounds).

| 3 live runs, same settings | borrowed (slUSD) | bad debt per run (slUSD) | pause |
|---|---|---|---|
| control vault (no Snapline) | 330,000 in each run | **130,000** in each run | none |
| protected vault (Snapline) | 0, 0 and 10,000 | **0** in each run | 2 blocks / 2 s after the swap, e.g. [run 1](https://sepolia.uniscan.xyz/tx/0x32f28f36d18c33c0c2f63eecd30880a975a5934cea3e37c927634869b9e4ec1d) |

**Before/after:** without Snapline the lenders lost 130,000 slUSD per run (390,000 over 3 runs); with Snapline, 0.
In run 3 one 10,000 borrow landed in the pause block just before the pause; it stayed under the fair limit. Mock
pool and testnet liquidity; a single full-size borrow in the block right after the swap would still beat the pause.
Every tx, the per-run numbers and the limits: [deployments/LENDING-DEMO.md](deployments/LENDING-DEMO.md), raw record
[deployments/lending-demo.json](deployments/lending-demo.json).

## Where the reactive logic lives

| what | where |
|---|---|
| `react()` entry point: routes each log, never reverts | [src/Snapline.sol#L192-L205](src/Snapline.sol#L192-L205) |
| Subscription 1: pool `Sync` on Base Sepolia (constructor) | [src/Snapline.sol#L182-L184](src/Snapline.sol#L182-L184) |
| Subscriptions 2 and 3: vault `VaultPaused` / `VaultUnpaused` on Unichain Sepolia (feedback) | [src/Snapline.sol#L323-L333](src/Snapline.sol#L323-L333) |
| Decision rules: price move and depth drop vs reference, trip or refresh the reference | [src/Snapline.sol#L207-L244](src/Snapline.sol#L207-L244) |
| State kept across events (`state`, `epoch`, reference price/depth, trip data, retries) | [src/Snapline.sol#L70-L95](src/Snapline.sol#L70-L95) |
| State machine `ARMED -> TRIPPED -> PAUSED -> ARMED` | [src/Snapline.sol#L26-L31](src/Snapline.sol#L26-L31), feedback handlers [#L250-L264](src/Snapline.sol#L259-L273) |
| Retries: same-epoch re-send while `TRIPPED`, up to `MAX_RETRIES = 3`, after `retryAfter` seconds | [src/Snapline.sol#L245-L254](src/Snapline.sol#L245-L254) |
| Callback request (`requestCallbackV_1_0`, failure logged, no revert) | [src/Snapline.sol#L275-L296](src/Snapline.sol#L275-L296) |
| Epoch compare-and-set on the vault: pauses only if not paused, `epoch > lastEpoch` and the watch is active | [src/ProtectedVault.sol#L103-L123](src/ProtectedVault.sol#L103-L123) |

The core of it, trimmed from [src/Snapline.sol](src/Snapline.sol) (`...` marks cut lines):

```solidity
// src/Snapline.sol:182-184 (constructor): subscription 1, the pool's Sync on Base Sepolia
SYSTEM.subscribe(
    originChainId_, pair_, SYNC_TOPIC0, REACTIVE_IGNORE, REACTIVE_IGNORE, REACTIVE_IGNORE
);

// src/Snapline.sol:73-79: state kept across events (L81-L95: refDepth, last values, trip data, retries)
State public state;
uint256 public epoch;
bool public baselined;
uint256 public refPrice;

// src/Snapline.sol:192-195: react() is callable only by the system contract
function react(LogRecord calldata log_) external onlySystem {
    if (state == State.RETIRED) return;
    if (log_.chainId == originChainId && log_.contractAddress == pair && log_.topic0 == SYNC_TOPIC0) {
        _onSync(log_);
    // ... L188-L194: vault VaultPaused -> stand down, VaultUnpaused -> re-arm

// src/Snapline.sol:218-244: the decision, in _onSync
if (!baselined) {                   // unseeded deploy only: the first Sync becomes the reference
    if (price != 0 && depth != 0) _setBaseline(price, depth);
    ...
    return;
}
uint256 moveBps = _priceMoveBps(price, refPrice);
uint256 dropBps = depth >= refDepth ? 0 : (refDepth - depth) * BPS / refDepth;
...
if (state == State.ARMED) {
    uint8 reason = (moveBps > priceDeviationBps ? REASON_PRICE : 0)
        | (dropBps > depthDropBps ? REASON_DEPTH : 0);
    if (reason != 0) {
        epoch += 1;                 // retries and duplicates carry this same epoch
        state = State.TRIPPED;
        ...
        _requestPause(log_, 0);     // callback: pause() on the Unichain vault
    } else if (block.timestamp >= refUpdatedAt + refreshInterval && price != 0 && depth != 0) {
        _setBaseline(price, depth); // quiet market: move the reference forward
    }
}
```

Each trip opens a new epoch ([Snapline.sol#L232](src/Snapline.sol#L232)). Retries and duplicate deliveries carry the same epoch, so the vault applies the first one and turns the rest into a `Conflict` event with no second pause.

## Anti-spoofing

- `react()` is `onlySystem`. Only the Reactive system contract can call it ([Snapline.sol#L192](src/Snapline.sol#L192)).
- Snapline accepts a log only if its chain id, emitting contract and topic0 match the watched pair or the configured vault ([Snapline.sol#L195-L203](src/Snapline.sol#L195-L203)).
- `ProtectedVault.pause()` has two guards ([ProtectedVault.sol#L109](src/ProtectedVault.sol#L109)):
  - `onlyServiceProvider`: only the Unichain callback proxy may call it.
  - `onlyCallbackSender(rvmSender_)`: the first argument must be the Snapline address. Reactive Network overwrites that argument with the address of the contract that really made the request ([Snapline.sol#L281](src/Snapline.sol#L281)).
- Both addresses are fixed when the vault is deployed ([ProtectedVault.sol#L83](src/ProtectedVault.sol#L83)).
- A direct call, or a callback requested by any other reactive contract, reverts. This is fuzz-tested in `testFuzz_T10_DirectCallReverts` and `testFuzz_T10_ForeignReactiveContractReverts`.

## Human-only unpause

Snapline can only pause. It has no way to unpause.

- **Unpause:** only the vault owner can call `unpause()` ([ProtectedVault.sol#L134-L137](src/ProtectedVault.sol#L134-L137)). It emits `VaultUnpaused`, and that event is what re-arms Snapline. On re-arm, Snapline resets its reference to the current market, not the pre-incident price ([Snapline.sol#L265-L273](src/Snapline.sol#L265-L273)).
- **Manual pause:** the owner can also pause by hand with `ownerPause()`. Snapline sees that pause too and stands down.
- **Stuck trip:** if a trip is never confirmed, for example because the vault ran out of callback funds, the owner can close it with `rearm()` ([Snapline.sol#L338-L343](src/Snapline.sol#L338-L343)).

## Honest limits

- **Single-transaction attacks.** Snapline does not stop single-transaction flash-loan attacks, and it cannot. If an attacker manipulates the pool and exits in the same transaction, or the same block, it is all over before any event reaches Lasna.
- **The 2-5 s window.** Exits inside the time from swap to pause (median 2 s chain clock, up to about 6 s wall clock) still go through. Snapline narrows the window. It does not close it.
- **Coarse signals.** The signals are price and depth of one pool against thresholds. They will miss attacks that do not move that pool, and they can trip on a real, large market move. Tripping on a real move is safe, because a false trip only pauses the vault until a human checks it.
- **Gas credit on Lasna.** A reactive contract pays for each run from its balance on Lasna; once its debt passes its balance, the network stops running it and missed events are not replayed. 1 REACT lasted about 50 reactive txs here, and loop 24's feedback was lost that way. Fix: fund it and call the public `coverDebt()` ([Snapline.sol#L383](src/Snapline.sol#L383)), and watch `debt(address)` on the system contract `0x8888...8888`.
- **The reference price at deploy.** A reactive contract cannot read the origin chain, so Snapline needs a reference price before it can judge a move. `make deploy-reactive` reads the pool's reserves just before deploying ([script/seed.py](script/seed.py): price = r1·1e18/r0, depth = √(r0·r1)) and passes them to the constructor, so the first `Sync` after deploy is already checked: v2's first live swap tripped (epoch 1, [deployments/testnet-v2.json](deployments/testnet-v2.json)). The seed is only as good as the reserves at deploy time: if the pool is already being manipulated then, the seed is wrong. With no seed (both arguments 0), the first `Sync` becomes the reference and cannot trip ([Snapline.sol#L218-L222](src/Snapline.sol#L218-L222)); v1 was deployed that way, which is why its loop 1 set the `Baseline` instead of pausing ([deployments/LATENCY.md](deployments/LATENCY.md)).
- **Test setup only.** This is a testnet deployment with a mock pool, a simple deposit vault and a lending vault that prices from spot on purpose. It has not been audited.
- **Keys.** By default every script signs with an encrypted Foundry keystore (`--account snapline-deployer`; the keeper has its own, `snapline-keeper`), so no key appears on the command line or in `ps`; tx [0x82d0a7b5…](https://lasna.reactscan.net/tx/0x82d0a7b5f6338ee81a24f4f98e8efe2713834df7c15b7df92cd9a41ca3972d17) was sent this way. One helper builds the signer flags for all scripts ([signer.sh](script/signer.sh), [signer.py](script/signer.py)). If no keystore is set, they fall back to `PRIVATE_KEY` with `--private-key` and print a warning; on a shared machine that key is visible to other users while a command runs, so use the fallback only for CI or quick tests.

## Why it matters

- Theft from crypto platforms was $2.2B in 2024 and $3.4B in 2025 (Chainalysis). Price manipulation is now about 1 in 8 hacks, up from 1 in 17 in 2022 (TRM Labs). Sources: [Help Net Security](https://www.helpnetsecurity.com/2024/12/19/cryptocurrency-hackers-stole-2-2-billion-from-platforms-in-2024/), [The Block](https://www.theblock.co/news/regulation/2025-12-18-crypto-hack-2025-chainalysis-382477), [Crypto Briefing](https://cryptobriefing.com/trm-labs-record-price-manipulation-exploits-2026/).
- Many drains are not one transaction. Harvest, a pool-price attack, was drained over about 8 minutes. Nomad, a bridge bug that Snapline would not see, was drained over about 8 hours by 300+ addresses. Sources: [Coinbase](https://www.coinbase.com/blog/nomad-bridge-incident-analysis), [CoinJournal](https://coinjournal.net/news/harvest-finance-admit-engineering-error-led-to-24m-theft).
- Detection is often fast, but the response is slow:
  - Moonwell spotted a mispriced cbETH oracle within minutes. Liquidations still ran through a 5-day timelock and left $1.78M of bad debt.
  - Euler disabled its vulnerable module the day after a $197M loss.

  Sources: [The Block](https://www.theblock.co/post/390302/defi-lending-protocol-moonwell-hit-with-1-8-million-bad-debt-after-oracle-misconfiguration), [Cointelegraph](https://cointelegraph.com/news/euler-finance-blocks-vulnerable-module-working-on-recovering-funds).
- Our measured number against those: swap to pause in a median 2 s, p95 3 s (chain clock), and 6.21 s worst case on the wall clock, over 22 live loops on v2 (v1: the same median and p95 over 23).

## Run it yourself

You need Foundry and Python 3. Copy `.env.example` to `.env` and fill it in. Use a testnet key only. Put it in an encrypted keystore once: `cast wallet import snapline-deployer --interactive` (it asks for the key and a password), then set `SNAPLINE_ACCOUNT=snapline-deployer` in `.env`. Commands then ask for the password, or read it from `SNAPLINE_PASSWORD_FILE` (mode 600). For the keeper daemon, which cannot prompt, import its key as `snapline-keeper` and set `KEEPER_ACCOUNT` and `KEEPER_PASSWORD_FILE`; [keystore_import.py](script/keystore_import.py) imports both without putting the key on argv.

`.env` variables (defaults in [.env.example](.env.example)):
- `SNAPLINE_ACCOUNT`: keystore name of the testnet deployer, funded on all three chains (`ETH_KEYSTORE_ACCOUNT` also works); `SNAPLINE_PASSWORD_FILE` optional.
- `KEEPER_ACCOUNT`, `KEEPER_PASSWORD_FILE`: the keeper's keystore, for `script/keeper-run.sh`.
- `PRIVATE_KEY`: fallback only, when no keystore is set (CI, quick tests); scripts warn when they use it.
- `BASE_SEPOLIA_RPC`, `UNICHAIN_SEPOLIA_RPC`, `LASNA_RPC`: RPC URLs.
- `ORIGIN_CHAIN_ID` (84532), `DEST_CHAIN_ID` (1301).
- `PAIR_ADDRESS`, `SNAPLINE_ADDRESS`, `VAULT_ADDRESS`: printed by the deploy targets, in that order.
- `CONTROL_VAULT_ADDRESS`: the never-pausable vault, only for `make drain-demo`.
- `CALLBACK_PROXY`: Reactive callback proxy on Unichain Sepolia.
- `WATCH_ID`, `PRICE_DEVIATION_BPS`, `DEPTH_DROP_BPS`, `REFRESH_INTERVAL`, `RETRY_AFTER`, `CALLBACK_GAS_LIMIT`: Snapline settings.
- `REACTIVE_FUNDING` (lREACT to Snapline), `DEST_FUNDING` (wei of ETH to the vault for callback fees).
- `SEED0`, `SEED1`, `ATTACK_AMOUNT`: pool seed liquidity and attack size, in wei.
- `ATTACK_TX`: optional, an attack tx hash to inspect.

Testnet faucets:
- Base Sepolia ETH: [Base faucets list](https://docs.base.org/base-chain/tools/network-faucets)
- Unichain Sepolia ETH: [Unichain faucets list](https://docs.unichain.org/docs/tools/faucets)
- Lasna lREACT: send Sepolia ETH to the Reactive faucet contract, as described in [Reactive docs: Reactive faucet](https://dev.reactive.network/reactive-mainnet#get-testnet-react)

Then run the targets in this order:

```sh
git clone --recursive https://github.com/Tharun2075/snapline && cd snapline
# (already cloned without --recursive? run: git submodule update --init --recursive)
make build
make test               # 54 tests, offline
make deploy-origin      # tokens + MockPair + liquidity on Base Sepolia -> set PAIR_ADDRESS
make deploy-reactive    # Snapline on Lasna, seeded from the pool's live reserves -> set SNAPLINE_ADDRESS
make deploy-dest        # svUSD + ProtectedVault on Unichain Sepolia   -> set VAULT_ADDRESS
make deploy-control     # never-pausable control vault for the drain demo -> set CONTROL_VAULT_ADDRESS
make set-vault          # wires the feedback subscriptions (once)
make attack             # big swap trips (seeded deploy): the vault pauses a few seconds later
make status             # read-only: reserves, Snapline state/epoch, vault paused()
make debt-guard         # Lasna gas debt; calls coverDebt() only if it is non-zero
make latency LOOPS=20   # live latency loops (sends testnet txs; debt guard before each loop)
make latency-stats      # summary of deployments/latency.csv
make drain-demo         # with/without demo (needs CONTROL_VAULT_ADDRESS)
```

Design notes: [docs/DESIGN.md](docs/DESIGN.md).

## Tests

`forge test` runs 54 tests in 6 suites, all passing. The fuzz runs are set to 1024 in `foundry.toml`.

- [test/FaultScenarios.t.sol](test/FaultScenarios.t.sol), 17 tests: trips, retries, duplicate and stale epochs, feedback and re-arm, retire.
- [test/AccessControl.t.sol](test/AccessControl.t.sol), 12 tests: spoofed callbacks, owner-only functions.
- [test/NoRevertFuzz.t.sol](test/NoRevertFuzz.t.sol), 7 fuzz tests: `react()` never reverts on random logs, reserves, vault events or event sequences, in any state.
- [test/KeeperVault.t.sol](test/KeeperVault.t.sol), 5 tests: the keeper-comparison vault used in the benchmark.
- [test/SeededBaseline.t.sol](test/SeededBaseline.t.sol), 3 tests: with a constructor seed the first `Sync` after deploy trips (`test_FirstSyncTripsWhenSeeded`); without one it only sets the reference; a half seed is rejected.
- [test/LendingVault.t.sol](test/LendingVault.t.sol), 10 tests: the lending-drain vault: borrow up to LTV of spot, the control over-borrows after a manipulation swap, the same-chain Snapline pauses the protected vault and blocks the borrow, repay stays open while paused, spoofed callers and strangers are refused, `writeOff` books the bad debt.

The tests named for the judging points:
- spoofed caller: `testFuzz_T10_DirectCallReverts`, `testFuzz_T10_ForeignReactiveContractReverts` (AccessControl)
- duplicate callback: `test_T6c_DuplicateBeforeFeedbackIsNoOp`, plus `test_T6d_StaleEpochAfterUnpauseIsNoOp` (FaultScenarios)
- `react()` never reverts: `testFuzz_T8_RandomLogNeverReverts`, `testFuzz_T8_SequencesNeverRevertAndStayBounded` (NoRevertFuzz)

Clean clone (commit a835456: `git clone --recursive https://github.com/Tharun2075/snapline`, `forge test`), 2026-11-30:

```text
Ran 5 tests for test/KeeperVault.t.sol:KeeperVaultTest
Ran 12 tests for test/AccessControl.t.sol:AccessControlTest
Ran 17 tests for test/FaultScenarios.t.sol:FaultScenariosTest
Ran 7 tests for test/NoRevertFuzz.t.sol:NoRevertFuzzTest
Ran 4 test suites in 90.37ms (305.70ms CPU time): 41 tests passed, 0 failed, 0 skipped (41 total tests)
```

## Licence

MIT. See [LICENSE](LICENSE).
