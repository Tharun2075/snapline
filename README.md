# Tripwire

A security circuit breaker for Reactive Network (Track 1, "Every Second Counts"). When a swap moves a Base Sepolia pool too far, Tripwire pauses a vault on Unichain Sepolia about 2 seconds later. No keeper or off-chain bot is involved. It is not a stop-loss: it holds no user funds, makes no trades and can only call `pause()`. Only a human can unpause the vault.

## How it works

```mermaid
flowchart LR
    A["Base Sepolia (84532)<br/>MockPair: swap emits Sync"] -->|"Sync log"| B["Reactive Lasna (5318007)<br/>Tripwire.react()<br/>price / depth check"]
    B -->|"callback: pause(watchId, epoch, ...)"| C["Unichain Sepolia (1301)<br/>callback proxy -> ProtectedVault.pause()"]
    C -->|"VaultPaused / VaultUnpaused logs"| B
    H["Human owner"] -->|"unpause() (only way out)"| C
```

1. A swap on the watched pool emits `Sync(reserve0, reserve1)`.
2. Tripwire's `react()` runs on Lasna. It recomputes price and depth from the reserves and compares them with its reference values. If price moves more than 5% or depth drops more than 30% (the deployed settings, readable on chain as `priceDeviationBps()` and `depthDropBps()`), it opens a new epoch and requests a `pause()` callback.
3. Reactive Network delivers the callback through the Unichain Sepolia callback proxy. The vault checks who sent it and pauses.
4. The vault's `VaultPaused` event goes back to Tripwire, which then stands down (state `PAUSED`). Tripwire re-arms only after the vault's `VaultUnpaused` event, which only the owner can cause.

## Proof of loop (loop 1, 2026-11-29)

