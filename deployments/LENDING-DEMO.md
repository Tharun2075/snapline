# Lending-market drain: with and without Snapline (live testnets, 2026-11-30)

A lending vault that prices its collateral from the **spot reserves** of the pool Snapline watches. One manipulation
swap raises the collateral price about 2.25x, so the borrower's limit rises with it and the attacker borrows far more
than the collateral is really worth. The gap is bad debt for the lenders. The same attack runs against two copies of
the vault: one Snapline can pause, one it cannot.

## Why one chain
Pool, both vaults and Snapline's origin and destination are all **Unichain Sepolia (1301)**; Snapline itself runs on
Reactive Lasna. A lending market reads its price on its own chain, so the pool it prices from and the vault are on the
same chain in practice too. It also means there is no second chain's block time in the path: the pause latency
is one Lasna reaction plus one Unichain callback.

## Setup (Unichain Sepolia unless noted; deploy txs in `broadcast/`, not committed)
- **Pool** MockPair `0x93AF1d96278ef7212dEF89CBf857cEa2B4Df325D`, slETH (token0, collateral)
  `0x744306Fa75028BA6a99c9e29c155590542db1451` / slUSD (token1, debt) `0x2b3299C491d80A08c6acFcE5e19669A1CbA21380`,
  seeded 1,000 / 2,000,000, so spot = 2,000 slUSD per slETH.
- **Control vault** `0x927248BaeB524FF7e50CfCb3DdA4Bc8A65ff83Dd`: [`LendingVault`](../src/LendingVault.sol), LTV 75%,
  10M slUSD of lender liquidity. Its authorised reactive sender is `0x...dEaD`, so no Snapline callback can pause it.
- **Protected vault** `0xc0407e1A0aF041198e69a67E33df2cbb321E8eCA`: the same code, LTV and liquidity, wired to the
  callback proxy `0x775c9B990ADe401060B78D0e98684eEf8d2466C1` and to Snapline.
