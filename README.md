# Snapline

**Snapline cuts price-manipulation drains short.** It is for lending and vault protocols whose collateral price comes from a pool: when a swap moves that pool too far, Snapline pauses the vault on another chain a median **2 s** later (chain clock, 23 live loops), with no keeper.
The loss it avoids is the multi-step drain that runs for minutes or hours after the price moves: Harvest was drained over about 8 minutes and Nomad over about 8 hours; Moonwell saw its mispriced oracle within minutes but liquidations ran on through a 5-day timelock and left $1.78M of bad debt; Euler disabled its vulnerable module the day after a $197M loss.
In our live drain demo, the same attack took 100 of 100 tokens from an unprotected vault and 0 from the Snapline vault. Sources and limits below; Snapline does **not** stop single-transaction flash-loan attacks.

Reactive Network, Track 1 ("Every Second Counts"). Base Sepolia pool -> Reactive Lasna -> Unichain Sepolia vault. Snapline is not a stop-loss: it holds no user funds, makes no trades and can only call `pause()`. Only a human can unpause the vault.

**Why it needs Omni's ~1 s blocks.** The loop has three block inclusions (Base swap, Reactive `react()`, Unichain `pause()`), and every second of it is a second the attacker keeps withdrawing. On Omni we measured swap-to-pause at median 2 s, p95 3 s (chain clock). On the legacy 7 s Reactive chain, or a keeper polling at Ethereum's 12 s blocks, the middle hop alone could wait 7-12 s; at our demo attacker's pace (one withdrawal every 1.2-1.5 s) that is about 5-9 more withdrawals before the pause (our estimate from those numbers, not a measured run).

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

Deployer: `0x6e67dCa9C4B869407588dB8F125B92139790423F`. Deploy txs and verification links are in [deployments/testnet.json](deployments/testnet.json). The first deployment under the old name is kept, marked superseded, in [deployments/superseded-tripwire/](deployments/superseded-tripwire/).

## Latency (measured, 24 live loops)

Latency is measured on live testnets, in two ways.

| measure (seconds) | min | median | p95 | max |
|---|---|---|---|---|
| chain clock: pause block time minus swap block time | 2 | 2 | 3 | 3 |
| wall clock: swap sent until the pause log is seen | 3.83 | 5.21 | 6.03 | 6.20 |
| hop 1: Base inclusion | | 1.21 | 1.25 | |
| hop 2: to Lasna `react()` | | 1.17 | 1.90 | 2.50 |
| hop 3: to Unichain `pause()` | | 2.35 | 3.25 | |

24 loops ran; 23 paused the vault and are in the statistics (16 at 2 s, 7 at 3 s chain clock). Loop 1 was Snapline's first-ever event, so it set the reference price instead of tripping, as designed. Loop 24 paused the vault, but Snapline then missed the feedback because it had run out of gas credit on Lasna (see Honest limits). The owner never had to call `rearm()`.

**Method** ([script/latency.py](script/latency.py)). Each loop does the following:
1. The owner unpauses the vault.
2. The script waits until Snapline is `ARMED` again.
3. It sends a swap of 10% of the reserve, about a 20% price move. Swaps alternate direction.
4. It polls all three chains until Snapline is `PAUSED`.

p95 is nearest-rank (the 22nd of 23 values). Raw rows are in [deployments/latency.csv](deployments/latency.csv).

**Caveats.**
- Block timestamps are whole seconds, and the three sequencers' clocks are skewed (Lasna is often stamped 1 s before Base). Read chain-clock numbers as ±1-2 s.
- The wall clock includes 0.25-0.4 s of polling and RPC lag, so it is an upper bound.

Full write-up: [deployments/LATENCY.md](deployments/LATENCY.md).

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

## Where the reactive logic lives

