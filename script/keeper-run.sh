#!/bin/zsh
# Start the keeper bot detached. PRIVATE_KEY is read from .env, like the Makefile does.
# The keeper key is derived from the deployer key and never stored or printed:
#   keeper key = keccak256(deployerKey || utf8("snapline-keeper-v1"))  -> 0xb6B46b5531629e7F9A81a5De41b00B3cb6E40ba7
# Usage: script/keeper-run.sh [block|<seconds>]   (log: deployments/keeper-log.jsonl, stdout: .keeper/keeper.out)
cd "${0:A:h}/.."
MODE=${1:-block}
export PATH=$HOME/.foundry/bin:$PATH
[[ -f .env ]] && { set -a; source ./.env; set +a; }
[[ -n "$PRIVATE_KEY" ]] || { echo "set PRIVATE_KEY in .env"; exit 1; }
umask 077; mkdir -p .keeper   # private state dir, not world-writable /tmp
export KEEPER_KEY=$(cast keccak "$(cast concat-hex $PRIVATE_KEY $(cast from-utf8 snapline-keeper-v1))")
unset PRIVATE_KEY
export KEEPER_VAULT_ADDRESS=$(python3 -c "import json;print(json.load(open('deployments/keeper-vault.json'))['keeperVault'])")
nohup python3 -u script/keeper.py --poll "$MODE" >> .keeper/keeper.out 2>&1 &
echo "keeper started (mode $MODE, pid $!)"
