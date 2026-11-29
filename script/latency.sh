#!/usr/bin/env bash
# Live swap -> pause latency loops (sends testnet txs), then the summary table.
# The deployer key comes only from the secret store, straight into the child's env; it is never printed or written.
# Usage: LOOPS=20 ./script/latency.sh   (appends to deployments/latency.csv; failures are kept as status=fail rows)
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.foundry/bin:$PATH"
set -a; source .env; set +a
LOOPS="${LOOPS:-20}"
secret-get tripwire-deployer privkey --env PRIVATE_KEY -- \
  python3 script/latency.py --loops "$LOOPS" --out deployments/latency.csv
python3 script/latency_stats.py deployments/latency.csv
