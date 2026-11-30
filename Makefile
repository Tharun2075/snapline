# Snapline: build, test, deploy (Base Sepolia -> Lasna -> Unichain Sepolia), attack, latency.
# Deploy order: deploy-origin -> deploy-reactive -> deploy-dest -> set-vault. Each step prints the
# address to paste into .env before the next one.

-include .env
export

FORGE ?= forge
CAST  ?= cast

.PHONY: build test fmt deploy-origin deploy-reactive deploy-dest set-vault attack debt-guard latency latency-stats drain-demo status

build:
	$(FORGE) build

test:
	$(FORGE) test -vv

fmt:
	$(FORGE) fmt

## Origin: tokens + MockPair + seed liquidity on Base Sepolia.
deploy-origin:
	./script/signed.sh $(FORGE) script script/DeployOrigin.s.sol:DeployOrigin --rpc-url $(BASE_SEPOLIA_RPC) --broadcast

## Reactive: Snapline on Lasna. `forge create` (documented route; no local simulation of the system contract).
deploy-reactive:
	@test -n "$(PAIR_ADDRESS)" || (echo "set PAIR_ADDRESS first (make deploy-origin)"; exit 1)
	@echo "forge create Snapline on Lasna (keystore signer, script/signer.sh)"
	@./script/signed.sh $(FORGE) create src/Snapline.sol:Snapline --rpc-url $(LASNA_RPC) \
		--broadcast --value $(REACTIVE_FUNDING) --constructor-args \
		$(ORIGIN_CHAIN_ID) $(PAIR_ADDRESS) $(DEST_CHAIN_ID) $(WATCH_ID) $(PRICE_DEVIATION_BPS) \
		$(DEPTH_DROP_BPS) $(REFRESH_INTERVAL) $(RETRY_AFTER) $(CALLBACK_GAS_LIMIT)

## Destination: asset token + ProtectedVault on Unichain Sepolia, bound to the proxy and Snapline.
deploy-dest:
	@test -n "$(SNAPLINE_ADDRESS)" || (echo "set SNAPLINE_ADDRESS first (make deploy-reactive)"; exit 1)
	./script/signed.sh $(FORGE) script script/DeployDest.s.sol:DeployDest --rpc-url $(UNICHAIN_SEPOLIA_RPC) --broadcast

## Tells Snapline which vault to stand down on (subscribes to the vault's feedback events). Once only.
set-vault:
	@test -n "$(VAULT_ADDRESS)" || (echo "set VAULT_ADDRESS first (make deploy-dest)"; exit 1)
	@echo "cast send setVault on Lasna (keystore signer, script/signed.sh)"
	@./script/signed.sh $(CAST) send $(SNAPLINE_ADDRESS) "setVault(address)" $(VAULT_ADDRESS) \
		--rpc-url $(LASNA_RPC)

## The demo attack: one big swap on the origin pair.
attack:
	./script/signed.sh $(FORGE) script script/Attack.s.sol:Attack --rpc-url $(BASE_SEPOLIA_RPC) --broadcast

## Reads Snapline's gas debt on Lasna; calls the public coverDebt() if it is non-zero (sends only then).
debt-guard:
	./script/debt_guard.sh

## Live swap -> pause latency loops (LOOPS=20 by default; sends testnet txs; signer from .env, see script/signer.sh).
## Runs the debt guard before every loop.
latency:
	LOOPS=$(or $(LOOPS),20) ./script/latency.sh

## Summary table of deployments/latency.csv (read-only).
latency-stats:
	python3 script/latency_stats.py deployments/latency.csv

## With vs without Snapline drain demo (needs CONTROL_VAULT_ADDRESS; see deployments/DRAIN-DEMO.md).
drain-demo:
	@bash -c '. script/signer.sh && snapline_signer'
	PYTHONPATH=script python3 script/drain.py --out deployments/drain-demo.json

## Read-only state of the three contracts.
status:
	$(CAST) call $(PAIR_ADDRESS) "getReserves()(uint112,uint112,uint32)" --rpc-url $(BASE_SEPOLIA_RPC)
	$(CAST) call $(SNAPLINE_ADDRESS) "state()(uint8)" --rpc-url $(LASNA_RPC)
	$(CAST) call $(SNAPLINE_ADDRESS) "epoch()(uint256)" --rpc-url $(LASNA_RPC)
	$(CAST) call $(VAULT_ADDRESS) "paused()(bool)" --rpc-url $(UNICHAIN_SEPOLIA_RPC)
