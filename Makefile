# Snapline: build, test, deploy (Base Sepolia -> Lasna -> Unichain Sepolia), attack, latency.
# Deploy order: deploy-origin -> deploy-reactive -> deploy-dest -> set-vault. Each step prints the
# address to paste into .env before the next one.

-include .env
export

FORGE ?= forge
CAST  ?= cast

CALLBACK_PROXY ?= 0x775c9B990ADe401060B78D0e98684eEf8d2466C1
.PHONY: bootstrap coverage-bench build test fmt deploy-origin deploy-reactive deploy-dest deploy-control set-vault attack debt-guard latency latency-stats check-refs drain-demo status \
	deploy-lending deploy-lending-snapline deploy-lending-vault lending-set-vault lending-demo lending-worstcase

# Fresh clone: fetch submodules, build, run the offline tests.
bootstrap:
	git submodule update --init --recursive
	$(FORGE) build
	$(FORGE) test

build:
	$(FORGE) build

test:
	@test -f lib/openzeppelin-contracts/package.json -a -f lib/forge-std/src/Test.sol -a -d lib/reactive-lib-omni/src || git submodule update --init --recursive
	$(FORGE) test -vv

fmt:
	$(FORGE) fmt

## Origin: tokens + MockPair + seed liquidity on Base Sepolia.
deploy-origin:
	./script/signed.sh $(FORGE) script script/DeployOrigin.s.sol:DeployOrigin --rpc-url $(BASE_SEPOLIA_RPC) --broadcast

## Reactive: Snapline on Lasna. `forge create` (documented route; no local simulation of the system contract).
deploy-reactive:
	@test -n "$(PAIR_ADDRESS)" || (echo "set PAIR_ADDRESS first (make deploy-origin)"; exit 1)
	@echo "forge create Snapline on Lasna (keystore signer, script/signer.sh), baseline seeded from live reserves"
	@SEED="$$(python3 script/seed.py $(PAIR_ADDRESS) $(BASE_SEPOLIA_RPC))" && echo "seed price/depth: $$SEED" && \
	./script/signed.sh $(FORGE) create src/Snapline.sol:Snapline --rpc-url $(LASNA_RPC) \
		--broadcast --value $(REACTIVE_FUNDING) --constructor-args \
		$(ORIGIN_CHAIN_ID) $(PAIR_ADDRESS) $(DEST_CHAIN_ID) $(WATCH_ID) $(PRICE_DEVIATION_BPS) \
		$(DEPTH_DROP_BPS) $(REFRESH_INTERVAL) $(RETRY_AFTER) $(CALLBACK_GAS_LIMIT) $$SEED

## Destination: asset token + ProtectedVault on Unichain Sepolia, bound to the proxy and Snapline.
deploy-dest:
	@test -n "$(SNAPLINE_ADDRESS)" || (echo "set SNAPLINE_ADDRESS first (make deploy-reactive)"; exit 1)
	./script/signed.sh $(FORGE) script script/DeployDest.s.sol:DeployDest --rpc-url $(UNICHAIN_SEPOLIA_RPC) --broadcast

## Tells Snapline which vault to stand down on (subscribes to the vault's feedback events). Once only.
# Control vault for the keeper baseline: same ProtectedVault code, but reactiveSender is 0x...dEaD so
# Snapline can never pause it; only the keeper (owner) does. Set CONTROL_VAULT_ADDRESS from the output.
deploy-control:
	@test -n "$(ASSET_ADDRESS)" || (echo "set ASSET_ADDRESS first (svUSD from make deploy-dest)"; exit 1)
	@echo "forge create control ProtectedVault on Unichain Sepolia (keystore signer, script/signed.sh)"
	@./script/signed.sh $(FORGE) create src/ProtectedVault.sol:ProtectedVault --rpc-url $(UNICHAIN_SEPOLIA_RPC) \
		--broadcast --constructor-args $(CALLBACK_PROXY) 0x000000000000000000000000000000000000dEaD \
		$(ASSET_ADDRESS) $(WATCH_ID) | tee /dev/stderr | awk '/Deployed to:/ {print "CONTROL_VAULT_ADDRESS=" $$3}'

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
check-refs:
	python3 script/check_line_refs.py

