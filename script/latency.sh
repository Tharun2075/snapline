#!/usr/bin/env bash
# Live swap -> pause latency loops (sends testnet txs), then the summary table.
# The signer comes from .env via script/signer.sh: SNAPLINE_ACCOUNT keystore (default) or PRIVATE_KEY (fallback);
# it is passed to cast only and never printed or written.
# Before every loop the debt guard settles any Lasna gas debt (script/debt_guard.sh), so a loop's feedback
# event cannot be lost to an unpaid balance (the loop-24 failure in deployments/LATENCY.md).
# Usage: LOOPS=20 ./script/latency.sh   (appends to $OUT, default deployments/latency.csv; failures are kept as status=fail rows)
# v2 watch: ENV_FILE=.env.v2 OUT=deployments/latency-v2.csv LOOPS=20 ./script/latency.sh
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:$PATH"
ENV_FILE="${ENV_FILE:-.env}"; export ENV_FILE
OUT="${OUT:-deployments/latency.csv}"
set -a; . "./$ENV_FILE"; set +a
. ./script/signer.sh; snapline_signer  # fails early when no signer is set
LOOPS="${LOOPS:-20}"
dir=1  # swap direction alternates so the price stays put
for _ in $(seq 1 "$LOOPS"); do
  ./script/debt_guard.sh
  python3 script/latency.py --loops 1 --start-dir "$dir" --out "$OUT"
  dir=$((1 - dir))
done
# close the last cycle: un-pause and wait for the feedback re-arm (PAUSED -> ARMED)
python3 script/latency.py --close --out "$OUT"
python3 script/latency_stats.py "$OUT"
