# Lending worst case on an official Uniswap V2 pool (Unichain Sepolia, 2026-11-30)

The [lending worst case](LENDING-DEMO.md#worst-case-no-pacing-per-block-cap) used our own MockPair. Here the same
attack runs on a pair created by the **official Uniswap V2 factory**, and the manipulation swap goes through the
official **Router02**. Vault code, Snapline code and the attack script are unchanged
(`REAL_POOL=1 python3 script/lend_drain.py`). Record: [real-pool.json](real-pool.json).

## Official deployment (source: [Uniswap/sdks `addresses.ts`](https://github.com/Uniswap/sdks/blob/main/sdks/sdk-core/src/addresses.ts), `V2_FACTORY_ADDRESSES` / `V2_ROUTER_ADDRESSES`, chain 1301)
- **UniswapV2Factory** [`0x5C69bEe701ef814a2B6a3EDD4B1652CB9cc5aA6f`](https://sepolia.uniscan.xyz/address/0x5C69bEe701ef814a2B6a3EDD4B1652CB9cc5aA6f)
- **UniswapV2Router02** [`0x920b806E40A00E02E7D2b94fFc89860fDaEd3640`](https://sepolia.uniscan.xyz/address/0x920b806E40A00E02E7D2b94fFc89860fDaEd3640)

Uniswap's docs page lists only Ethereum Sepolia among V2 testnets; the SDK file above is Uniswap's own list for 1301.

## Setup (Unichain Sepolia unless noted)
- Test tokens slETH (token0) `0x9dB39e8050e05C7C644c522Ef2a3dc7107fC989B`, slUSD (token1)
  `0xCF835AF8A2E1D68C93AbC2DaBAe024d46235f3Af`.
- **Pair** [`0x84f28C21f4C47DbB2BD4a014A8a68b722B4e8417`](https://sepolia.uniscan.xyz/address/0x84f28C21f4C47DbB2BD4a014A8a68b722B4e8417),
  made by `factory.createPair` ([0x7327b861...5f7b](https://sepolia.uniscan.xyz/tx/0x7327b86135f27335fecaf35224a7ac489b8c91243dbeef3553999397d7dd5f7b)).
  `getPair(token0, token1)` returns this address, `pair.factory()` returns the official factory, and
  `allPairsLength()` went 4,038 -> 4,039. Seeded 1,000 / 2,000,000 (spot 2,000).
- **Control vault** `0x7D056d8b314fbE68809890ef06f23F098EEA34C3`: [`RateLimitedLendingVault`](../src/RateLimitedLendingVault.sol),
  LTV 75%, cap 50,000 slUSD per block, no Snapline.
- **Protected vault** `0x4B335A8d73Bbd49533Edea879a51AC4B10228237`: the same, wired to callback proxy
  `0x775c9B990ADe401060B78D0e98684eEf8d2466C1`.
- **Snapline** (Lasna) `0x643D09ebD927dD811B657B0BFDd2474316A6E2A8`, origin = destination = 1301, 500 bps trip.
  Create [0x4c4e422b...3aa0](https://lasna.reactscan.net/tx/0x4c4e422ba30ca3529dbef6d43d2004d18f39c38f0176cce60c5563473a3a3aa0),
  `setVault` [0x5040bb3d...c44a](https://lasna.reactscan.net/tx/0x5040bb3db41d49263a4d1a1eae2c730c437386c415c6b0b6a72424d480cfc44a).

**Callback sender.** On Unichain Sepolia the proxy writes the **Snapline contract address** into the callback's first
argument (lending pause tx [0x89557c2a...a2ab](https://sepolia.uniscan.xyz/tx/0x89557c2a2938fc22ccd8007e8ccb8d092ac3cdb9b892f8a5bbceb468df00a2ab)),
so the protected vault's authorised sender is the Snapline address. Dry run first: `pause` called from the proxy with
that sender returned true; with the deployer it reverted `CallbackNotAuthorized`.

## Result: 3 worst-case runs (`borrowMax()` on both vaults every 0.3 s from the swap on)
Spot after each Router swap: 2,000 -> 4,495.5. Fair borrow limit 150,000 slUSD, collateral worth 200,000.

| run | swap (Router02) | Snapline react (Lasna) | pause | swap -> pause | control bad debt | protected borrowed / bad debt | bound |
|---|---|---|---|---|---|---|---|
| 1 | [0x16dcf665...f5f9](https://sepolia.uniscan.xyz/tx/0x16dcf665cc0f0f2a603115554ba31a14ebec0a39ed0ef667d02edaeee1e5e5f9) block 69172999 | [0xaf9e9cf2...4d99](https://lasna.reactscan.net/tx/0xaf9e9cf2016508bdb544b7b2420ce926507a1ea03d8e43b25d61eacc725f4d99) | [0xb5da27a8...0894](https://sepolia.uniscan.xyz/tx/0xb5da27a8093648892e5e371d87fdfb2042ff66820649ef3aae8c9553a39a0894) block 69173001 | 2 blocks | **137,162** | 100,000 / **0** | 150,000 |
| 2 | [0x699b65cd...a5fe](https://sepolia.uniscan.xyz/tx/0x699b65cdac54429bf5318dd0309c31fac9de1b68dde7bae5fe5593470304a5fe) block 69173216 | [0xae297c1a...3ef6](https://lasna.reactscan.net/tx/0xae297c1a84912c4b922ef0f9ee4c612bfe9305388bcce3cf59d5c1aaa33b4ef6) | [0x5325b126...2f64](https://sepolia.uniscan.xyz/tx/0x5325b1267ce0720cbe534348627f36c86b8f8aa1bfd7c46abc92f7d503842f64) block 69173218 | 2 blocks | **137,162** | 100,000 / **0** | 150,000 |
| 3 | [0xf7ed840c...6375](https://sepolia.uniscan.xyz/tx/0xf7ed840c40f554ef3650f1d359281cc3a4df61d68eb91ee7a44a5f01f92c6375) block 69173433 | [0xb553f2ea...c3dc](https://lasna.reactscan.net/tx/0xb553f2eabcc77b8dd683ce979cbb7238c2f995fac8128ff3d2ef7a289995c3dc) | [0x8b003fc9...dd5e](https://sepolia.uniscan.xyz/tx/0x8b003fc914c3764665e92709c9134fde6c6e1f0d655d3bf3b1818919e089dd5e) block 69173436 | 3 blocks | **137,162** | 100,000 / **0** | 200,000 |

Bound = cap x (pause block - swap block + 1). Swap, react and pause are status 1 in every run. The control vault
borrowed 337,162 each time (its whole manipulated limit); the protected vault got 2 borrows of 50,000 in before the
pause and 34 reverts. Total over 3 runs: control **411,487 slUSD** bad debt, protected **0**. Each run was reset
(writeOff both vaults, price restored to 2,000, unpause, Snapline ARMED again); those txs are in the json.

## Ethereum Sepolia first
The same demo was first set up on Ethereum Sepolia (the only V2 testnet in Uniswap's docs), but no callback arrived:
Reactive's relayer [`0x33935e76...bDb5`](https://eth-sepolia.blockscout.com/address/0x33935e76974D3b19D630fD1BD465789ea12fbDb5)
had nonces up to 11,452 confirmed ([counters](https://eth-sepolia.blockscout.com/api/v2/addresses/0x33935e76974D3b19D630fD1BD465789ea12fbDb5/counters),
11,453 txs) and nonce 11,453 missing, so its later callbacks (11,460 and up) stayed pending. Hence Unichain Sepolia.
