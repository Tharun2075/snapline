# Snapline design notes

Three contracts on three chains:

| Contract | Chain | Role |
|---|---|---|
| `MockPair` | Base Sepolia (84532) | Uniswap V2 style pool we control; emits the real V2 `Sync` / `Swap` / `Mint` / `Burn` signatures. |
| `Snapline` | Reactive Lasna (5318007) | Reactive contract. Watches `Sync`, decides, requests the pause callback, listens to the vault's feedback. |
| `ProtectedVault` | Unichain Sepolia (1301) | Pausable vault. `pause(...)` only through the Callback Proxy and only for Snapline; compare-and-set. |

Flow: swap on the pair -> `Sync` -> `Snapline.react()` on Lasna -> `requestCallbackV_1_0` -> Callback Proxy on
Unichain calls `ProtectedVault.pause(...)` -> vault emits `VaultPaused` -> `Snapline.react()` sees it and stands down.

## Finding: where react() state lives (the "ReactVM" question)

The brief assumed the legacy Reactive model (ReactVM copy of the contract, a `vm` flag, RVM id = deployer).
The current library is **Reactive Omni** (`Reactive-Network/reactive-lib-omni` v0.1.0, which replaced
`reactive-lib`; the old lib has no `requestCallbackV_1_0`). Reading its source and the docs:

- There is **no ReactVM and no `vm` flag** in Omni. `react(LogRecord)` is an ordinary transaction that the
  system contract `0x8888…8888` sends to the deployed contract (`onlySystem` in `AbstractReactive`).
- So there is **one storage**: everything `react()` writes (reference price/depth, epoch, state machine,
  retries) persists like any contract storage, and the owner functions (`setVault`, `rearm`, `retire`,
  `withdraw`) see the same state. No mirroring between a network copy and an RVM copy is needed.
- Callbacks go out with `SYSTEM.requestCallbackV_1_0(CallbackConfiguration_V_1_0{chainId, recipient,
  gasLimit, payload})`, not by emitting a `Callback` event.
- The network **overwrites the first payload argument with the requesting reactive contract's address**.
  So the vault authorizes `rvmSender == Snapline's address` (not the deployer EOA as in the legacy docs) via
  `AbstractCallback(proxy, snapline)` + `onlyCallbackSender(rvmSender)`.

