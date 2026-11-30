# Run it yourself: keys, `.env` and faucets

The short version and the `make` targets are in the [README](../README.md#run-it-yourself). This page has the setup detail.

First step after cloning: `make bootstrap` (fetches the submodules, runs `forge build` and `forge test`).

## Keys

Use a testnet key only. Put it in an encrypted keystore once: `cast wallet import snapline-deployer --interactive` (it asks for the key and a password), then set `SNAPLINE_ACCOUNT=snapline-deployer` in `.env`. Commands then ask for the password, or read it from `SNAPLINE_PASSWORD_FILE` (mode 600). For the keeper daemon, which cannot prompt, import its key as `snapline-keeper` and set `KEEPER_ACCOUNT` and `KEEPER_PASSWORD_FILE`; [keystore_import.py](../script/keystore_import.py) imports both without putting the key on argv.

By default every script signs with the keystore (`--account ...`), so no key appears on the command line or in `ps`; tx [0x82d0a7b5…](https://lasna.reactscan.net/tx/0x82d0a7b5f6338ee81a24f4f98e8efe2713834df7c15b7df92cd9a41ca3972d17) was sent this way. One helper builds the signer flags for all scripts ([signer.sh](../script/signer.sh), [signer.py](../script/signer.py)). If no keystore is set, they fall back to `PRIVATE_KEY` with `--private-key` and print a warning; on a shared machine that key is visible to other users while a command runs, so use the fallback only for CI or quick tests.

## `.env` variables

Copy `.env.example` to `.env` and fill it in (defaults in [.env.example](../.env.example)):

- `SNAPLINE_ACCOUNT`: keystore name of the testnet deployer, funded on all three chains (`ETH_KEYSTORE_ACCOUNT` also works); `SNAPLINE_PASSWORD_FILE` optional.
- `KEEPER_ACCOUNT`, `KEEPER_PASSWORD_FILE`: the keeper's keystore, for `script/keeper-run.sh`.
- `PRIVATE_KEY`: fallback only, when no keystore is set (CI, quick tests); scripts warn when they use it.
- `BASE_SEPOLIA_RPC`, `UNICHAIN_SEPOLIA_RPC`, `LASNA_RPC`: RPC URLs.
- `ORIGIN_CHAIN_ID` (84532), `DEST_CHAIN_ID` (1301).
- `PAIR_ADDRESS`, `SNAPLINE_ADDRESS`, `VAULT_ADDRESS`: printed by the deploy targets, in that order.
- `CONTROL_VAULT_ADDRESS`: the never-pausable vault, only for `make drain-demo`.
- `CALLBACK_PROXY`: Reactive callback proxy on Unichain Sepolia.
- `WATCH_ID`, `PRICE_DEVIATION_BPS`, `DEPTH_DROP_BPS`, `REFRESH_INTERVAL`, `RETRY_AFTER`, `CALLBACK_GAS_LIMIT`: Snapline settings.
- `REACTIVE_FUNDING` (lREACT to Snapline), `DEST_FUNDING` (wei of ETH to the vault for callback fees).
- `SEED0`, `SEED1`, `ATTACK_AMOUNT`: pool seed liquidity and attack size, in wei.
- `ATTACK_TX`: optional, an attack tx hash to inspect.

The lending demo (`make deploy-lending`, `make lending-demo`) has its own steps in [deployments/LENDING-DEMO.md](../deployments/LENDING-DEMO.md).

## Testnet faucets

- Base Sepolia ETH: [Base faucets list](https://docs.base.org/base-chain/tools/network-faucets)
- Unichain Sepolia ETH: [Unichain faucets list](https://docs.unichain.org/docs/tools/faucets)
- Lasna lREACT: send Sepolia ETH to the Reactive faucet contract, as described in [Reactive docs: Reactive faucet](https://dev.reactive.network/reactive-mainnet#get-testnet-react)

## Latency method

[script/latency.py](../script/latency.py) runs each loop like this: the owner unpauses the vault; the script waits until Snapline is `ARMED` again; it sends a swap of 10% of the reserve (about a 20% price move, alternating direction); it polls all three chains until Snapline is `PAUSED`. p95 is nearest-rank (v2: the 21st of 22 values). Block timestamps are whole seconds and the three sequencers' clocks are skewed (Lasna is often stamped 1 s before Base), so read chain-clock numbers as ±1-2 s. The wall clock includes 0.25-0.4 s of polling and RPC lag, so it is an upper bound. Full write-up: [deployments/LATENCY.md](../deployments/LATENCY.md).
