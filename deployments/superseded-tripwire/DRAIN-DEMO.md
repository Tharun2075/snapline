# Drain demo: same vault, with and without Tripwire (live testnets, 2026-11-29)

## Setup
- **Protected vault** `0xa7256307B920688b9c389e0A3326C8546e08FC1d` (Unichain Sepolia): the deployed ProtectedVault,
  wired to Tripwire on Lasna.
- **Control vault** `0xF0AF4aDd6e7369c504AF9Bf41BE2bd14fA3BDFc6` (Unichain Sepolia): the *same* ProtectedVault code
  and the same asset (tvUSD `0x091A4C6B8A0564dE7C4F7586aE9FAe0270a0c0d0`), but its authorised reactive sender is
  `0x...dEaD`, so no Tripwire callback can ever pause it. Deploy tx
  `0x705d8417444ad5f614d69afb6ecea9d0eb02721b0c64b3ec380f6385167ee7e1`.
- The attacker account (the test deployer `0x6e67dCa9C4B869407588dB8F125B92139790423F`) deposited 100 tvUSD in each
  vault (protected `0x8e43199156130d8104952305d2e4ec702299a13de4b2ac4bf851335cf50980e6`,
  control `0x4ef2face4d2db8c10dfc349bec567e4d551ca51d1eee339b1e22be2ea594e12a`).
  Before the run: protected vault unpaused, Tripwire ARMED.

## What the attacker does (`script/drain.py`)
1. t=0: a price-crashing swap on the Base Sepolia MockPair (10% of reserve0, about a 20% move),
   tx `0x46496a0a8c042d24cc70bf8a9c5e352bcec3686fcce4ca4537ddf568fceebede` (block ts 1795964354).
2. Straight after, 10 rounds (one round every ~1.5 s): `withdraw(10 tvUSD)` from the control vault, then from the protected
   vault. Each withdrawal has a fixed gas limit so a reverted one still lands on chain with a hash.

## Result (read from chain; full record `deployments/drain-demo.json`)
| | control (no Tripwire) | protected (Tripwire) |
|---|---|---|
| withdrawals that succeeded | 10 / 10 | 0 / 10 |
| attacker's balance in vault | 100 -> **0** (drained) | 100 -> **100** (kept) |

Tripwire paused the protected vault in Unichain tx `0x0a74c75e735e21b9632f78c730d9b481fbd1c7ea35f65ec2be47bfabad111595`
(epoch 24, block ts 1795964356), 2 s after the swap on the chain clock. The attacker's first follow-up withdrawal
landed at ts 1795964358/359, already behind the pause. Every protected withdrawal reverted with
`EnforcedPause()` (0xd93c0665; checked by replaying round 1 at its block).

| round | control | control tx | protected | protected tx |
|---|---|---|---|---|
| 1 | ok | `0xdcbf85974aa7c8f58ca7d05dcce3ae1cf1eb17a471aafe8db8f34eeafd57d863` | reverted (EnforcedPause) | `0xca16cf256d6d59fa18408df872059a512c12f80078da83fda31fafef06c58910` |
| 2 | ok | `0xdf43fbb73ae1d42e8418e69a358c03912e05d29d7a5cb03f709468585dddd7a0` | reverted (EnforcedPause) | `0x7ba91a5f4b337106b6d7b347c30763ee452e401343e47848321de82ec70af232` |
| 3 | ok | `0x7619c97f82be2efc263bec0b654e11c2243da5d811a7a5f81bba3407f37cf9b0` | reverted (EnforcedPause) | `0x3b6ce3ddddca13ad7ed159e748f04efe2509bab89696b20933334ffcc7caf4bb` |
| 4 | ok | `0x82b572d48be400ed6db2fc2e61c1b0661a064be199e23d61da0ff2220a1728ad` | reverted (EnforcedPause) | `0x5c7713b955682f63cc25953a72ade13d724c19353e28308d4ba82b179623a4e0` |
| 5 | ok | `0x5e46335b39d799baceeff65669ff26c9f2beb3af5ed27f6a445ce2d087158b7f` | reverted (EnforcedPause) | `0x9cd02c877afdb1b5b49746cb6bcc073ccfb124420d297345787302f556d543c3` |
| 6 | ok | `0x6b25dc96fb67796edc82865381e47902386bfe1ff34fe7b579e634c854367dd9` | reverted (EnforcedPause) | `0x952179db674a9031964df33fc49681dda16bfa28d5170fdb4ea4f2edbcfc326d` |
| 7 | ok | `0xd5a30c0aabbca70746911ccf68b8e7015b25697b8b034c6846cb03c3d55f8313` | reverted (EnforcedPause) | `0x4d7541f6c97972738dc39eb2cc5fc271e701b6e7a879dbb96ee943c86c324517` |
| 8 | ok | `0x3391658ce971d0caf67b297730d7791b7fe13c3f71bdc8841e8fca420b12ce56` | reverted (EnforcedPause) | `0xa0e35bb16e2be3ba1e419c6098f50a2f291f9b084131c390bf797771b18a93ba` |
| 9 | ok | `0xec8c6ceaf2643285908b761fb30a2dd09c6ef450dc70db3903ca6edddd950a01` | reverted (EnforcedPause) | `0x5c11464ee9e89d45a6878cbad9b539da536192da45de8f8b6293446d69303114` |
| 10 | ok | `0x09244b20017983bcaf926dc57dcc32d5904e6deb2b2cfe28e3c8868f8a8a4966` | reverted (EnforcedPause) | `0x58adfc0c45c5062596ea46b367cf417ec80916305814bfaec22f53ef8d8441f9` |

## Honest limits
- These are simple deposit vaults: a withdrawal only takes the caller's own deposit. The multi-step withdrawal
  stands in for a price-driven drain (an attacker who has moved the oracle price and now pulls value out in
  several txs). The demo shows the thing Tripwire controls, *how soon follow-up txs stop working*, not a real exploit.
- Our script sends one tx about every 1.2 s, so the pause (2 s after the swap) won the race before the first
  withdrawal. A faster attacker who bundles the swap and the exit in the same block, or sends the exit within the
  ~2-5 s window, still gets through: Tripwire narrows the window, it does not close it. See `LATENCY.md`.
- One run, testnets, one account playing the attacker. No contract was changed for this demo.

## Reproduce
`CONTROL_VAULT_ADDRESS` in `.env`, attacker deposits in both vaults, protected vault unpaused and Tripwire ARMED, then
`make drain-demo`. Afterwards the owner calls `unpause()` on the protected vault (Tripwire re-arms by itself).