Design consequence: deploy order is Snapline (Lasna) -> vault (Unichain, needs Snapline's address) ->
`Snapline.setVault(vault)` (subscribes to the feedback events once the vault address is known).

## Decisions

1. **Trigger from one event (T6b).** `Sync` carries the post-swap reserves, so one log is enough for both
   checks: price `r1 * 1e18 / r0` against the reference (two-sided, bps) and depth `sqrt(r0 * r1)` drop against
   the reference depth (bps). Reason bits: 1 price, 2 depth, 3 both. No `Swap` subscription: it would add a
   second react() per swap (double the fee) with no information `Sync` lacks.
2. **Reference refresh by seconds, not blocks.** Base Sepolia runs about 5 blocks/s (pitfall). While armed
   and in band, the reference moves to the current price only after `refreshInterval` seconds, which limits
   slow step-by-step manipulation.
3. **Epochs (T6c, T6d).** Each trip opens a new epoch. The vault does compare-and-set: it applies a pause only
   when `!paused && epoch > lastEpoch && watchActive[watchId]`; otherwise it emits `Conflict(watchId, epoch,
   code)` and returns `false` **without reverting** (a revert would still cost the callback fee and could make
   the network retry). Two attackers in one block, or a duplicate callback, end as one state change plus
   `Conflict`.
4. **Feedback loop (T6c, T6f).** Snapline subscribes to the vault's `VaultPaused` / `VaultUnpaused`. Seeing
   `VaultPaused` (from Snapline or from the owner's manual pause) moves it to `PAUSED`: no new callback while
   the vault is stopped. Seeing `VaultUnpaused` re-arms and **re-baselines to the current reserves** (a human
   reviewed and reopened; judging against the pre-incident reference would re-trip at once). Snapline's epoch
   follows the vault's (`max`), so an outside edit can never make Snapline send a stale epoch.
5. **Retries.** If no `VaultPaused` comes back, a later `Sync` re-sends the **same** epoch after `retryAfter`
   seconds, at most `MAX_RETRIES = 3` times; the vault makes duplicates no-ops. After that the owner can
   `rearm()` from `TRIPPED`.
6. **react() never reverts (T8).** All guards are early returns. `requestCallbackV_1_0` is wrapped in
   `try/catch` (emits `CallbackRequestFailed`, trip stays open for retry). The only revert left is
   `onlySystem` itself, which is the access check. Fuzzed with 1024 runs over random LogRecords, random Sync
   payloads, random vault topics, random reserve sequences and every lifecycle state.
7. **Callback gas.** `callbackGasLimit` is a constructor argument checked `>= 100_000` (the network minimum);
   the default deploy uses 1,000,000.
8. **Events renamed.** The vault emits `VaultPaused(watchId, epoch, price, reason)` and
   `VaultUnpaused(by, epoch)` instead of `Paused(...)`/`Unpaused(...)` to avoid overloading OpenZeppelin
   `Pausable`'s `Paused(address)`/`Unpaused(address)`, which would make topic matching ambiguous.
9. **Human controls (T15).** Vault owner: `ownerPause`, `unpause`, `retireWatch`. Snapline owner: `retire`
   (unsubscribes everything, react() then ignores all logs), `withdraw` of lREACT, `rearm`. Both contracts
   expose `coverDebt()`; funding is by payable constructor, plain transfer, or the proxy's `depositTo`.
10. **Deploy tooling.** Origin and destination use `forge script`; Snapline uses `forge create`, the route the
    Reactive docs show (a local `forge script` simulation cannot run the system contract's subscribe call).
11. **EVM version.** `cancun`, so the bytecode runs on Lasna and both OP-stack testnets.

## Home-made parts (and the rejected alternative)

| Part | Why home-made | Rejected alternative |
|---|---|---|
| `src/MockPair.sol` | Need a pool we fully control, with V2 event signatures, on a testnet | Uniswap `v2-core` pair: GPL-3.0 (not allowed for a SELL build) and needs a factory + router deploy |
| `test/utils/MockSystemContract.sol` | Offline tests need a system contract with `subscribe` / `unsubscribe` / `requestCallbackV_1_0` | `Reactive-Network/reactive-test-lib`: targets the legacy API (Callback events, RVM ids), no `requestCallbackV_1_0` |
| `src/TestToken.sol` | Open-mint test ERC20 for the demo | It is a thin wrapper over OpenZeppelin `ERC20`; OZ ships no open-mint token |

## Open points

1. **Library licence.** `reactive-lib-omni` has no LICENSE file (GitHub licence: none; files say
   `SPDX-License-Identifier: UNLICENSED`). We import it unmodified as a submodule; our own files are MIT.
   Needs a decision (ask Reactive to add a licence, or accept it as the platform's own SDK used as intended).
2. **Callback sender identity.** Code follows the current lib + docs (first argument = reactive contract
   address). The docs' debugging page still has legacy text saying "deployer". If the first live loop fails
   with `CallbackNotAuthorized`, redeploy the vault with the deployer address as `snapline_` (cheap on
   testnet).
3. **Proxy address.** Unichain Sepolia proxy `0x775c9B990ADe401060B78D0e98684eEf8d2466C1` is from the docs'
   origins-and-destinations table; confirm on the first live run (it is an env override, `CALLBACK_PROXY`).
4. **Thresholds.** Defaults (5 % price, 30 % depth, 300 s refresh, 120 s retry) are demo values, not tuned.
5. **Latency script** (`script/latency.sh`) is a read-only stub, not yet run against live chains.
6. **Nothing deployed.** All of this is tested offline only (system contract and proxy simulated).