| what | where |
|---|---|
| `react()` entry point: routes each log, never reverts | [src/Snapline.sol#L183-L196](src/Snapline.sol#L183-L196) |
| Subscription 1: pool `Sync` on Base Sepolia (constructor) | [src/Snapline.sol#L173-L175](src/Snapline.sol#L173-L175) |
| Subscriptions 2 and 3: vault `VaultPaused` / `VaultUnpaused` on Unichain Sepolia (feedback) | [src/Snapline.sol#L314-L324](src/Snapline.sol#L314-L324) |
| Decision rules: price move and depth drop vs reference, trip or refresh the reference | [src/Snapline.sol#L198-L235](src/Snapline.sol#L198-L235) |
| State kept across events (`state`, `epoch`, reference price/depth, trip data, retries) | [src/Snapline.sol#L70-L95](src/Snapline.sol#L70-L95) |
| State machine `ARMED -> TRIPPED -> PAUSED -> ARMED` | [src/Snapline.sol#L26-L31](src/Snapline.sol#L26-L31), feedback handlers [#L250-L264](src/Snapline.sol#L250-L264) |
| Retries: same-epoch re-send while `TRIPPED`, up to `MAX_RETRIES = 3`, after `retryAfter` seconds | [src/Snapline.sol#L236-L245](src/Snapline.sol#L236-L245) |
| Callback request (`requestCallbackV_1_0`, failure logged, no revert) | [src/Snapline.sol#L266-L287](src/Snapline.sol#L266-L287) |
| Epoch compare-and-set on the vault: pauses only if not paused, `epoch > lastEpoch` and the watch is active | [src/ProtectedVault.sol#L103-L123](src/ProtectedVault.sol#L103-L123) |

Each trip opens a new epoch ([Snapline.sol#L223](src/Snapline.sol#L223)). Retries and duplicate deliveries carry the same epoch, so the vault applies the first one and turns the rest into a `Conflict` event with no second pause.

## Anti-spoofing

- `react()` is `onlySystem`. Only the Reactive system contract can call it ([Snapline.sol#L183](src/Snapline.sol#L183)).
- Snapline accepts a log only if its chain id, emitting contract and topic0 match the watched pair or the configured vault ([Snapline.sol#L186-L194](src/Snapline.sol#L186-L194)).
- `ProtectedVault.pause()` has two guards ([ProtectedVault.sol#L109](src/ProtectedVault.sol#L109)):
  - `onlyServiceProvider`: only the Unichain callback proxy may call it.
  - `onlyCallbackSender(rvmSender_)`: the first argument must be the Snapline address. Reactive Network overwrites that argument with the address of the contract that really made the request ([Snapline.sol#L272](src/Snapline.sol#L272)).
- Both addresses are fixed when the vault is deployed ([ProtectedVault.sol#L83](src/ProtectedVault.sol#L83)).
- A direct call, or a callback requested by any other reactive contract, reverts. This is fuzz-tested in `testFuzz_T10_DirectCallReverts` and `testFuzz_T10_ForeignReactiveContractReverts`.

## Human-only unpause

Snapline can only pause. It has no way to unpause.

- **Unpause:** only the vault owner can call `unpause()` ([ProtectedVault.sol#L134-L137](src/ProtectedVault.sol#L134-L137)). It emits `VaultUnpaused`, and that event is what re-arms Snapline. On re-arm, Snapline resets its reference to the current market, not the pre-incident price ([Snapline.sol#L256-L264](src/Snapline.sol#L256-L264)).
- **Manual pause:** the owner can also pause by hand with `ownerPause()`. Snapline sees that pause too and stands down.
- **Stuck trip:** if a trip is never confirmed, for example because the vault ran out of callback funds, the owner can close it with `rearm()` ([Snapline.sol#L329-L334](src/Snapline.sol#L329-L334)).

## Honest limits

- **Single-transaction attacks.** Snapline does not stop single-transaction flash-loan attacks, and it cannot. If an attacker manipulates the pool and exits in the same transaction, or the same block, it is all over before any event reaches Lasna.
- **The 2-5 s window.** Exits inside the time from swap to pause (median 2 s chain clock, up to about 6 s wall clock) still go through. Snapline narrows the window. It does not close it.
- **Coarse signals.** The signals are price and depth of one pool against thresholds. They will miss attacks that do not move that pool, and they can trip on a real, large market move. Tripping on a real move is safe, because a false trip only pauses the vault until a human checks it.
- **Gas credit on Lasna.** A reactive contract pays for each run from its balance on Lasna; once its debt passes its balance, the network stops running it and missed events are not replayed. 1 REACT lasted about 50 reactive txs here, and loop 24's feedback was lost that way. Fix: fund it and call the public `coverDebt()` ([Snapline.sol#L374](src/Snapline.sol#L374)), and watch `debt(address)` on the system contract `0x8888...8888`.
- **Test setup only.** This is a testnet deployment with a mock pool and a simple deposit vault. It has not been audited.

## Why it matters

- Theft from crypto platforms was $2.2B in 2024 and $3.4B in 2025 (Chainalysis). Price manipulation is now about 1 in 8 hacks, up from 1 in 17 in 2022 (TRM Labs). Sources: [Help Net Security](https://www.helpnetsecurity.com/2024/12/19/cryptocurrency-hackers-stole-2-2-billion-from-platforms-in-2024/), [The Block](https://www.theblock.co/news/regulation/2025-12-18-crypto-hack-2025-chainalysis-382477), [Crypto Briefing](https://cryptobriefing.com/trm-labs-record-price-manipulation-exploits-2026/).
- Many drains are not one transaction. Nomad was drained over about 8 hours by 300+ addresses, and Harvest over about 8 minutes. Sources: [Coinbase](https://www.coinbase.com/blog/nomad-bridge-incident-analysis), [CoinJournal](https://coinjournal.net/news/harvest-finance-admit-engineering-error-led-to-24m-theft).
- Detection is often fast, but the response is slow:
  - Moonwell spotted a mispriced cbETH oracle within minutes. Liquidations still ran through a 5-day timelock and left $1.78M of bad debt.
  - Euler disabled its vulnerable module the day after a $197M loss.

  Sources: [The Block](https://www.theblock.co/post/390302/defi-lending-protocol-moonwell-hit-with-1-8-million-bad-debt-after-oracle-misconfiguration), [Cointelegraph](https://cointelegraph.com/news/euler-finance-blocks-vulnerable-module-working-on-recovering-funds).
- Our measured number against those: swap to pause in a median 2 s, p95 3 s (chain clock), and 6.2 s worst case on the wall clock, over 23 live loops.

## Run it yourself

You need Foundry and Python 3. Copy `.env.example` to `.env` and fill it in. Use a testnet key only.

```sh
make build
make test               # 36 tests, offline
make deploy-origin      # tokens + MockPair + liquidity on Base Sepolia -> set PAIR_ADDRESS
make deploy-reactive    # Snapline on Lasna (funded with lREACT)       -> set SNAPLINE_ADDRESS
make deploy-dest        # svUSD + ProtectedVault on Unichain Sepolia   -> set VAULT_ADDRESS
make set-vault          # wires the feedback subscriptions (once)
make attack             # one big swap on the pool; the vault pauses a few seconds later
make status             # read-only: reserves, Snapline state/epoch, vault paused()
make latency LOOPS=20   # live latency loops (sends testnet txs)
make latency-stats      # summary of deployments/latency.csv
make drain-demo         # with/without demo (needs CONTROL_VAULT_ADDRESS)
```

Design notes: [docs/DESIGN.md](docs/DESIGN.md).

## Tests

`forge test` runs 36 tests in 3 suites, all passing. The fuzz runs are set to 1024 in `foundry.toml`.

- [test/FaultScenarios.t.sol](test/FaultScenarios.t.sol), 17 tests: trips, retries, duplicate and stale epochs, feedback and re-arm, retire.
- [test/AccessControl.t.sol](test/AccessControl.t.sol), 12 tests: spoofed callbacks, owner-only functions.
- [test/NoRevertFuzz.t.sol](test/NoRevertFuzz.t.sol), 7 fuzz tests: `react()` never reverts on random logs, reserves, vault events or event sequences, in any state.

## Licence

MIT. See [LICENSE](LICENSE).
