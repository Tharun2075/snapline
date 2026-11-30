#!/usr/bin/env bash
# Live swap -> pause latency loops (sends testnet txs), then the summary table.
# The signer comes from .env via script/signer.sh: SNAPLINE_ACCOUNT keystore (default) or PRIVATE_KEY (fallback);
# it is passed to cast only and never printed or written.
# Before every loop the debt guard settles any Lasna gas debt (script/debt_guard.sh), so a loop's feedback
# event cannot be lost to an unpaid balance (the loop-24 failure in deployments/LATENCY.md).
# Usage: LOOPS=20 ./script/latency.sh   (appends to deployments/latency.csv; failures are kept as status=fail rows)
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:$PATH"
set -a; . ./.env; set +a
. ./script/signer.sh; snapline_signer  # fails early when no signer is set
LOOPS="${LOOPS:-20}"
dir=1  # swap direction alternates so the price stays put
for _ in $(seq 1 "$LOOPS"); do
  ./script/debt_guard.sh
  python3 script/latency.py --loops 1 --start-dir "$dir" --out deployments/latency.csv
  dir=$((1 - dir))
done
python3 script/latency_stats.py deployments/latency.csv
