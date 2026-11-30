# Snapline

[![CI](https://github.com/Tharun2075/snapline/actions/workflows/ci.yml/badge.svg)](https://github.com/Tharun2075/snapline/actions/workflows/ci.yml) (GitHub Actions on every push: `forge build`, 61 offline tests, docs link and line-ref checks)

**Demo video (2:36):** https://youtu.be/iBYbAQhViaQ

**Snapline stops a price-manipulation drain from running on.** When a swap moves a watched pool too far, Snapline pauses the lending market or vault that prices from it, with no off-chain bot or hot key to keep alive. Reactive Network, Track 1 ("Every Second Counts").

- **Lending bad debt, live worst case (3 runs):** a spot-priced vault capped at 50,000 slUSD of borrows per block; one manipulation swap, then a max borrow every block. Without Snapline: **137,162 slUSD bad debt per run**. With Snapline: **0** in every run, paused 2 blocks after the swap; by design at most 150,000 can leave in that window, under the 200,000 collateral value. A same-transaction (atomic, flash-style) attack still gets one block's room: no after-the-fact reaction can stop it. [Details](#lending-market-drain-the-headline-result).
- **Concurrent race with a keeper bot (23 runs):** a drainer takes 10 of 100 svUSD per round from three vaults at once. Median loss: unprotected **100**, Snapline **20**, keeper checking every block **30**. With the keeper process down (3 runs) its vault lost **100**; Snapline still lost 20.
- **Honest about the keeper:** a per-block keeper is a near-tie on speed (Snapline better in 12 runs, worse in 7, 4 ties). The edge: no 24/7 server, no hot key with pause rights, no single operator, an on-chain record of every decision.
- **Speed:** swap to pause median **2 s**, p95 3 s (chain clock), 22 of 22 live loops on the seeded v2 deployment.

It does **not** stop same-transaction (atomic, flash-loan) attacks; no after-the-fact reaction can ([limits](#honest-limits)). It holds no funds, makes no trades and can only call `pause()`; only a human unpauses.

## How it works

```mermaid
flowchart LR
    A["Base Sepolia (84532)<br/>MockPair: swap emits Sync"] -->|"Sync log"| B["Reactive Lasna (5318007)<br/>Snapline.react()<br/>price / depth check"]
    B -->|"callback: pause(watchId, epoch, ...)"| C["Unichain Sepolia (1301)<br/>callback proxy -> ProtectedVault.pause()"]
    C -->|"VaultPaused / VaultUnpaused logs"| B
    H["Human owner"] -->|"unpause() (only way out)"| C
```

1. A swap on the watched pool emits `Sync(reserve0, reserve1)`.
2. Snapline's `react()` runs on Lasna. If price moves more than 5% or depth drops more than 30% against its reference, it opens a new epoch and requests a `pause()` callback.
3. Reactive Network delivers the callback through the Unichain callback proxy. The vault checks who sent it and pauses.
4. The vault's `VaultPaused` event goes back to Snapline, which stands down (`PAUSED`). It re-arms only after `VaultUnpaused`, which only the owner can cause.

**Why it needs Omni's ~1 s blocks.** The loop has three block inclusions, and every second is a second the attacker keeps withdrawing; on a 7 s or 12 s chain the middle hop alone could wait 7-12 s. We measured a keeper checking every 12 s on the same pool: median **7 s** swap to pause (p95 9 s, 11 loops) against Snapline's 2 s.

## Lending-market drain (the headline result)

A lending vault ([`src/LendingVault.sol`](src/LendingVault.sol)) lends up to 75% of collateral priced at the pool's **spot reserves**. One swap lifts the price from 2,000 to 4,495.5, so 100 slETH (worth 200,000 slUSD) backs 337,162 slUSD. The capped version ([`src/RateLimitedLendingVault.sol`](src/RateLimitedLendingVault.sol)) also lets at most 50,000 leave per block, so before the pause at most `cap x (blocks swap->pause + 1)` = 150,000 can leave. Both vaults below use the same contract and cap on Unichain Sepolia; the attacker deposits 100 slETH in each, swaps, calls `borrowMax()` on each every block (pre-signed).

| 3 live worst-case runs | borrowed (slUSD) | bad debt per run (slUSD) | pause |
|---|---|---|---|
| control (cap, no Snapline) | 337,162 in each run | **137,162** in each run | none |
| protected (cap + Snapline) | 100,000 in each run (bound 150,000) | **0** in each run | 2 blocks after the swap, e.g. [run 1](https://sepolia.uniscan.xyz/tx/0x89557c2a2938fc22ccd8007e8ccb8d092ac3cdb9b892f8a5bbceb468df00a2ab) |

The cap alone only slows the drain (8 blocks); the pause ends it. Window: 2 blocks (~2 s), so the bound is 3 blocks of cap. A same-transaction or same-block attack gets one block's room (50,000) and no reaction can stop it. Earlier paced runs, uncapped vault: 130,000 bad debt unprotected, 0 protected. Mock pool. Every tx, options weighed, limits: [deployments/LENDING-DEMO.md](deployments/LENDING-DEMO.md), records [lending-worstcase.json](deployments/lending-worstcase.json), [lending-demo.json](deployments/lending-demo.json).

## Keeper comparison (measured)

The usual alternative is an off-chain keeper bot with a pause role. We ran one ([script/keeper.py](script/keeper.py), same trip rule, pre-signed pause tx) against its own vault on the same pool and swaps. Runs: [deployments/KEEPER-BASELINE.md](deployments/KEEPER-BASELINE.md), rows [deployments/keeper-race.csv](deployments/keeper-race.csv).

| | n | swap to pause, chain s median / p95 |
|---|---|---|
| Snapline, run 1 (same swaps as the per-block keeper) | 12 | 2 / 3 |
| keeper checking every Base block | 12 | 3 / 4 |
| Snapline, run 2 (same swaps as the 12 s keeper) | 11 | 2 / 3 |
| keeper checking every 12 s | 11 | 7 / 9 |

Concurrent race, loss in svUSD (10 of 100 per round from all three vaults at once):

| Vault | keeper running, n = 23: median (min-max), mean [95% CI] | keeper stopped, n = 3: median (min-max) |
|---|---|---|
| unprotected | 100 (100-100), 100.0 | 100 (100-100) |
| Snapline | 20 (20-20), 20.0 | 20 (20-20) |
| per-block keeper | 30 (10-30), 22.2 [18.7-25.7] | 100 (100-100), never paused |

CI: bootstrap of the mean, 10 000 resamples.

Deposit-vault demo (one run): the attacker took 100 of 100 svUSD from the control vault and 0 from the Snapline vault, paused 2 s after the swap. Every tx: [deployments/DRAIN-DEMO.md](deployments/DRAIN-DEMO.md).

## Real incidents: would Snapline have fired?

Estimates. Snapline only helps when the drain runs over several blocks and moves the pool it watches.

| incident | loss | how it ran | would Snapline have helped? |
|---|---|---|---|
| Harvest Finance, 2020-10-26 ([rekt](https://rekt.news/harvest-finance-rekt/)) | $33.8M | 32 swap-and-withdraw cycles over about 7 minutes, each moving a Curve pool price | Likely, in part: the first ~$11.4M swap trips; that cycle goes through, the ~31 later ones would hit a paused vault. |
| Mango Markets, 2022-10-11 ([rekt](https://rekt.news/mango-markets-rekt/), [Solidus](https://www.soliduslabs.com/post/mango-hack)) | ~$115M bad debt | MNGO price pumped, then $116M borrowed; it "unfolded in 40 minutes" | Partial fit: only if Snapline watched the venue that set the oracle price, which was not one on-chain pool. |
| Inverse Finance, 2022-04-02 ([rekt](https://rekt.news/inverse-finance-rekt/)) | ~$15.6M | price of a thin pool pushed up and held "across multiple blocks", then borrowed against | Weakest fit: a pause after the first block would precede the borrow; tx count and timing not confirmed. |

## Proof of loop (v2, current)

Seeded v2 deployment, 2026-11-30. Loop 1 is the **first swap after deploy**, and it already tripped, because the deploy seeded the reference price. The first 10 of the 22 loops; all 22 paused the vault:

| loop | swap (Base Sepolia) | `react()` (Lasna) | epoch | `pause()` (Unichain Sepolia) | chain s | wall s |
|---|---|---|---|---|---|---|
| 1 | [0xcd6a…1d93](https://sepolia.basescan.org/tx/0xcd6a9cfed63954b3b56bf185b8971893c227a8456d4a294bd2616735bf741d93) | [0x4125…0b85](https://lasna.reactscan.net/tx/0x41255d1d4a5246ccbb2e1202b6e4b630caf83609a354d53ca922479320bb0b85) | 1 | [0x847b…122d](https://sepolia.uniscan.xyz/tx/0x847b521c3b061d7c610cfdcf95dd36dc988acf7ce9a41b6cc807a16ae860122d) | 2 | 4.76 |
| 2 | [0x5734…81c1](https://sepolia.basescan.org/tx/0x5734ecf856277d5d65e019804f34910a4dbc2de7d094445469c7d64f9e3a81c1) | [0x3b9f…bc25](https://lasna.reactscan.net/tx/0x3b9f04f5f1b1b65dc09a1856795cceed9f4e330a2f9801b488a899474704bc25) | 2 | [0x1d03…f9e4](https://sepolia.uniscan.xyz/tx/0x1d03dbd02b41f144e209632512cd12ed2e8b962784f0305ad45fe6661f9fb9e4) | 2 | 4.96 |
| 3 | [0xe4a2…2cf8](https://sepolia.basescan.org/tx/0xe4a2592d755f61e7044b4544f00d38f5b80ca858f2d62a2dc4119c1f197a2cf8) | [0x5c93…9c84](https://lasna.reactscan.net/tx/0x5c934c35283e446a3ecc0b9d825477c3ed7244bd29aa208c0b7c876b8e7c9c84) | 3 | [0xd410…1b66](https://sepolia.uniscan.xyz/tx/0xd410010cde31aeb0f289d015a0623e39fc349edcc78de5469050d3b1bbab1b66) | 2 | 3.67 |
| 4 | [0x3004…9e25](https://sepolia.basescan.org/tx/0x30047864083fdeb51fd8d7fb33c0136d7fee3ad7675d71a282c3873222ed9e25) | [0x4d12…c9b2](https://lasna.reactscan.net/tx/0x4d1272894f621d4ca089d2840e18b4f6d91460121245e60cb57335c575e2c9b2) | 4 | [0x803b…e08a](https://sepolia.uniscan.xyz/tx/0x803b665d8c317d911feab12717cde39c05f713fe296c7dcad946cccbcaebe08a) | 2 | 5.54 |
| 5 | [0x7986…35bb](https://sepolia.basescan.org/tx/0x7986a2b50cd214c9adc375cd4e1b83d54ea469ae0b2d55256d3e8cae1835a3bb) | [0x311b…1fe7](https://lasna.reactscan.net/tx/0x311b007fc1acdb6be635bd8ff2bf974a7b3bcb0effddf27cdbc5b5040c7e1fe7) | 5 | [0xfc26…0ed8](https://sepolia.uniscan.xyz/tx/0xfc26abb8a666ddac688c395b64248c71169078a19d02c5d211c35aaf58690ed8) | 3 | 5.43 |
| 6 | [0xd40f…916c](https://sepolia.basescan.org/tx/0xd40ffe102fb14cb049d1a6a85b403e219a67cc763aa0f628be1f6f7f69f4916c) | [0xdf9e…fba8](https://lasna.reactscan.net/tx/0xdf9e7072e40271fcc2e4eae67e1b180f9852d6b319ccaddfa4125bd44586fba8) | 6 | [0x7e16…f325](https://sepolia.uniscan.xyz/tx/0x7e163a0c63152ede23e924ac36da09329f7f2cb6009349e5e386fc094a59f325) | 2 | 4.60 |
| 7 | [0x06ad…0797](https://sepolia.basescan.org/tx/0x06ad931069214948d0fdba466ee1aba5bb51aaa4efd7dc4311f4e6180d550797) | [0x4629…b8e4](https://lasna.reactscan.net/tx/0x46292eab9bec22062bf6de12b2c496d09e5fd16e0a69c87165ac43865c83b8e4) | 7 | [0x73ac…8a37](https://sepolia.uniscan.xyz/tx/0x73ac0285f76ba3c37bf8ee2e254864703ffd548086f7a88be56736be6ca48a37) | 3 | 6.14 |
| 8 | [0x2d31…867f](https://sepolia.basescan.org/tx/0x2d3185c3b47f089c134651c10eaef8daab29aeb8956f9395dacaf3f5148f867f) | [0xc283…456e](https://lasna.reactscan.net/tx/0xc283fef460894b1ba428fb4f7a4242f61c6a887ff66fa4891ec34b305500456e) | 8 | [0xf097…2792](https://sepolia.uniscan.xyz/tx/0xf09708d447e345c1f343671d7e28f5c643e6c2432cb67a86b5512b96aeb22792) | 2 | 4.45 |
| 9 | [0x61d9…61a5](https://sepolia.basescan.org/tx/0x61d94cede84048226c8763b638bfa2870816008c5bdccef2655a964e840861a5) | [0x3d75…ad63](https://lasna.reactscan.net/tx/0x3d75116a602afec6f017a6322a158dc80070818bed2896e9d1205c7114faad63) | 9 | [0x8c30…3226](https://sepolia.uniscan.xyz/tx/0x8c307191e13424f089ec77f46e8927fcbdf51c1b742aac56e2c3a0e5a2453226) | 3 | 5.36 |
| 10 | [0x153c…f9fc](https://sepolia.basescan.org/tx/0x153cf1bb2061e50bb5605a1b2a63780b75ead4ccba589e80fec148bfc792f9fa) | [0x67ca…b2a3](https://lasna.reactscan.net/tx/0x67ca2f4941719b3466729b5b026253611717778bfde2e6daa13036a58940b2a3) | 10 | [0x1a6c…079b](https://sepolia.uniscan.xyz/tx/0x1a6c0ca6015e56e27cb25a00597b239883536424ebb5e20fcbf09ad66cad079b) | 3 | 6.21 |

All 22 loops (13 at 2 s, 9 at 3 s): chain clock (pause block time minus swap block time) min 2 / median **2** / p95 3 / max 3 s; wall clock (swap sent until the pause log is seen) 3.67 / 5.15 / 6.14 / 6.21 s.

Raw: [deployments/latency-v2.csv](deployments/latency-v2.csv) (`make latency-stats`); method: [deployments/LATENCY.md](deployments/LATENCY.md#v2-seeded-2026-11-30), [docs/RUN.md](docs/RUN.md#latency-method). Chain-clock numbers are ±1-2 s (whole seconds, skewed sequencers). No `rearm()` was needed.

**Reactscan export** ([deployments/reactscan-export.json](deployments/reactscan-export.json), from [script/reactscan_export.py](script/reactscan_export.py), public API, every execution with its tx hash), 2026-11-30: v2 **66 `react()` runs, 66 success, 22 callbacks**; lending **12 runs, 12 success, 3 callbacks**; v1 (history) **241 runs, 241 success, 73 callbacks**; debt 0 on all three; full export in [release data-2026-11-30](https://github.com/Tharun2075/snapline/releases/tag/data-2026-11-30).

**History, v1 (2026-11-29/30).** The demo video shows v1 loop 1 (swap 0:52, `react()` 1:02, `pause()` 1:12, feedback 1:19; drain demo 1:36-2:01), written up in [deployments/LOOP-1.md](deployments/LOOP-1.md). v1 ran 24 loops, 23 paused ([latency.csv](deployments/latency.csv)); it had no seed, so its first `Sync` only set the reference. After loop 24 its Lasna gas credit ran out, so every run now starts with `make debt-guard` ([script/debt_guard.sh](script/debt_guard.sh)), which calls `coverDebt()` when `debt(address)` is non-zero.

## Contract addresses

Sources verified on Blockscout/Sourcify. Deployer `0x6e67dCa9C4B869407588dB8F125B92139790423F`.

| set | chain | contract | address |
|---|---|---|---|
| v2 (current) | Base Sepolia (84532) | MockPair (watched pool, shared with v1) | [0xc81d938Ae751830f4ee5f0421313835Ce4129bdb](https://sepolia.basescan.org/address/0xc81d938Ae751830f4ee5f0421313835Ce4129bdb) |
| v2 | Reactive Lasna (5318007) | Snapline | [0xb595314aDD863B90d01D68f4475827F5637f040c](https://lasna.reactscan.net/address/0xb595314aDD863B90d01D68f4475827F5637f040c) |
| v2 | Unichain Sepolia (1301) | ProtectedVault | [0x6A555913a93d57a7656D8D48F426f7db21Ac350A](https://sepolia.uniscan.xyz/address/0x6A555913a93d57a7656D8D48F426f7db21Ac350A) |
| v2 | Unichain Sepolia | vault asset (svUSD) | `0xC77BAFDA9B385259438692cdfE19E37183E02776` |
| all | Unichain Sepolia | Reactive callback proxy | `0x775c9B990ADe401060B78D0e98684eEf8d2466C1` |
| lending | Unichain Sepolia | pool / control vault / protected vault | [0x93AF…325D](https://sepolia.uniscan.xyz/address/0x93AF1d96278ef7212dEF89CBf857cEa2B4Df325D) / [0x9272…83Dd](https://sepolia.uniscan.xyz/address/0x927248BaeB524FF7e50CfCb3DdA4Bc8A65ff83Dd) / [0xc040…8eCA](https://sepolia.uniscan.xyz/address/0xc0407e1A0aF041198e69a67E33df2cbb321E8eCA) |
| lending | Reactive Lasna | Snapline (lending instance) | [0x2700D513Dff6d1A7EDd8A9F673102aB07f65bA4F](https://lasna.reactscan.net/address/0x2700D513Dff6d1A7EDd8A9F673102aB07f65bA4F) |
| v1 (history) | Lasna / Unichain Sepolia | Snapline / ProtectedVault | `0x97e89A6C2E71c94fDb3819A1F1fBd29FC8361306` / `0x4aB87A99Cb6fD46251c209a27F7Dad36E7743721` (rest in [testnet.json](deployments/testnet.json)) |

Deploy txs: [testnet-v2.json](deployments/testnet-v2.json), [LENDING-DEMO.md](deployments/LENDING-DEMO.md). Read the vault:

```sh
cast call 0x6A555913a93d57a7656D8D48F426f7db21Ac350A "paused()(bool)" --rpc-url https://sepolia.unichain.org
```

## Where the reactive logic lives

| what | where |
|---|---|
| `react()`: routes each log, never reverts | [src/Snapline.sol#L192-L205](src/Snapline.sol#L192-L205) |
| Subscriptions: pool `Sync` (constructor), vault feedback | [#L182-L184](src/Snapline.sol#L182-L184), [#L323-L333](src/Snapline.sol#L323-L333) |
| Decision: price move / depth drop vs reference | [src/Snapline.sol#L207-L244](src/Snapline.sol#L207-L244) |
| State `ARMED -> TRIPPED -> PAUSED -> ARMED`, kept across events | [#L26-L31](src/Snapline.sol#L26-L31), [#L70-L95](src/Snapline.sol#L70-L95), feedback [#L259-L273](src/Snapline.sol#L259-L273) |
| Retries (same epoch, `MAX_RETRIES = 3`) and callback request | [#L245-L254](src/Snapline.sol#L245-L254), [#L275-L296](src/Snapline.sol#L275-L296) |
| Vault: sender guards, epoch compare-and-set | [src/ProtectedVault.sol#L103-L123](src/ProtectedVault.sol#L103-L123) |

Trimmed from the sources (`...` marks cut lines):

```solidity
// src/Snapline.sol:192-196: react() is callable only by the system contract
function react(LogRecord calldata log_) external onlySystem {
    if (state == State.RETIRED) return;
    if (log_.chainId == originChainId && log_.contractAddress == pair && log_.topic0 == SYNC_TOPIC0) {
        _onSync(log_);
    // ... L197-L203: vault VaultPaused -> stand down, VaultUnpaused -> re-arm

// src/Snapline.sol:224-244: the decision, in _onSync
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
    } else if (
        block.timestamp >= refUpdatedAt + refreshInterval && price != 0 && depth != 0
    ) {
        _setBaseline(price, depth); // quiet market: move the reference forward
    }
}

// src/ProtectedVault.sol:103-123: two sender guards, then the epoch compare-and-set
function pause(
    ...
) external onlyServiceProvider onlyCallbackSender(rvmSender_) returns (bool applied) {
    uint8 code = 0;
    if (paused()) code = CONFLICT_ALREADY_PAUSED;
    else if (epoch_ <= lastEpoch) code = CONFLICT_STALE_EPOCH;
    else if (!watchActive[watchId_]) code = CONFLICT_WATCH_INACTIVE;
    if (code != 0) {
        emit Conflict(watchId_, epoch_, code);
        return false;
    }
    lastEpoch = epoch_;
    _pause();
```

Each trip opens a new epoch ([Snapline.sol#L232](src/Snapline.sol#L232)). Retries and duplicate deliveries carry the same epoch, so the vault applies the first and turns the rest into a `Conflict` event with no second pause.

**Anti-spoofing.** `react()` is `onlySystem` ([Snapline.sol#L192](src/Snapline.sol#L192)), and Snapline accepts a log only if its chain id, emitter and topic0 match the watched pair or the configured vault ([Snapline.sol#L195-L203](src/Snapline.sol#L195-L203)). `ProtectedVault.pause()` has two guards ([ProtectedVault.sol#L109](src/ProtectedVault.sol#L109)): `onlyServiceProvider` (only the callback proxy may call) and `onlyCallbackSender(rvmSender_)` (the first argument must be Snapline; Reactive Network overwrites it with the real requester, [Snapline.sol#L281](src/Snapline.sol#L281)). Both addresses are fixed at deploy ([ProtectedVault.sol#L83](src/ProtectedVault.sol#L83)). Spoofed calls revert (fuzz-tested).

**Human-only unpause.** Only the vault owner can `unpause()` ([ProtectedVault.sol#L134-L137](src/ProtectedVault.sol#L134-L137)); its `VaultUnpaused` event re-arms Snapline, which resets its reference to the current market, not the pre-incident price ([Snapline.sol#L265-L273](src/Snapline.sol#L265-L273)). The owner can close an unconfirmed trip with `rearm()` ([Snapline.sol#L338-L343](src/Snapline.sol#L338-L343)).

## Run it yourself

You need Foundry and Python 3. Copy `.env.example` to `.env`, use a testnet key in an encrypted keystore (`cast wallet import snapline-deployer --interactive`). Keys, every `.env` variable and faucets: [docs/RUN.md](docs/RUN.md).

```sh
git clone --recursive https://github.com/Tharun2075/snapline && cd snapline
make build && make test # 61 tests, offline
make deploy-origin      # MockPair on Base Sepolia      -> PAIR_ADDRESS
make deploy-reactive    # Snapline on Lasna, seeded     -> SNAPLINE_ADDRESS
make deploy-dest        # ProtectedVault on Unichain    -> VAULT_ADDRESS
make set-vault          # feedback subscriptions (once)
make attack             # big swap: the vault pauses a few seconds later
make status             # read state
make debt-guard         # coverDebt() only if Lasna debt is non-zero
make latency LOOPS=20   # live loops (sends testnet txs)
make latency-stats      # summary of deployments/latency-v2.csv
```

Design notes: [docs/DESIGN.md](docs/DESIGN.md).

## Tests

`forge test`: 61 tests in 7 suites, fuzz runs 1024: [FaultScenarios](test/FaultScenarios.t.sol) 17 (trips, retries, stale epochs, re-arm), [AccessControl](test/AccessControl.t.sol) 12 (spoofed callbacks), [NoRevertFuzz](test/NoRevertFuzz.t.sol) 7, [LendingVault](test/LendingVault.t.sol) 10, [RateLimitedLendingVault](test/RateLimitedLendingVault.t.sol) 7 (control fully drained, protected within the bound for any latency), [KeeperVault](test/KeeperVault.t.sol) 5, [SeededBaseline](test/SeededBaseline.t.sol) 3.

```text
Ran 7 test suites in 114.00ms (676.71ms CPU time): 61 tests passed, 0 failed, 0 skipped (61 total tests)
```

CI runs `script/check_line_refs.py`: it fails if a cited `src/*.sol` line moved.

## Honest limits

- **Same-transaction attacks.** A swap and exit in one transaction or block (flash-loan style) ends before any event reaches Lasna; no after-the-fact reaction can stop it. A per-block cap limits it to one block's room.
- **The 2-6 s window.** Exits between swap and pause still go through; Snapline narrows the window; only a cap in the contract bounds what leaves in it.
- **Coarse signals.** One pool's price and depth against thresholds: misses attacks that do not move it; a real large move can trip it (a false trip only pauses until a human checks).
- **Gas credit on Lasna.** Each run is paid from the contract's Lasna balance; in debt it stops and missed events are not replayed (v1 loop 24). Fix: fund it, call the public `coverDebt()` ([Snapline.sol#L383](src/Snapline.sol#L383)), run the debt guard.
- **The reference at deploy.** The deploy seeds the reference from current reserves ([script/seed.py](script/seed.py)); a pool manipulated then gives a wrong seed. With no seed, the first `Sync` only sets the reference ([Snapline.sol#L218-L222](src/Snapline.sol#L218-L222)).
- **Keeper race.** One self-run keeper; RPC outages, gas spikes and redundant hosted keepers were not tested.
- **Test setup only.** Testnets, mock pools, vaults built for the demo (the lending vault uses spot on purpose). Not audited.

## Licence

MIT. See [LICENSE](LICENSE).