latency-stats:
	python3 script/latency_stats.py deployments/latency-v2.csv

## Read-only: keeper RPC load for N pools on Base Sepolia (compare with deployments/coverage-scale.json).
coverage-bench:
	python3 script/coverage_bench.py keeper-load --pools 1,10,50,100 --max-s 400 --out runs/keeper-load.json

## With vs without Snapline drain demo (needs CONTROL_VAULT_ADDRESS; see deployments/DRAIN-DEMO.md).
drain-demo:
	@bash -c '. script/signer.sh && snapline_signer'
	PYTHONPATH=script python3 script/drain.py --out runs/drain-demo.json

## Read-only state of the three contracts.
status:
	$(CAST) call $(PAIR_ADDRESS) "getReserves()(uint112,uint112,uint32)" --rpc-url $(BASE_SEPOLIA_RPC)
	$(CAST) call $(SNAPLINE_ADDRESS) "state()(uint8)" --rpc-url $(LASNA_RPC)
	$(CAST) call $(SNAPLINE_ADDRESS) "epoch()(uint256)" --rpc-url $(LASNA_RPC)
	$(CAST) call $(VAULT_ADDRESS) "paused()(bool)" --rpc-url $(UNICHAIN_SEPOLIA_RPC)

## Lending-market drain demo, all on Unichain Sepolia (see deployments/LENDING-DEMO.md). Order:
## deploy-lending -> deploy-lending-snapline -> deploy-lending-vault -> lending-set-vault. Paste each printed
## LEND_* address into .env before the next step. Snapline here watches the vault's own chain (origin = dest).
deploy-lending:
	./script/signed.sh $(FORGE) script script/DeployLending.s.sol:DeployLendingPool --rpc-url $(UNICHAIN_SEPOLIA_RPC) --broadcast

deploy-lending-snapline:
	@test -n "$(LEND_PAIR)" || (echo "set LEND_PAIR first (make deploy-lending)"; exit 1)
	@SEED="$$(python3 script/seed.py $(LEND_PAIR) $(UNICHAIN_SEPOLIA_RPC))" && echo "seed price/depth: $$SEED" && \
	./script/signed.sh $(FORGE) create src/Snapline.sol:Snapline --rpc-url $(LASNA_RPC) \
		--broadcast --value $(REACTIVE_FUNDING) --constructor-args \
		$(DEST_CHAIN_ID) $(LEND_PAIR) $(DEST_CHAIN_ID) $(WATCH_ID) $(PRICE_DEVIATION_BPS) \
		$(DEPTH_DROP_BPS) $(REFRESH_INTERVAL) $(RETRY_AFTER) $(CALLBACK_GAS_LIMIT) $$SEED

deploy-lending-vault:
	@test -n "$(LEND_SNAPLINE)" || (echo "set LEND_SNAPLINE first (make deploy-lending-snapline)"; exit 1)
	./script/signed.sh $(FORGE) script script/DeployLending.s.sol:DeployLendingVault --rpc-url $(UNICHAIN_SEPOLIA_RPC) --broadcast

lending-set-vault:
	@test -n "$(LEND_VAULT)" || (echo "set LEND_VAULT first (make deploy-lending-vault)"; exit 1)
	@./script/signed.sh $(CAST) send $(LEND_SNAPLINE) "setVault(address)" $(LEND_VAULT) --rpc-url $(LASNA_RPC)

## Live over-borrow runs against the control and protected lending vaults (RUNS=3 by default; testnet txs).
lending-demo:
	@bash -c '. script/signer.sh && snapline_signer'
	PYTHONPATH=script python3 script/lend_drain.py --runs $(or $(RUNS),3) --out runs/lending-demo.json

## Worst-case attacker against the capped vault pair (LENDCAP_* in .env): pre-signed borrowMax() from the swap on.
lending-worstcase:
	@bash -c '. script/signer.sh && snapline_signer'
	LEND_PAIR=$(LENDCAP_PAIR) LEND_CONTROL=$(LENDCAP_CONTROL) LEND_VAULT=$(LENDCAP_VAULT) LEND_SNAPLINE=$(LENDCAP_SNAPLINE) \
	  PYTHONPATH=script python3 script/lend_drain.py --worst --runs $(or $(RUNS),3) --out runs/lending-worstcase.json
