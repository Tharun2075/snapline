#!/usr/bin/env bash
# Swap-to-pause latency (STUB, not yet run against live chains).
# Reads the attack tx block time on Base Sepolia and the first VaultPaused log on Unichain Sepolia
# after it, and prints the difference in seconds. Read-only: no transactions are sent.
# Env: ATTACK_TX, VAULT_ADDRESS, BASE_SEPOLIA_RPC, UNICHAIN_SEPOLIA_RPC.
set -euo pipefail
: "${ATTACK_TX:?set ATTACK_TX (hash of the attack swap on Base Sepolia)}"
: "${VAULT_ADDRESS:?set VAULT_ADDRESS}"

swap_block=$(cast receipt "$ATTACK_TX" blockNumber --rpc-url "$BASE_SEPOLIA_RPC")
swap_ts=$(cast block "$swap_block" timestamp --rpc-url "$BASE_SEPOLIA_RPC")

# First Unichain block at or after the swap time, then the first VaultPaused log from there on.
dest_from=$(cast find-block "$swap_ts" --rpc-url "$UNICHAIN_SEPOLIA_RPC")
pause_block=$(cast logs --from-block "$dest_from" --address "$VAULT_ADDRESS" \
  "VaultPaused(uint256,uint256,uint256,uint8)" --rpc-url "$UNICHAIN_SEPOLIA_RPC" --json \
  | python3 -c 'import json,sys; l=json.load(sys.stdin); print(int(l[0]["blockNumber"],16) if l else "")')
if [ -z "$pause_block" ]; then
  echo "no VaultPaused log on the vault since block $dest_from yet"; exit 2
fi
pause_ts=$(cast block "$pause_block" timestamp --rpc-url "$UNICHAIN_SEPOLIA_RPC")
echo "swap   block $swap_block ts $swap_ts (Base Sepolia)"
echo "pause  block $pause_block ts $pause_ts (Unichain Sepolia)"
echo "latency_seconds=$((pause_ts - swap_ts))"
