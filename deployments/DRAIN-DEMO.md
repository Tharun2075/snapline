# Drain demo: same vault, with and without Snapline (live testnets, 2026-11-29)

## Setup
- **Protected vault** `0x4aB87A99Cb6fD46251c209a27F7Dad36E7743721` (Unichain Sepolia): the deployed ProtectedVault,
  wired to Snapline on Lasna.
- **Control vault** `0xaB48a578bBD168E900f1DE90D58e91B73bE77037` (Unichain Sepolia): the *same* ProtectedVault code
  and the same asset (svUSD `0x218A48C35FC4A5Dc865B2d864f69777B0f22c96e`), but its authorised reactive sender is
  `0x...dEaD`, so no Snapline callback can ever pause it. Deploy tx
  `0x3bc67f123610f9791ef66127f9a5df582d9301eb5a4b4090df09f45a82f03333`.
- The attacker account (the test deployer `0x6e67dCa9C4B869407588dB8F125B92139790423F`) deposited 100 svUSD in each
  vault (protected `0x5233b3424851ebebefffae069c21c341664dea14777ba76340975597f0776731`,
  control `0xc8563f2e2f6fda73a414adf4c4f256ff09d7f95129d8f2b50741c13c63f4a585`).
  Before the run: protected vault unpaused, Snapline ARMED (both read from chain by the script).

## What the attacker does (`script/drain.py`)
1. t=0: a price-crashing swap on the Base Sepolia MockPair (10% of reserve0, about a 20% move),
   tx `0x587313370c2ab130a912e260d7d98f8c2ae5a4b40ba78e418ae4a8a363b085ad` (block ts 1795967869).
2. Straight after, 10 rounds (one round every ~1.5 s): `withdraw(10 svUSD)` from the control vault, then from the protected
   vault. Each withdrawal has a fixed gas limit so a reverted one still lands on chain with a hash.

## Result (read from chain; full record `deployments/drain-demo.json`)
| | control (no Snapline) | protected (Snapline) |
|---|---|---|
| withdrawals that succeeded | 10 / 10 | 0 / 10 |
| attacker's balance in vault | 100 -> **0** (drained) | 100 -> **100** (kept) |

Snapline paused the protected vault in Unichain tx `0xb5d3dfbe8fba7dc08ca12a352398567a4a8cf0b5891e3a253b8d8f0ffca5b6d7`
(epoch 24, block ts 1795967871), 2 s after the swap on the chain clock. The attacker's first protected withdrawal
landed at ts 1795967873, already behind the pause. Every protected withdrawal reverted with
`EnforcedPause()` (0xd93c0665; checked by replaying round 1 at its block).

| round | control | control tx | protected | protected tx |
|---|---|---|---|---|
| 1 | ok | `0x28c43e40ee9b17d70f6ef4cca755fb26e5248f5d9b93e70ece840f9fb176abcb` | reverted (EnforcedPause) | `0x50a77147c25ab7d5730b16070bf8318adbc9ab5bb4b3ca2f2e7d3961086a28b3` |
| 2 | ok | `0x192ebdf25d455ab6a048c6a5e83f794295e2044281dbb19a4b3dccf01e23de70` | reverted (EnforcedPause) | `0x808350768aa992df666cd1e09610c4795e5f427750dc8a25bcf5d3f51be25b2c` |
| 3 | ok | `0x16c5949460230048c54736c80720b817e3ab711affcedf22feca28f77896c349` | reverted (EnforcedPause) | `0x6b4c76ee05c4ac5039e98d91d618340c93b57d7852dff9f92a4a9a95e0f0d997` |
| 4 | ok | `0x2d7f607f79aeaeefcff1143b2777b92f094cfaff482d1af65951c9d21b28bb04` | reverted (EnforcedPause) | `0x4174871e44644cc52686f8f5e02d59efc5ac4ac476b56993e2c1b3f1baf3d2ac` |
| 5 | ok | `0x2449d7cf3ebd63131f9318fa6f42fc5e186c606c7fb3cb086f5a36be1d84a8d5` | reverted (EnforcedPause) | `0xf75db2379d5c7374ead7ffce5cd5c9e940341c0bea7ab8cba8891322ce899fbb` |
| 6 | ok | `0x4950de163d04ed4d1225c9e3cee704b6467b1df3996cb99d268b0977567f1d93` | reverted (EnforcedPause) | `0x38a3e82497875479ebf8534e5fa80a500a8896707f744de99d1b2435b664bc9f` |
| 7 | ok | `0xd876ce4d11c24342e5a12610e95c2c513c7976c84cc03d049a8015be49c9ef1e` | reverted (EnforcedPause) | `0x132424b6df6fc3ff27872ed7acda49634c8f6fe6b955810068b5261dd99b55fc` |
| 8 | ok | `0x39f9c490a6cedd08e1f998fc4edea8794fe699c956925fe3d4bb69388220a5f5` | reverted (EnforcedPause) | `0xf6dc440889389981ed43a6c8db3b4cae10d85b55da87cbadf790610b4c10612c` |
| 9 | ok | `0x598927ebe07e1329314467b1771b985902a116d53603fcadc830446b0c76daa0` | reverted (EnforcedPause) | `0x34bb125d3b388e17aaccdd3dcdaeb6161a050d5e430fccad2f34feb49f938787` |
| 10 | ok | `0x76d66416d7e48043a89012a1e927ed9ec4cf2efa6dceb93cbc26de1e0ee336b0` | reverted (EnforcedPause) | `0x6f99bb6a10baae7f7f1ab648a7a70aa66aef72547720d23439ea97013604a39d` |
## Honest limits
- These are simple deposit vaults: a withdrawal only takes the caller's own deposit. The multi-step withdrawal
  stands in for a price-driven drain (an attacker who has moved the oracle price and now pulls value out in
  several txs). The demo shows the thing Snapline controls, *how soon follow-up txs stop working*, not a real exploit.
- Our script sends one tx about every 1.2 s, so the pause (2 s after the swap) won the race before the first
  withdrawal. A faster attacker who bundles the swap and the exit in the same block, or sends the exit within the
  ~2-5 s window, still gets through: Snapline narrows the window, it does not close it. See `LATENCY.md`.
- One run, testnets, one account playing the attacker. No contract was changed for this demo.

## Reproduce
`CONTROL_VAULT_ADDRESS` in `.env`, attacker deposits in both vaults, protected vault unpaused and Snapline ARMED, then
`make drain-demo`. Afterwards the owner calls `unpause()` on the protected vault (Snapline re-arms by itself).
