# Keeper baseline: Snapline vs an off-chain keeper bot

Question from judges we expect: "Why not just run a keeper bot?" This file measures that bot against Snapline
on the same testnet setup, and says plainly where it is as good.

## Setup
- Origin: Base Sepolia MockPair `0xc81d938Ae751830f4ee5f0421313835Ce4129bdb`. Vaults on Unichain Sepolia (chainId 1301, ~1 s blocks).
- Snapline (Lasna reactive) `0x97e89A6C2E71c94fDb3819A1F1fBd29FC8361306` guards vault `0x4aB87A99Cb6fD46251c209a27F7Dad36E7743721` (unchanged).
- Keeper vault `0x1649980B7Fd4953BE22206f3dC3796FCAc436a4e` (src/KeeperVault.sol, same vault code with a `keeperPause` role), deploy [0xb65d62d9](https://sepolia.uniscan.xyz/tx/0xb65d62d9118a7c5145d0069b562acc65c701398327d0d6aa8612989dbb5676aa).
- Keeper EOA `0xb6B46b5531629e7F9A81a5De41b00B3cb6E40ba7`, funded [0xa1ea8490](https://sepolia.uniscan.xyz/tx/0xa1ea84906895343b9236f2957cc0d463dcdb37673e7b4e9cdd7de58d74e5b8bf). Control vault (no guard) `0xaB48a578bBD168E900f1DE90D58e91B73bE77037`.
- Bot: script/keeper.py, same trip rule as Snapline (price move 500 bps, depth drop 3000 bps, ref refresh 300 s), pause tx pre-signed so the send path is one RPC call.
  Modes: `block` = checks every new Base block (head polled every 250 ms, the best case for a self-run bot); `12` = checks every 12 s.
- Driver: script/keeper_bench.py (`latency`, `race`); start script: script/keeper-run.sh (signs with the keeper's own encrypted Foundry keystore, `KEEPER_ACCOUNT`, first; falls back to a key derived from PRIVATE_KEY only with a warning).
- chain s = pause block timestamp - swap block timestamp (1 s resolution, Base and Unichain clocks). wall s = local clock from swap send to pause receipt.
- Raw data: deployments/keeper-latency.csv, [keeper-race.csv](keeper-race.csv) (compact, per run), release assets [keeper-race.json](https://github.com/Tharun2075/snapline/releases/download/data-2026-11-30/keeper-race.json), [keeper-bench-events.jsonl](https://github.com/Tharun2075/snapline/releases/download/data-2026-11-30/keeper-bench-events.jsonl) (every reset unpause/deposit tx hash), [keeper-log.jsonl](https://github.com/Tharun2075/snapline/releases/download/data-2026-11-30/keeper-log.jsonl).

## 1. Latency (one tripping swap per loop, one tx sender at a time)

| keeper mode | n ok | Snapline chain s median / p95 | Snapline wall s median / p95 | keeper chain s median / p95 | keeper wall s median / p95 |
|---|---|---|---|---|---|
| block | 12 | 2 / 3 | 5.07 / 6.27 | 3 / 4 | 5.19 / 6.81 |
| 12 s | 11 | 2 / 3 | 5.06 / 5.96 | 7 / 9 | 9.61 / 11.40 |

- Block mode, per loop (keeper minus Snapline, chain s): keeper faster in 2, tie in 5, slower by 1-2 s in 5. Wall gap -0.92 to +2.61 s.
- 12 s mode: keeper slower in 10 of 11 loops, tie in 1.
- 5 rows are fail (loops 2, 6, 10, 25, 26): all failed in the reset step (owner `unpause()` send: "nonce too low", "replacement underpriced", one "ExpectedPause"), before any swap was sent. They measure nothing and are not counted for either side.

Every loop (tx hashes, chain and wall seconds): [KEEPER-LATENCY-LOOPS.md](KEEPER-LATENCY-LOOPS.md).

## 2. Concurrent drain race (n=23, keeper running)
Batches: r4 = the 3 runs in the table below (full tx lists), r6 = 20 more runs in 4 chunks of 5 (2026-11-30, same setup,
per-run row in [keeper-race.csv](keeper-race.csv), every tx hash in the release asset [keeper-race.json](https://github.com/Tharun2075/snapline/releases/download/data-2026-11-30/keeper-race.json), `batch` field). Summary: `python3 script/keeper_race_stats.py`.
Loss = successful withdrawals x 10 svUSD, out of 100 per vault per run.

| Vault | n | min | median | mean | max | 95% CI of mean | runs with 0 loss |
|---|---|---|---|---|---|---|---|
| unprotected control | 23 | 100 | 100 | 100.0 | 100 | 100.0 to 100.0 | 0 |
| Snapline | 23 | 20 | 20 | 20.0 | 20 | 20.0 to 20.0 | 0 |
| per-block keeper | 23 | 10 | 30 | 22.2 | 30 | 18.7 to 25.7 | 0 |

- Interval method: percentile bootstrap of the mean, 10 000 resamples, seed 1 (stdlib, in the script). Snapline and control lost the
  same amount in all 23 runs, so their interval has zero width; that says the runs were identical, not that the true spread is zero.
- Keeper vault losses: 30 in 12 runs, 20 in 4, 10 in 7. Per run vs Snapline: Snapline lost less in 12, tie in 4, keeper lost less in 7.
- Both bots paused in all 23 runs. Keeper pause block minus Snapline pause block: -1 (5 runs), 0 (6), +1 (9), +2 (3). Each block the
  keeper is later lets about one more withdrawal through; when it lands in the same block or earlier it can lose less than Snapline.
- Every Snapline run let exactly 2 withdrawals through (the swap block plus the Reactive hop), so Snapline's loss did not vary at all.

The r4 runs with full withdrawal tx lists:
A drainer holding 100 svUSD in each of the three vaults sends pre-signed 10 svUSD withdrawals to all three, from t=0
(same moment as the tripping swap), one round per second for 10 rounds (30 tx per run, nonces fixed). The keeper ran in block mode.

| run | swap (Base) | Snapline pause (Uni, block) | keeper pause (Uni, block) | lost control | lost Snapline | lost keeper |
|---|---|---|---|---|---|---|
| 1 | [0x3ede98be](https://sepolia.basescan.org/tx/0x3ede98be305330fd72464e378f5c922b0132d83a53164c851261082db61b664f) | [0x6a448269](https://sepolia.uniscan.xyz/tx/0x6a448269247435d4cbd433147e322d136e44872152f442ad32f99cb112e99279) 69151579 | [0x721a480d](https://sepolia.uniscan.xyz/tx/0x721a480d296278b90dd22e2501f7e6be561d83924a0cbe67f69c8eb57373bb7f) 69151580 | 100 / 100 | 20 / 100 | 30 / 100 |
| 2 | [0xde7c7df9](https://sepolia.basescan.org/tx/0xde7c7df97f4aee558cc60ae46bc3e1f37dd0ff0709972b7418b7d8ae50ed118b) | [0xd7dd6f99](https://sepolia.uniscan.xyz/tx/0xd7dd6f993881c7e056e6ab332cafd07f03d4e26444aa03586f2cd769e347a734) 69151638 | [0xd8dd7256](https://sepolia.uniscan.xyz/tx/0xd8dd72560890699bfd3d7580ff63522752b74160c1d5f3e6fb6bf09649ebea35) 69151638 | 100 / 100 | 20 / 100 | 10 / 100 |
| 3 | [0x05dcffff](https://sepolia.basescan.org/tx/0x05dcffff148daa4e820f287a379bc29ba6791b3bb7c5da3a3b4bc04d533b3f58) | [0xa4f0e993](https://sepolia.uniscan.xyz/tx/0xa4f0e993b77f644b70f4a1f0aac133014712781914f575cdd6a96b4df1f488af) 69151698 | [0x8f0f7a53](https://sepolia.uniscan.xyz/tx/0x8f0f7a53315f031085ced3f52ba2ec704e6d48906b943c45dda3e9791e44b66e) 69151699 | 100 / 100 | 20 / 100 | 30 / 100 |
| total | | | | 300 / 300 | 60 / 300 | 70 / 300 |

- Loss = successful withdrawals x 10 svUSD. It matches the after-balances (control 0, Snapline 80 each run, keeper 70 / 90 / 70 from 100).
  The raw `lost` field in the original keeper-race.json was wrong for the keeper vault: its `before` read came back stale (0, 70, 90) right after
  the top-up deposit, so it shows -70 / -20 / +20. Fixed in the release copy and the csv (`lost` = ok withdrawals x step; the old value kept as `lost_raw_balance_diff`).
- Snapline let exactly 2 withdrawals through every run. The keeper paused 1 block after Snapline in runs 1 and 3 (one extra
  withdrawal lands) and in the same block as Snapline in run 2, where tx order inside the block let only 1 keeper withdrawal through.
- Withdrawal txs (status, send time after t=0):
- run 1 control: [r1 ok t=0.0s](https://sepolia.uniscan.xyz/tx/0x2e3c18f2865a1fc97ff7055a3f953c6fbac3ef254455f1edab64f6fcf4d5c825) [r2 ok t=2.372s](https://sepolia.uniscan.xyz/tx/0xb7118457b83cf7f0436c2538449871181db7695e7b189fd3ad08b0be34765736) [r3 ok t=3.314s](https://sepolia.uniscan.xyz/tx/0xa4c11e6cc38dc49d5d4c591037b005cc96b8d505d0f9a4cfa9b40c8f6a571956) [r4 ok t=4.255s](https://sepolia.uniscan.xyz/tx/0x55c3f8b58ab16a2f46b6fbf8b4ed7ac24e6e293ce9e5c763032b7b90d67d17b3) [r5 ok t=6.598s](https://sepolia.uniscan.xyz/tx/0xc44a4237507438e2237c6f865bf0630d6e814f087ce2cc22d880d511b6fc6688) [r6 ok t=7.543s](https://sepolia.uniscan.xyz/tx/0xfe9527bb7b0a60c081e5b2406de6453bdf4001a77ff95e50f1bf61364db2cb89) [r7 ok t=8.48s](https://sepolia.uniscan.xyz/tx/0x4eca16ae46a4a9d05f371f0b6ce26dd82ed8d3d0b981e5da7acc304eafc39c74) [r8 ok t=10.826s](https://sepolia.uniscan.xyz/tx/0x0d76389d122a9f3cbf0d46211a9b788f10a0abedf4d40df96aba20bfb74ec140) [r9 ok t=11.765s](https://sepolia.uniscan.xyz/tx/0xae6a3c4a95ed83659cb538ddacb76729c7938c79200bff83bc3996b0c704df1d) [r10 ok t=12.703s](https://sepolia.uniscan.xyz/tx/0x37f5be1b30bf3b06381f9ae341efb4d297474435f210c2ed34cc6ca5c1ae1b7c)
- run 1 snapline: [r1 ok t=0.472s](https://sepolia.uniscan.xyz/tx/0x7f184f18289bb935078a4d0e68497338b26c8f67f592a7c83fbaad058d69f3ec) [r2 ok t=1.43s](https://sepolia.uniscan.xyz/tx/0xb1de12af18ab6d7feb1f47ace1736c7b63c4a9067ed271c29cf119e88b44593f) [r3 reverted t=3.782s](https://sepolia.uniscan.xyz/tx/0x3f32d237897b1648271db17ba3a4a1cc51fab72891c34a8d3b010b812d1662f2) [r4 reverted t=4.723s](https://sepolia.uniscan.xyz/tx/0x51d341c8781d8812dbc74186169939a5a8a9c37ac14d6c4d07fc407f53ce7366) [r5 reverted t=5.658s](https://sepolia.uniscan.xyz/tx/0x250418c457dfda34edbc16967b872e62cf70fdf014216c237f50e4ed25d52e00) [r6 reverted t=8.012s](https://sepolia.uniscan.xyz/tx/0x70c88fe29fe9d372a01ddd836057c29048560f386ccfffca9772f79c94927fe9) [r7 reverted t=8.948s](https://sepolia.uniscan.xyz/tx/0x50cb2c843a0e6e3f04a3b7a7b9c64682bfab3979f01f34a82b6183c7c0a7144a) [r8 reverted t=9.888s](https://sepolia.uniscan.xyz/tx/0x40f4871cbdcfd19a7b183fa0b12b873b34db2bfd9e8428c19b223766d1ed001a) [r9 reverted t=12.232s](https://sepolia.uniscan.xyz/tx/0x86fe47a44be3dd98429b2b6cba64adfffe29f216c87c1c29d2a413841d353cfb) [r10 reverted t=13.17s](https://sepolia.uniscan.xyz/tx/0x9000b8e99f9a3fc8d0eab4d10e3363bd233157ff90bf091ca9d9a5e29d1017a7)
- run 1 keeper: [r1 ok t=0.948s](https://sepolia.uniscan.xyz/tx/0x2adae1dbaa18f2a6c993ccd1a5f8d872e4adaff23035940d6f1a16ad7a56fd9a) [r2 ok t=1.902s](https://sepolia.uniscan.xyz/tx/0xe7079937a91a15bb8816b5f7a3d98ff6763e160fe829ae12a7cf44c1073ad3f0) [r3 ok t=2.842s](https://sepolia.uniscan.xyz/tx/0xffc4b431a2101b12111829026bdedb9c8742eeb6c84cb41f49b4b51c589a4bb5) [r4 reverted t=5.191s](https://sepolia.uniscan.xyz/tx/0xf805789e0e54c4c6adbf8548a24b49f7d633a195997e968a39da1b4eda942ead) [r5 reverted t=6.129s](https://sepolia.uniscan.xyz/tx/0x4cb75a07591f9541e6b50e60a3085582b49c0ea5748a4eba550021ae741bf205) [r6 reverted t=7.066s](https://sepolia.uniscan.xyz/tx/0xf8de80469a5a2b921ef429ab7d61195ba674c01fb0abd9f3356c7db4ece0a1a2) [r7 reverted t=9.419s](https://sepolia.uniscan.xyz/tx/0xd070a17328b386ccdda9950a1e59b3b8ccec0d92ec040f964a2b1f599c66d56a) [r8 reverted t=10.357s](https://sepolia.uniscan.xyz/tx/0x783b104e5c3cbf5ca138de7ec9e2979b64fbe5ba75b74e55c4c5c9673267999d) [r9 reverted t=11.292s](https://sepolia.uniscan.xyz/tx/0x08d8e3eb7fc120a3b02f040beafe28344ba4a2de91a31f01f9ed456b8dd8c367) [r10 reverted t=13.633s](https://sepolia.uniscan.xyz/tx/0x6d64ba6f9845305ee168f60cb4c7a1fa9db5f3541202541c0811e13ee9b5d77f)
- run 2 control: [r1 ok t=0.0s](https://sepolia.uniscan.xyz/tx/0xde6933d96d25c4f3fa1a78238a70af5db4530a205c738903b12d9bbed9f17936) [r2 ok t=2.384s](https://sepolia.uniscan.xyz/tx/0xca703cf02df6251f5de07bc61838734054d84c8e65965bbde3e063aa2d166401) [r3 ok t=3.319s](https://sepolia.uniscan.xyz/tx/0x80d2fd56f25305cd3d1b612a43497f76aa8de3e3d63544d28eeb59a4366b86fe) [r4 ok t=4.263s](https://sepolia.uniscan.xyz/tx/0xec6f9fc98dec37f74bc21006da5aa13a5a340d3808465c2232d39f4bea73d99c) [r5 ok t=6.613s](https://sepolia.uniscan.xyz/tx/0x0720fde72ce76e263463cf237d83f11ec53c7f271f3db73b01c9be6d90110609) [r6 ok t=7.555s](https://sepolia.uniscan.xyz/tx/0xb5abf8ceab07a46187635d422e6ec441ada232878783f9e16fd1a8a12afe4ee4) [r7 ok t=8.492s](https://sepolia.uniscan.xyz/tx/0x245c0b0fad6f9e76354914c679b56ae34d4b8700ab15c265ba72ca508f3cced4) [r8 ok t=10.828s](https://sepolia.uniscan.xyz/tx/0x743a45439bb01e90d915700052f66cce062a76eca52fb2707fff8ec70c7f4a08) [r9 ok t=11.77s](https://sepolia.uniscan.xyz/tx/0xd0f5da175e71c85326d8e06cf74395de17573cadd41fb28ac422747563b91758) [r10 ok t=12.701s](https://sepolia.uniscan.xyz/tx/0xffd3958b853cc2d98ddc0a4491658d3f71dd55d187ef46a3b4d40cd58c827f0a)
- run 2 snapline: [r1 ok t=0.481s](https://sepolia.uniscan.xyz/tx/0x8fdd9ec49c3f9f81c967e18f55654d7783c0cfe4538d7fd9384695b3b4c921d0) [r2 ok t=1.443s](https://sepolia.uniscan.xyz/tx/0x474c0e492fc39091e2abd42d23f3b9415d06061dd4ce82288c036b40050a5ef3) [r3 reverted t=3.792s](https://sepolia.uniscan.xyz/tx/0xb6ac90d60d13cb007b5347d853b93c99f777258f8b964be4579198b07dbd4056) [r4 reverted t=4.737s](https://sepolia.uniscan.xyz/tx/0xf96668675e90f55a6ec4d22a182a911afe5d99bc73777372aa27dcbfcc23befc) [r5 reverted t=5.673s](https://sepolia.uniscan.xyz/tx/0x661d54d6cf5f95112bf12cd293d9459797f52664cce06c5b71b3d71b0eed678f) [r6 reverted t=8.024s](https://sepolia.uniscan.xyz/tx/0xcd259fff002b8c5dc5a472bc75dc736ed1507c2c1e5b31e993be26f20b3a09ac) [r7 reverted t=8.957s](https://sepolia.uniscan.xyz/tx/0x3cffee567051530ed75774b6fd6ec62adf4bb2925a39f7e780b9e14d4a016cf9) [r8 reverted t=9.892s](https://sepolia.uniscan.xyz/tx/0x93ccd92bba23187a089f73da92f24caad77c0fcd305b000819c56d4029d34702) [r9 reverted t=12.236s](https://sepolia.uniscan.xyz/tx/0x9da1d3b1a2cca7d7a3dcb6376bde714e501d481a0e8895ff3cdbfc8f682e2b98) [r10 reverted t=13.173s](https://sepolia.uniscan.xyz/tx/0x9e60bbf27e45e0405e38f435f204025599b01d8ad3285ebb6e1468cdb4e576cb)
- run 2 keeper: [r1 ok t=0.962s](https://sepolia.uniscan.xyz/tx/0x7cc4da5b3117dada50374e3f1a6f4f01660881bc13116a12a037a1ac3c8ddc0c) [r2 reverted t=1.916s](https://sepolia.uniscan.xyz/tx/0x897ecdd0be3e9ec7ef1b353edf2b4d2acfe1775abb837437f73d41f171f32101) [r3 reverted t=2.849s](https://sepolia.uniscan.xyz/tx/0x8a739efdae0f16615845d119a8424f5437963ef40c5807d25b7ec8b1220bb7c4) [r4 reverted t=5.203s](https://sepolia.uniscan.xyz/tx/0x7a3a3c81a2ace5001d81dc94a5b3acdca95ad0966429684281fff375792673c0) [r5 reverted t=6.142s](https://sepolia.uniscan.xyz/tx/0xf957e7f52f631f3faafd8a5f262e096ddc78c4d31b2eebf937cb1e97e085f2a2) [r6 reverted t=7.084s](https://sepolia.uniscan.xyz/tx/0x4cc4dec3aca662b199a812423a6eaa4f82a8cda0a5e14107a81b99acd0c0b819) [r7 reverted t=9.427s](https://sepolia.uniscan.xyz/tx/0xd3e8be15690f1df8abc994d548766d65fde369472ab53b37ae09280a9ee33d1f) [r8 reverted t=10.361s](https://sepolia.uniscan.xyz/tx/0x82668c89184d807024897f8ea63518e4066b0f9159436eabf95c20ccf0439e0d) [r9 reverted t=11.304s](https://sepolia.uniscan.xyz/tx/0x162ea56c1a3d6efdceeee51daf5b366f59534de156014016ebdfd4b7e289415f) [r10 reverted t=13.639s](https://sepolia.uniscan.xyz/tx/0x0ba258690b10438c0efb3f45c53144e841c70e9e5c0e7364bd123ff095c7bee2)
- run 3 control: [r1 ok t=0.0s](https://sepolia.uniscan.xyz/tx/0xd186c810b20e222db0f35d66593d82fec8b3b040f3db28048a846e5e4c493b71) [r2 ok t=2.358s](https://sepolia.uniscan.xyz/tx/0x0afc7940ac9e23f7999925000b9ef3bbecd25ea0c37f15a9f1c888d0f5af3e11) [r3 ok t=3.291s](https://sepolia.uniscan.xyz/tx/0x399ba547f4601b4f63b691b1c07fb0f912b473aa9489ce2abfe9c687c2ff8e2a) [r4 ok t=4.234s](https://sepolia.uniscan.xyz/tx/0x2286340fc1031cb9dc9ba3f1c939f5dab4c40e43bc0f5b8563d92f4a05b4b752) [r5 ok t=6.584s](https://sepolia.uniscan.xyz/tx/0x31acbceafd5d56908b122e9e2339ed7839119c226fd53902d6b39de351272b91) [r6 ok t=7.518s](https://sepolia.uniscan.xyz/tx/0x8736440cfe8a75acf435db949ae44920875aba937c11b4686b8dfe33a9d6bdc4) [r7 ok t=8.453s](https://sepolia.uniscan.xyz/tx/0x1c35b177c9f6ccd7b2c2de1adb84af84f049373d991f3e29cd17b15a072cb226) [r8 ok t=10.796s](https://sepolia.uniscan.xyz/tx/0x1da2fab835777afece5e5f8d8e3466e525d79e054f3ffcc87fbeb1d86b46b572) [r9 ok t=11.747s](https://sepolia.uniscan.xyz/tx/0x99c8adb6ffe7721daf7bdd94da74d181aa7cea95f13cded5c1b45941aedaf7d8) [r10 ok t=12.686s](https://sepolia.uniscan.xyz/tx/0x262b7e335dc779039d930e273ed3b68d7ec8fcfc283b9fa121af528b10147695)
- run 3 snapline: [r1 ok t=0.469s](https://sepolia.uniscan.xyz/tx/0x2ad1e4e17404418450446fdbbd35c1902a88bff3ea67923c041bb4ec6751297a) [r2 ok t=1.411s](https://sepolia.uniscan.xyz/tx/0x9c81acd5cc1143703b1f891244513c34dd6531ef113c153a03a7f76e57abfb79) [r3 reverted t=3.764s](https://sepolia.uniscan.xyz/tx/0xa9cefb962801885e66078a1917a9a15b2c3408add586700a121349741d6fd526) [r4 reverted t=4.707s](https://sepolia.uniscan.xyz/tx/0x7db3025073b1ae01185fdfa3ae1a23e4bfb5ddebe3635076576ac919b1634fe2) [r5 reverted t=5.645s](https://sepolia.uniscan.xyz/tx/0x2f2a65c3fc993d7e5632eb92d01fcc4b68a5c292647cb2885e404f15ec0ad8ee) [r6 reverted t=7.983s](https://sepolia.uniscan.xyz/tx/0x6690b9e636c7cadd7045a4309132abd1f489b0ef60387d2157e5047b0dddbf0f) [r7 reverted t=8.924s](https://sepolia.uniscan.xyz/tx/0xc3d298f5ab665f86969bc2bb397186c04b7704957ba76477b7bf0fa788dea657) [r8 reverted t=9.86s](https://sepolia.uniscan.xyz/tx/0xa269cb53bc7b40c75c3247c6101200c8fe9596c2bc03063552a289fce50aa1ed) [r9 reverted t=12.217s](https://sepolia.uniscan.xyz/tx/0x77abcf4510df1d3c8fcf4d700ffd6cbf1bc29675f57e0d0a726f8845e8aa3824) [r10 reverted t=13.157s](https://sepolia.uniscan.xyz/tx/0x5fc0d1ee1a8fdc23552ba7fb4f538aa6d18635aa0bbe3aa62d1ba7522027b3be)
- run 3 keeper: [r1 ok t=0.939s](https://sepolia.uniscan.xyz/tx/0xa56db07c09ac3fbedc64a137046fe5956915bc302cd0bf16b6b34e419a91194b) [r2 ok t=1.886s](https://sepolia.uniscan.xyz/tx/0x54f7e0cbc9ab5dbd3ffe21ef35bc90db217e9d326d753117f2c693bbf18db77b) [r3 ok t=2.823s](https://sepolia.uniscan.xyz/tx/0x623ba9b8f84bae546d7795f99d1e5fa66b17e4d5f8918e5c51d8ab09ecd9beea) [r4 reverted t=5.172s](https://sepolia.uniscan.xyz/tx/0xfba79a40d5e64dbd439c1bd2e4e12dec8610510acf5b557a3c830ad479d61d4e) [r5 reverted t=6.117s](https://sepolia.uniscan.xyz/tx/0x343572162227d1a2002f30ea9920d1144620903ee7d903cb04ee330ca307a4d4) [r6 reverted t=7.051s](https://sepolia.uniscan.xyz/tx/0x9f5f50c72f579293ba4657afbb551c94ac36d8d7d131974af7ec12ae7e045807) [r7 reverted t=9.392s](https://sepolia.uniscan.xyz/tx/0x587d50e6ef0d77bd67e416c59dac1a387eb9de07e451e0ce0120b32c3fcfecf9) [r8 reverted t=10.328s](https://sepolia.uniscan.xyz/tx/0x0653ecc315a58492da44df9691bdb7f98520fd766e61e3088156126576bc864d) [r9 reverted t=11.276s](https://sepolia.uniscan.xyz/tx/0xef749108cfe8e3002716487bd09e9c68e4d39dbe9ba718e08c5417d1ab1c272d) [r10 reverted t=13.625s](https://sepolia.uniscan.xyz/tx/0x35e553d46a1beb609256dd432eb97c93f43b40c9aebb9868df11562f5d4efa5c)

## Keeper down (n=3)
The keeper process was stopped (`pkill`, then `pgrep -f "script/keeper.py --poll"` empty) and the same race was run 3 times with
`keeper_bench.py --race --no-keeper`, which refuses to start while any keeper process is alive. Rows: `scenario` = `keeper-down` in
[keeper-race.csv](keeper-race.csv).

| Vault | n | min | median | max | paused |
|---|---|---|---|---|---|
| unprotected control | 3 | 100 | 100 | 100 | - |
| Snapline | 3 | 20 | 20 | 20 | 3 / 3 |
| keeper vault (no keeper) | 3 | 100 | 100 | 100 | 0 / 3 |

- Expected result, now measured: a keeper is only as good as the machine running it. Snapline needed nothing from us to pause.
- Sample run 1: swap [0x57086f00](https://sepolia.basescan.org/tx/0x57086f00301654a0588c64ea3ede9436639a849df1fa0c0802daa3220115eecc),
  Snapline pause [0xe723e5c7](https://sepolia.uniscan.xyz/tx/0xe723e5c740c70b6a982796ece4a51f5addf305c4cf39bc657971e378bc185df9)
  (block 69155339), no keeper pause.
- This is the simplest failure (process gone). A keeper on hosted infrastructure with redundancy would not fail this way; it would
  still need a funded key with pause rights and someone to run and pay for it.

## 3. Hosted keeper cadence
I tried to quote official docs in 2 fetches (Chainlink automation concepts page: 404; OpenZeppelin Defender actions page: redirect to the
docs home). I could not quote one, so this file makes no claim about how often hosted keepers check. Leads from an automated research pass,
not re-opened by me: Gelato automate-sdk on npm ("60s time interval trigger as default if undefined", also a per-block trigger);
Chainlink docs say upkeeps are simulated "frequently" with no number; OpenZeppelin Monitor uses a per-network cron_schedule.

## 4. Many pools: cost per covered pool
Raw data: [coverage-scale.json](coverage-scale.json), made by [script/coverage_bench.py](../script/coverage_bench.py) (read-only, no txs).
Keeper side, **measured** on Base Sepolia 2026-11-30 05:55-06:11 UTC: a keeper watching N pools polls the head every 250 ms and on each
new block reads `getReserves()` of all N, either one `eth_call` per pool (as keeper.py does) or one Multicall3 call. 30 checks per row
(17 for N=100 per-pool, 400 s cap), 0 RPC errors. Base Sepolia blocks are 0.2 s (measured), so no keeper here reads every block.

| N pools | keeper mode | requests per check | check time median (p95) s | s between checks per pool | requests/day (computed) |
|---|---|---|---|---|---|
| 1 | per-pool | 1 | 0.22 (0.27) | 0.72 | 240,669 |
| 10 | per-pool | 10 | 2.32 (2.52) | 2.83 | 335,356 |
| 50 | per-pool | 50 | 11.67 (12.05) | 12.18 | 361,922 |
| 100 | per-pool | 100 | 23.41 (23.96) | 23.91 | 364,953 |
| 10 | multicall | 1 | 0.22 (0.32) | 0.72 | 239,004 |
| 100 | multicall | 1 | 0.28 (0.63) | 0.79 | 217,907 |

Snapline side, **measured** from Lasna receipts of every react() run in the full export (v1, v2, lending; 0 receipts missing): median gas
93,385 when a Sync does not trip and 130,266 when it trips (median of the three instance medians); Lasna gas price 100 gwei at read time.
**Computed** from that: about 0.0093 REACT per Sync per pool on Lasna, so a pool with 100 Syncs a day costs about 0.93 REACT/day and one with
10,000 Syncs a day about 93 REACT/day. A quiet pool costs about 0. Reactive mainnet gas price was not measured.

What this shows:
- **Where the keeper wins:** with Multicall3 one request per check covers 100 pools as fast as 1 (0.79 s between checks), its reads cost no
  gas, and it pays gas only when it pauses. On running cost per pool a batched keeper beats Snapline on any busy pool.
- **Where Snapline wins:** a per-pool keeper like ours goes stale linearly (24 s between looks at 100 pools); even the batched keeper reads
  about 1 block in 4 (87 of 117 blocks skipped per 30 checks at N=100), so a move that comes and goes between its looks is never seen.
  Snapline runs react() on every Sync of every pool, needs no server, no RPC quota (about 218,000 to 365,000 requests a day for the keeper)
  and no hot key, and its cost follows events, not time.

## Honest reading
- A self-run keeper that checks every block is about as fast as Snapline here: chain median 3 s vs 2 s, within about one Unichain block.
  In the race over 23 runs it lost a mean 22.2 svUSD (95% CI 18.7 to 25.7) vs Snapline's 20.0; Snapline lost less in 12 runs, the
  keeper in 7. That is a small gap of about one 10 svUSD withdrawal at most, not a speed edge worth selling.
- A keeper that checks every 12 s is clearly slower (median 7 s vs 2 s on chain) and would let more withdrawals through.
- So speed is not Snapline's edge over a well-run bot. What Snapline still has, backed by this setup:
  - no off-chain server to keep online and no hot key: the keeper needs a funded EOA key on a machine that polls 24/7 (here a
    derived key and a python process); Snapline's pause comes from the Reactive callback proxy with no key on our side;
  - no single operator: if our keeper machine or its RPC is down, nothing pauses; Snapline runs on the Reactive network;
  - on-chain audit trail: each Snapline pause has a Lasna reactive tx tied to the origin event; the keeper's decision lives in local logs only.
- Keeper down (section below): with the keeper process stopped, its vault lost 100 of 100 like the unprotected one; Snapline still lost 20.
- Many pools (section 4): a batched keeper covers 100 pools for one RPC request per check and no gas, cheaper than Snapline's
  ~0.0093 REACT per Sync on a busy pool; Snapline's edge there is every Sync checked with no server, key or RPC quota, not cost.
- Not tested here: RPC outage, gas spikes or Lasna congestion. Snapline depends on Lasna debt staying covered
  (debt was 0 in all 33 checks during these runs).
