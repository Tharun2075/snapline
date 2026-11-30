#!/usr/bin/env bash
# Debt guard: reads Snapline's gas debt on Lasna and calls the public coverDebt() when it is non-zero.
# A reactive contract whose debt passes its balance stops running and missed events are not replayed
# (loop 24 in deployments/LATENCY.md). Needs SNAPLINE_ADDRESS, LASNA_RPC and, only to send,
# a signer (.env): SNAPLINE_ACCOUNT keystore, or PRIVATE_KEY as fallback (script/signer.sh).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:$PATH"
ENV_FILE="${ENV_FILE:-.env}"  # e.g. ENV_FILE=.env.v2 for the v2 watch
if [ -f "$ENV_FILE" ]; then set -a; . "./$ENV_FILE"; set +a; fi
: "${SNAPLINE_ADDRESS:?set SNAPLINE_ADDRESS in .env}"
: "${LASNA_RPC:?set LASNA_RPC in .env}"
SYSTEM=0x8888888888888888888888888888888888888888  # Lasna system contract (AbstractReactive.SYSTEM)
debt=$(cast call "$SYSTEM" "debt(address)(uint256)" "$SNAPLINE_ADDRESS" --rpc-url "$LASNA_RPC" | awk '{print $1}')
bal=$(cast balance "$SNAPLINE_ADDRESS" --rpc-url "$LASNA_RPC")
echo "snapline debt=${debt} wei balance=${bal} wei"
# Floor check before any send: refuse when the balance (non-numeric = RPC error) is below debt + floor,
# so a batch never starts a loop whose debt can pass the balance. bc keeps wei sums exact past 2^63.
floor=${MIN_BALANCE_WEI:-50000000000000000}  # 0.05 lREACT, about 3x the 0.017 debt that stopped loop 24
need=$(echo "$debt + $floor" | bc 2>/dev/null || true)
if ! [[ "$bal" =~ ^[0-9]+$ && "$debt" =~ ^[0-9]+$ && "$floor" =~ ^[0-9]+$ ]] \
   || [ "$(echo "$bal < $need" | bc)" != "0" ]; then
  echo "balance ${bal} wei below debt+floor ${need:-?} wei. Fix: send lREACT to $SNAPLINE_ADDRESS on Lasna (or lower MIN_BALANCE_WEI)" >&2
  exit 1
fi
if [ "$debt" != "0" ]; then
  . ./script/signer.sh; snapline_signer
  cast send "${SIGNER[@]}" "$SNAPLINE_ADDRESS" "coverDebt()" --rpc-url "$LASNA_RPC" >/dev/null
  echo "coverDebt() sent; debt now $(cast call "$SYSTEM" "debt(address)(uint256)" "$SNAPLINE_ADDRESS" --rpc-url "$LASNA_RPC" | awk '{print $1}') wei"
fi
