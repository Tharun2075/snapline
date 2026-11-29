# Snapline live loop 1 (2026-11-29, testnets)

Result: Base Sepolia swap -> Lasna react() tripped -> Unichain Sepolia vault paused -> Snapline stood down (PAUSED).
Swap to pause: 2 s of chain time (block timestamps 1795966915 -> 1795966917), 5.41 s wall clock (swap sent until the pause log was seen).

| Step | Chain | Tx | Block | Timestamp (UTC, unix) |
|---|---|---|---|---|
| Attack swap (90.93e18 snETH into MockPair, 10% of the reserve) | Base Sepolia 84532 | 0xbcaa1849ee2a67d6801762f761428ec23ef2ac88f53c57099cdd2d04696044ab | 65225231 | 1795966915 |
| react(): Observed + Tripped(epoch 1, originTxHash = swap tx) | Reactive Lasna 5318007 | 0xe6d8b8ad0b0ef8fec6e3ea9b2526373c02d31b42508fdb5440df14f374145232 | 9546382 | 1795966914 |
| Callback pause() via proxy 0x775c...66C1: VaultPaused | Unichain Sepolia 1301 | 0xd9463451f5f7231b82352c93345250e38f4a34805edded1ed1d153b944c5cfb9 | 69114489 | 1795966917 |
| react(): VaultPauseSeen -> state PAUSED (2) | Reactive Lasna | 0x55fd61e427b9f3a04a7b04e690c9646d0e9ab56c0976037300315190a7572b39 | 9546384 | 1795966916 |

Note: Lasna stamps its blocks about 1 s behind Base and Unichain (the react block reads 914, one second before the swap's 915). The sequencer clocks are not aligned, so read the 2 s as ±1 s.

Before: this is row 2 of deployments/latency.csv. Row 1 (swap 0xa08c07acd7cad86c3f47d6c4ee2f2f4b8e16c229c4ad82fc7571dd78cec0983f, Base block 65224602) was the first pool event Snapline ever saw, because the pool was seeded before Snapline was deployed. Snapline therefore set its reference from it (Baseline event, Lasna tx 0x16cebcb00789e6dbc5a0f7f6e2eb75fd2ea91174a220f57f50d164b4406a2930, block 9546265, timestamp 1795966788) instead of tripping. That is the designed behaviour, not a missed trip.

Explorers:
- https://sepolia.basescan.org/tx/0xbcaa1849ee2a67d6801762f761428ec23ef2ac88f53c57099cdd2d04696044ab
- https://lasna.reactscan.net/tx/0xe6d8b8ad0b0ef8fec6e3ea9b2526373c02d31b42508fdb5440df14f374145232
- https://sepolia.uniscan.xyz/tx/0xd9463451f5f7231b82352c93345250e38f4a34805edded1ed1d153b944c5cfb9
- https://lasna.reactscan.net/tx/0x55fd61e427b9f3a04a7b04e690c9646d0e9ab56c0976037300315190a7572b39

Addresses: deployments/testnet.json.
Re-check: cast call 0x4aB87A99Cb6fD46251c209a27F7Dad36E7743721 "paused()(bool)" --rpc-url https://sepolia.unichain.org
