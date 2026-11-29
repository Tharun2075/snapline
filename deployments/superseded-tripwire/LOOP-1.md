# Tripwire live loop 1 (2026-11-29, testnets)

Result: Base Sepolia swap -> Lasna react() tripped -> Unichain Sepolia vault paused. paused() == true read back at 14:30:08Z.
Swap to pause: 3 s (block timestamps 1795962604 -> 1795962607).

| Step | Chain | Tx | Block | Timestamp (UTC) |
|---|---|---|---|---|
| Attack swap (100e18 token0 into MockPair, ~17% price move) | Base Sepolia 84532 | 0xbf32497067307cff95dbe89b588f8b82b9400f5cd4f33e463ef106fbbd037154 | 65203676 | 1795962604 |
| react(): Observed + Tripped(epoch 1, reason 1 price, originTxHash = attack tx) | Reactive Lasna 5318007 | 0x87967253f6845c10af99cbfd40ed32713d2c3e83145b706516cf0759df3aa2a5 | 9542414 | 1795962604 |
| Callback pause() via proxy 0x775c...66C1: VaultPaused | Unichain Sepolia 1301 | 0x02b61fe95ccee7102b30dc8fa0a83808893a5ce50eab9a947b338c0684eac21d | 69110179 | 1795962607 |
| react(): VaultPauseSeen -> state PAUSED (2) | Reactive Lasna | 0x388c97074751599a1cbc588c585607271579c7e801752f2b9251fd9439b66d84 | 9542416 | 1795962606 |

Note: the Lasna VaultPauseSeen timestamp (…606) is one second before the Unichain block timestamp (…607). The clocks on the two chains are not aligned, so treat the 3 s as approximate.

Before: baseline set by the seed addLiquidity Sync, react tx 0xc7a92ed68310da5cc51a8d00f404d11b0dda91cb9863ff2939fa08becabb036e (Lasna 9542395).
After: Tripwire state()=2, epoch()=1; vault paused()=true; proxy debt(vault)=0.

Explorers:
- https://sepolia.basescan.org/tx/0xbf32497067307cff95dbe89b588f8b82b9400f5cd4f33e463ef106fbbd037154
- https://lasna.reactscan.net/tx/0x87967253f6845c10af99cbfd40ed32713d2c3e83145b706516cf0759df3aa2a5
- https://sepolia.uniscan.xyz/tx/0x02b61fe95ccee7102b30dc8fa0a83808893a5ce50eab9a947b338c0684eac21d

Addresses: deployments/testnet.json in ~/projects/tripwire.
Re-check: cast call 0xa7256307B920688b9c389e0A3326C8546e08FC1d "paused()(bool)" --rpc-url https://sepolia.unichain.org