| hop | chain | tx | block | chain time |
|---|---|---|---|---|
| 1. attack swap (100e18 token0, about a 17% price move) | Base Sepolia | [0xbf3249...7154](https://sepolia.basescan.org/tx/0xbf32497067307cff95dbe89b588f8b82b9400f5cd4f33e463ef106fbbd037154) | 65203676 | 1795962604 |
| 2. `react()` emits `Tripped` (epoch 1, reason 1 = price) | Reactive Lasna | [0x879672...a2a5](https://lasna.reactscan.net/tx/0x87967253f6845c10af99cbfd40ed32713d2c3e83145b706516cf0759df3aa2a5) | 9542414 | 1795962604 |
| 3. callback `pause()` emits `VaultPaused` | Unichain Sepolia | [0x02b61f...ac21d](https://sepolia.uniscan.xyz/tx/0x02b61fe95ccee7102b30dc8fa0a83808893a5ce50eab9a947b338c0684eac21d) | 69110179 | 1795962607 |
| 4. feedback: `VaultPauseSeen`, Tripwire goes to `PAUSED` | Reactive Lasna | [0x388c97...6d84](https://lasna.reactscan.net/tx/0x388c97074751599a1cbc588c585607271579c7e801752f2b9251fd9439b66d84) | 9542416 | |

From swap to pause took 3 s of chain time. All tx hashes and the full write-up are in [deployments/LOOP-1.md](deployments/LOOP-1.md).

You can check the vault's state yourself. Since then, the latency runs have unpaused and re-paused it 22 times, so `paused()` may return either value. The tx logs above are the proof.

```sh
cast call 0xa7256307B920688b9c389e0A3326C8546e08FC1d "paused()(bool)" --rpc-url https://sepolia.unichain.org
```

## Contract addresses

| chain | contract | address |
|---|---|---|
| Base Sepolia (84532) | MockPair (watched pool) | [0x468DbeAA5b3f5911085d4651d766ED82eC5d2A49](https://sepolia.basescan.org/address/0x468DbeAA5b3f5911085d4651d766ED82eC5d2A49) |
| Base Sepolia | token0 / token1 | `0x091A4C6B8A0564dE7C4F7586aE9FAe0270a0c0d0` / `0xa7256307B920688b9c389e0A3326C8546e08FC1d` |
| Reactive Lasna (5318007) | Tripwire (reactive contract) | [0x091A4C6B8A0564dE7C4F7586aE9FAe0270a0c0d0](https://lasna.reactscan.net/address/0x091A4C6B8A0564dE7C4F7586aE9FAe0270a0c0d0) |
| Unichain Sepolia (1301) | ProtectedVault | [0xa7256307B920688b9c389e0A3326C8546e08FC1d](https://sepolia.uniscan.xyz/address/0xa7256307B920688b9c389e0A3326C8546e08FC1d) |
| Unichain Sepolia | vault asset (tvUSD) | `0x091A4C6B8A0564dE7C4F7586aE9FAe0270a0c0d0` |
| Unichain Sepolia | Reactive callback proxy | `0x775c9B990ADe401060B78D0e98684eEf8d2466C1` |
| Unichain Sepolia | control vault (drain demo, never pausable) | `0xF0AF4aDd6e7369c504AF9Bf41BE2bd14fA3BDFc6` |

The same address shows up on more than one chain because one deployer (`0x6e67dCa9C4B869407588dB8F125B92139790423F`) used the same nonces on each chain. Deploy txs are in [deployments/testnet.json](deployments/testnet.json).

## Latency (measured, 22 live loops)

Yes, latency is measured, on live testnets, in two ways.

| measure (seconds) | min | median | p95 | max |
|---|---|---|---|---|
| chain clock: pause block time minus swap block time | 1 | 2 | 3 | 3 |
| wall clock: swap sent until the pause log is seen | 4.16 | 5.22 | 6.16 | 6.24 |
| hop 1: Base inclusion | 1.20 | 1.21 | 1.24 | 1.26 |
| hop 2: to Lasna `react()` | 0.49 | 1.15 | 1.85 | 1.88 |
| hop 3: to Unichain `pause()` | 1.54 | 2.41 | 3.24 | 3.28 |

All 22 loops succeeded with 0 failures, and the owner never had to call `rearm()`.

**Method** ([script/latency.py](script/latency.py)). Each loop does the following:
1. The owner unpauses the vault.
2. The script waits until Tripwire is `ARMED` again.
3. It sends a swap of 10% of the reserve, about a 20% price move. Swaps alternate direction.
4. It polls all three chains until Tripwire is `PAUSED`.

p95 is nearest-rank (the 21st of 22 values). Raw rows are in [deployments/latency.csv](deployments/latency.csv).

**Caveats.**
- Block timestamps are whole seconds, and the three sequencers' clocks are skewed (Lasna is often stamped 1 s before Base). Read chain-clock numbers as ±1-2 s.
- The wall clock includes 0.25-0.4 s of polling and RPC lag, so it is an upper bound.

Full write-up: [deployments/LATENCY.md](deployments/LATENCY.md).

## Drain demo: with and without Tripwire

This demo uses two vaults with the same code, each holding 100 tvUSD.
- The **control** vault names `0x...dEaD` as its allowed callback sender, so Tripwire can never pause it.
- The **protected** vault names Tripwire.

One swap trips the wire, and then an attacker tries 10 withdrawals from each vault.

| | swap (Base Sepolia) | pause (Unichain Sepolia) | withdrawals that worked | balance after |
|---|---|---|---|---|
| control vault | [0x46496a...ebede](https://sepolia.basescan.org/tx/0x46496a0a8c042d24cc70bf8a9c5e352bcec3686fcce4ca4537ddf568fceebede) | none | 10 / 10 ([round 1](https://sepolia.uniscan.xyz/tx/0xdcbf85974aa7c8f58ca7d05dcce3ae1cf1eb17a471aafe8db8f34eeafd57d863)) | 100 -> 0 |
| protected vault | same swap | [0x0a74c7...1595](https://sepolia.uniscan.xyz/tx/0x0a74c75e735e21b9632f78c730d9b481fbd1c7ea35f65ec2be47bfabad111595) (epoch 24, 2 s after the swap) | 0 / 10, all reverted with `EnforcedPause()` ([round 1](https://sepolia.uniscan.xyz/tx/0xca16cf256d6d59fa18408df872059a512c12f80078da83fda31fafef06c58910)) | 100 -> 100 |

This was one run on testnets. The attacker script started withdrawing straight after the swap, about one tx every 1.2-1.5 s. The pause landed 2 s after the swap, and the first withdrawal landed 4-5 s after it, so the pause won. An attacker who exits in the same block as the swap would still win (see Honest limits). These are simple deposit vaults that stand in for a real drain. Details and every tx: [deployments/DRAIN-DEMO.md](deployments/DRAIN-DEMO.md).

## Where the reactive logic lives

| what | where |
|---|---|
| `react()` entry point: routes each log, never reverts | [src/Tripwire.sol#L183-L196](src/Tripwire.sol#L183-L196) |
| Subscription 1: pool `Sync` on Base Sepolia (constructor) | [src/Tripwire.sol#L173-L175](src/Tripwire.sol#L173-L175) |
| Subscriptions 2 and 3: vault `VaultPaused` / `VaultUnpaused` on Unichain Sepolia (feedback) | [src/Tripwire.sol#L314-L324](src/Tripwire.sol#L314-L324) |
| Decision rules: price move and depth drop vs reference, trip or refresh the reference | [src/Tripwire.sol#L198-L235](src/Tripwire.sol#L198-L235) |
| State kept across events (`state`, `epoch`, reference price/depth, trip data, retries) | [src/Tripwire.sol#L70-L95](src/Tripwire.sol#L70-L95) |
| State machine `ARMED -> TRIPPED -> PAUSED -> ARMED` | [src/Tripwire.sol#L26-L31](src/Tripwire.sol#L26-L31), feedback handlers [#L250-L264](src/Tripwire.sol#L250-L264) |
| Retries: same-epoch re-send while `TRIPPED`, up to `MAX_RETRIES = 3`, after `retryAfter` seconds | [src/Tripwire.sol#L236-L245](src/Tripwire.sol#L236-L245) |
| Callback request (`requestCallbackV_1_0`, failure logged, no revert) | [src/Tripwire.sol#L266-L287](src/Tripwire.sol#L266-L287) |
| Epoch compare-and-set on the vault: pauses only if not paused, `epoch > lastEpoch` and the watch is active | [src/ProtectedVault.sol#L103-L123](src/ProtectedVault.sol#L103-L123) |

Each trip opens a new epoch ([Tripwire.sol#L223](src/Tripwire.sol#L223)). Retries and duplicate deliveries carry the same epoch, so the vault applies the first one and turns the rest into a `Conflict` event with no second pause.

## Anti-spoofing

- `react()` is `onlySystem`. Only the Reactive system contract can call it ([Tripwire.sol#L183](src/Tripwire.sol#L183)).
- Tripwire accepts a log only if its chain id, emitting contract and topic0 match the watched pair or the configured vault ([Tripwire.sol#L186-L194](src/Tripwire.sol#L186-L194)).
- `ProtectedVault.pause()` has two guards ([ProtectedVault.sol#L109](src/ProtectedVault.sol#L109)):
  - `onlyServiceProvider`: only the Unichain callback proxy may call it.
  - `onlyCallbackSender(rvmSender_)`: the first argument must be the Tripwire address. Reactive Network overwrites that argument with the address of the contract that really made the request ([Tripwire.sol#L272](src/Tripwire.sol#L272)).
- Both addresses are fixed when the vault is deployed ([ProtectedVault.sol#L83](src/ProtectedVault.sol#L83)).
- A direct call, or a callback requested by any other reactive contract, reverts. This is fuzz-tested in `testFuzz_T10_DirectCallReverts` and `testFuzz_T10_ForeignReactiveContractReverts`.

## Human-only unpause

Tripwire can only pause. It has no way to unpause.

- **Unpause:** only the vault owner can call `unpause()` ([ProtectedVault.sol#L134-L137](src/ProtectedVault.sol#L134-L137)). It emits `VaultUnpaused`, and that event is what re-arms Tripwire. On re-arm, Tripwire resets its reference to the current market, not the pre-incident price ([Tripwire.sol#L256-L264](src/Tripwire.sol#L256-L264)).
- **Manual pause:** the owner can also pause by hand with `ownerPause()`. Tripwire sees that pause too and stands down.
- **Stuck trip:** if a trip is never confirmed, for example because the vault ran out of callback funds, the owner can close it with `rearm()` ([Tripwire.sol#L329-L334](src/Tripwire.sol#L329-L334)).

## Honest limits

- **Single-transaction attacks.** Tripwire does not stop single-transaction flash-loan attacks, and it cannot. If an attacker manipulates the pool and exits in the same transaction, or the same block, it is all over before any event reaches Lasna.
- **The 2-5 s window.** Exits inside the time from swap to pause (median 2 s chain clock, up to about 6 s wall clock) still go through. Tripwire narrows the window. It does not close it.
- **Coarse signals.** The signals are price and depth of one pool against thresholds. They will miss attacks that do not move that pool, and they can trip on a real, large market move. Tripping on a real move is safe, because a false trip only pauses the vault until a human checks it.
- **Test setup only.** This is a testnet deployment with a mock pool and a simple deposit vault. It has not been audited.

## Why it matters

- Theft from crypto platforms was $2.2B in 2024 and $3.4B in 2025 (Chainalysis). Price manipulation is now about 1 in 8 hacks, up from 1 in 17 in 2022 (TRM Labs). Sources: [Help Net Security](https://www.helpnetsecurity.com/2024/12/19/cryptocurrency-hackers-stole-2-2-billion-from-platforms-in-2024/), [The Block](https://www.theblock.co/news/regulation/2025-12-18-crypto-hack-2025-chainalysis-382477), [Crypto Briefing](https://cryptobriefing.com/trm-labs-record-price-manipulation-exploits-2026/).
- Many drains are not one transaction. Nomad was drained over about 8 hours by 300+ addresses, and Harvest over about 8 minutes. An automatic pause within seconds would have cut both short. Sources: [Coinbase](https://www.coinbase.com/blog/nomad-bridge-incident-analysis), [CoinJournal](https://coinjournal.net/news/harvest-finance-admit-engineering-error-led-to-24m-theft).
- Detection is often fast, but the response is slow:
  - Moonwell spotted a mispriced cbETH oracle within minutes. Liquidations still ran through a 5-day timelock and left $1.78M of bad debt.
  - Euler disabled its vulnerable module the day after a $197M loss.

  Sources: [The Block](https://www.theblock.co/post/390302/defi-lending-protocol-moonwell-hit-with-1-8-million-bad-debt-after-oracle-misconfiguration), [Cointelegraph](https://cointelegraph.com/news/euler-finance-blocks-vulnerable-module-working-on-recovering-funds).

## Run it yourself

You need Foundry and Python 3. Copy `.env.example` to `.env` and fill it in. Use a testnet key only.

```sh
make build
make test               # 36 tests, offline
make deploy-origin      # tokens + MockPair + liquidity on Base Sepolia -> set PAIR_ADDRESS
make deploy-reactive    # Tripwire on Lasna (funded with lREACT)       -> set TRIPWIRE_ADDRESS
make deploy-dest        # tvUSD + ProtectedVault on Unichain Sepolia   -> set VAULT_ADDRESS
make set-vault          # wires the feedback subscriptions (once)
make attack             # one big swap on the pool; the vault pauses a few seconds later
make status             # read-only: reserves, Tripwire state/epoch, vault paused()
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