- **Snapline** (Lasna) `0x2700D513Dff6d1A7EDd8A9F673102aB07f65bA4F`, origin = destination = 1301, trips at a
  500 bps price move, seeded with the pool's price at deploy. Create tx
  [0x7df6c65e...9df9](https://lasna.reactscan.net/tx/0x7df6c65e7a17174faeaefd90c384024b817bf0970855d407a1fba57731f59df9),
  `setVault` tx [0x7f3c6144...d1a5](https://lasna.reactscan.net/tx/0x7f3c61449ab7fc4d47badd7664e6c612119e0cc4902ad176b135073dda40d1a5).
- **Attacker**: the test deployer `0x6e67dCa9C4B869407588dB8F125B92139790423F` (also owner of both vaults and the pool).

## What the attacker does (`script/lend_drain.py`, one run)
1. Checks Snapline is ARMED and the protected vault unpaused; reads the fair price P0 from the pool.
2. Deposits 100 slETH collateral in each vault (fair value 200,000 slUSD, fair borrow limit 150,000).
3. Manipulation swap: slUSD -> slETH worth half the pool's slUSD reserve. Spot goes 2,000 -> 4,495.5, so each vault
   now allows 100 x 4,495.5 x 75% = 337,162 slUSD.
4. Straight after, 36 rounds about 1 s apart: `borrow(10,000)` from the control vault, then from the protected vault.
   Each borrow has a fixed gas limit so a reverted one still lands on chain with a hash.
5. Reads the Snapline `Tripped` react tx on Lasna and the vault's `VaultPaused` tx on Unichain.
6. Reset: owner `writeOff(attacker)` on both vaults (books the debt as the lenders' loss, seizes the collateral),
   restores the pool to P0 with a one-sided `addLiquidity`, unpauses the protected vault, waits for Snapline to re-arm.

**Loss** = debt minus the collateral's value at the fair price (100 x 2,000 = 200,000 slUSD): what the lenders can
never get back.

## Result (read from chain; summary in [lending-demo.json](lending-demo.json), every borrow tx in the release asset [lending-demo-full.json](https://github.com/Tharun2075/snapline/releases/download/data-2026-11-30/lending-demo-full.json))
| run | vault | borrows ok / reverted | borrowed (slUSD) | over the fair limit | **bad debt** |
|---|---|---|---|---|---|
| 1 | control (no Snapline) | 33 / 3 | 330,000 | 180,000 | **130,000** |
| 1 | protected (Snapline) | 0 / 36 | 0 | 0 | **0** |
| 2 | control (no Snapline) | 33 / 3 | 330,000 | 180,000 | **130,000** |
| 2 | protected (Snapline) | 0 / 36 | 0 | 0 | **0** |
| 3 | control (no Snapline) | 33 / 3 | 330,000 | 180,000 | **130,000** |
| 3 | protected (Snapline) | 1 / 35 | 10,000 | 0 | **0** |

Total over 3 runs: control **390,000 slUSD** of bad debt, protected **0**. The control's 3 reverted borrows are
rounds 34-36, refused only because the 337,162 limit was used up (`ExceedsLimit`). Every protected revert is
`EnforcedPause()`: a 10,000 borrow against a 337,162 limit with no debt can fail for no other reason.

In every run Snapline paused the protected vault **2 blocks / 2 s after the swap** (chain clock), while the control
vault kept lending for about 110 blocks until the attacker's own limit stopped it.

| run | swap | Snapline react (Lasna) | pause (epoch) | first protected borrow | reset: writeOff control / protected, restore, unpause |
|---|---|---|---|---|---|
| 1 | [0x6439bf...b3bd](https://sepolia.uniscan.xyz/tx/0x6439bf51aa820a9355e67565ad2c2e2b0a352decbeffa169a6974bfac749b3bd) block 69159350 | [0xa8a6d8...66f0](https://lasna.reactscan.net/tx/0xa8a6d832d66adfe0a0d205682adc3e3cf2f27cf779cdd1057d633dc3420f66f0) | [0x32f28f...ec1d](https://sepolia.uniscan.xyz/tx/0x32f28f36d18c33c0c2f63eecd30880a975a5934cea3e37c927634869b9e4ec1d) block 69159352 (1) | [0x1840f2...5c3e](https://sepolia.uniscan.xyz/tx/0x1840f211e2069c0a423deaf6bb2792d34020e4e615b18e98101794f9a62a5c3e) block 69159353, reverted: paused | [0xf14a9f...1f33](https://sepolia.uniscan.xyz/tx/0xf14a9ff94aee1b4c24f1249d90e6ca530674ea77244a006da9249af34ed11f33), [0x7597e4...71e9](https://sepolia.uniscan.xyz/tx/0x7597e4e83e1ffcd81bf1f40c16b42917a0cd2812a25384e23bd1770ee87f71e9), [0x68415d...abd2](https://sepolia.uniscan.xyz/tx/0x68415d365a6fc17b42f2dd66db600de4d8a0e9e0e14bb43aba8563a8e740abd2), [0x4abf36...ef78](https://sepolia.uniscan.xyz/tx/0x4abf3613506b636c9d262f5cab8a95700d8d9c3b1f95953b2269b3f13524ef78) |
| 2 | [0x4fc520...6c97](https://sepolia.uniscan.xyz/tx/0x4fc520611ef23c57e3a2ae2d8af6ba27e13e8c13093fc618a7c52ee664cf6c97) block 69159607 | [0xe91a4c...05e1](https://lasna.reactscan.net/tx/0xe91a4c0f8b4f4bd6bdbbcb843b327ecb19c6d12656a9ca7c1648aeb55e5705e1) | [0xf50102...04e1](https://sepolia.uniscan.xyz/tx/0xf50102112b5ffb2fba277cb55e0fb808009c82bda45d892a28aa34020d1404e1) block 69159609 (2) | [0xeb5e47...c599](https://sepolia.uniscan.xyz/tx/0xeb5e47e7d48ae77e48f9608f8996e191cf0b1ec6ceb5a25c3f37d6036aa2c599) block 69159609, reverted: paused | [0xda0df4...cb12](https://sepolia.uniscan.xyz/tx/0xda0df405de38c7e74ed257c7aca78d3c360ff519d2a3c5fa148845c2989ccb12), [0xb8e144...8dd0](https://sepolia.uniscan.xyz/tx/0xb8e14498e17d54e0035e40d057297ecfa05670d8d76c64154ebd3e51691d8dd0), [0xc5e078...cb3f](https://sepolia.uniscan.xyz/tx/0xc5e078910f67cfdaa1774b8435672d575b4f88b597adc84788475deff76bcb3f), [0x1e7a2d...a345](https://sepolia.uniscan.xyz/tx/0x1e7a2d393ff6b782694652bf9f14c5378ffe3ff3e952c5d43fcb55af332ba345) |
| 3 | [0xc2d151...244d](https://sepolia.uniscan.xyz/tx/0xc2d15104280bdf67002a1b19783ed8632161b2535f9efd5f35e9c3a29c69244d) block 69159839 | [0xb898ad...7f3f](https://lasna.reactscan.net/tx/0xb898ad4816a8f9ed30694e4f04d120b4a51509af99dd1042c20bc7bc3fdc7f3f) | [0xdf328f...580d](https://sepolia.uniscan.xyz/tx/0xdf328ffd5d84e9073c86cee58306f0c1c0ef29703b82c23df8632fa77ea4580d) block 69159841 (3) | [0xef3307...8128](https://sepolia.uniscan.xyz/tx/0xef3307863edebcb05a9e28f9cc8537b4489bba176669ee9a3d08358279df8128) block 69159841, ok | [0x6f4e97...6b50](https://sepolia.uniscan.xyz/tx/0x6f4e97f2b7a7e8050ebdfc1ba26271562a4612f762d3a6c523582e4925016b50), [0xc62f89...c80a](https://sepolia.uniscan.xyz/tx/0xc62f89707eaa060626ae0a3f78c1b5f5eda8c68d19b26d1981fb525d97dfc80a), [0x963601...baef](https://sepolia.uniscan.xyz/tx/0x96360192b27db7b40285a6e03b0997794f2fb0ada560e25400e1a7f2f5c0baef), [0x4d541b...8b90](https://sepolia.uniscan.xyz/tx/0x4d541b7944b3d6d73b98e2bab79720a691721d6ca0c6ee6ff1eb9cf4fc708b90) |

All swap, react, pause and reset txs are status 1. After each reset the pool read 2,000 again and Snapline was ARMED.
Run 3's first protected borrow ([0xef330786...f8128](https://sepolia.uniscan.xyz/tx/0xef3307863edebcb05a9e28f9cc8537b4489bba176669ee9a3d08358279df8128))
landed in the pause block but before the pause tx, so it went through: 10,000 slUSD, still under the 150,000 fair
limit, so no bad debt. The other 35 protected borrows in run 3 reverted.

## Honest limits
- **Mock pool, test tokens, testnet liquidity.** The pool is our own MockPair with 1,000 / 2,000,000 seed reserves and
  freely minted tokens, so the swap costs the attacker nothing real and the swap's own cost is left out of the loss.
  On a real pool the manipulation costs money and arbitrage pushes back.
- **Do not price from spot.** The vault prices collateral from spot reserves on purpose, to show the attack. Real
  markets use TWAPs or external oracles; Snapline is a backstop, not a fix for a bad oracle.
- **Pacing decides the result.** The attacker borrowed in 10,000 chunks, about 3 blocks per round, so the pause at
  swap + 2 blocks stopped the protected vault almost at once. A single borrow of the full 337,162 in the block after
  the swap (swap + 1) would have drained the protected vault too, and a swap + borrow in one block or one tx beats any
  asynchronous guard. Snapline narrows the window; it does not close it (see `LATENCY.md`).
- **One account plays every role.** The attacker is also the deployer and the owner of both vaults and the pool; the
  owner's `writeOff` is how the loss is booked and the demo reset, not a feature a real market would expose this way.
- **3 runs, same settings.** Each run used the same pool reset to 2,000, so the numbers repeat; they show the
  mechanism, not a distribution.

## Reproduce
In `.env`: `SNAPLINE_ACCOUNT` (keystore), `CALLBACK_PROXY`, `WATCH_ID`. Then, pasting each printed address into `.env`:
`make deploy-lending` (pool, tokens, control vault) -> `make deploy-lending-snapline` (Lasna, origin = dest = 1301)
-> `make deploy-lending-vault` (protected vault) -> `make lending-set-vault` -> `make lending-demo` (RUNS=3 by
default; each run resets the pool and unpauses the protected vault itself).
