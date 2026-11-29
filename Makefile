# Tripwire: build, test, deploy (Base Sepolia -> Lasna -> Unichain Sepolia), attack, latency.
# Deploy order: deploy-origin -> deploy-reactive -> deploy-dest -> set-vault. Each step prints the
# address to paste into .env before the next one.

-include .env
export

FORGE ?= forge
CAST  ?= cast

.PHONY: build test fmt deploy-origin deploy-reactive deploy-dest set-vault attack latency status

build:
	$(FORGE) build

test:
	$(FORGE) test -vv

fmt:
	$(FORGE) fmt

## Origin: tokens + MockPair + seed liquidity on Base Sepolia.
deploy-origin:
	$(FORGE) script script/DeployOrigin.s.sol:DeployOrigin --rpc-url $(BASE_SEPOLIA_RPC) --broadcast

## Reactive: Tripwire on Lasna. `forge create` (documented route; no local simulation of the system contract).
deploy-reactive:
	@test -n "$(PAIR_ADDRESS)" || (echo "set PAIR_ADDRESS first (make deploy-origin)"; exit 1)
	@echo "forge create Tripwire on Lasna (key hidden)"
	@$(FORGE) create src/Tripwire.sol:Tripwire --rpc-url $(LASNA_RPC) --private-key $(PRIVATE_KEY) \
		--broadcast --value $(REACTIVE_FUNDING) --constructor-args \
		$(ORIGIN_CHAIN_ID) $(PAIR_ADDRESS) $(DEST_CHAIN_ID) $(WATCH_ID) $(PRICE_DEVIATION_BPS) \
		$(DEPTH_DROP_BPS) $(REFRESH_INTERVAL) $(RETRY_AFTER) $(CALLBACK_GAS_LIMIT)

## Destination: asset token + ProtectedVault on Unichain Sepolia, bound to the proxy and Tripwire.
deploy-dest:
	@test -n "$(TRIPWIRE_ADDRESS)" || (echo "set TRIPWIRE_ADDRESS first (make deploy-reactive)"; exit 1)
	$(FORGE) script script/DeployDest.s.sol:DeployDest --rpc-url $(UNICHAIN_SEPOLIA_RPC) --broadcast

## Tells Tripwire which vault to stand down on (subscribes to the vault's feedback events). Once only.
set-vault:
	@test -n "$(VAULT_ADDRESS)" || (echo "set VAULT_ADDRESS first (make deploy-dest)"; exit 1)
	@echo "cast send setVault on Lasna (key hidden)"
	@$(CAST) send $(TRIPWIRE_ADDRESS) "setVault(address)" $(VAULT_ADDRESS) \
		--rpc-url $(LASNA_RPC) --private-key $(PRIVATE_KEY)

## The demo attack: one big swap on the origin pair.
attack:
	$(FORGE) script script/Attack.s.sol:Attack --rpc-url $(BASE_SEPOLIA_RPC) --broadcast

## Swap-to-pause latency from on-chain timestamps (stub; see script/latency.sh).
latency:
	./script/latency.sh

## Read-only state of the three contracts.
status:
	$(CAST) call $(PAIR_ADDRESS) "getReserves()(uint112,uint112,uint32)" --rpc-url $(BASE_SEPOLIA_RPC)
	$(CAST) call $(TRIPWIRE_ADDRESS) "state()(uint8)" --rpc-url $(LASNA_RPC)
	$(CAST) call $(TRIPWIRE_ADDRESS) "epoch()(uint256)" --rpc-url $(LASNA_RPC)
	$(CAST) call $(VAULT_ADDRESS) "paused()(bool)" --rpc-url $(UNICHAIN_SEPOLIA_RPC)
