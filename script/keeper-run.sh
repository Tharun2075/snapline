#!/bin/zsh
# Start the keeper bot detached. Signer settings are read from .env, like the Makefile does.
# Default: the keeper's own keystore account (KEEPER_ACCOUNT, e.g. snapline-keeper) with a password
# file (KEEPER_PASSWORD_FILE or SNAPLINE_PASSWORD_FILE), because a daemon cannot prompt.
# Fallback (warns): the keeper key is derived from PRIVATE_KEY and never stored, printed or put on argv:
#   keeper key = keccak256(deployerKey || utf8("snapline-keeper-v1"))  -> 0xb6B46b5531629e7F9A81a5De41b00B3cb6E40ba7
# Usage: script/keeper-run.sh [block|<seconds>] [keeper.py flags, e.g. --log x.jsonl]   (log: deployments/keeper-log.jsonl, not tracked; the bench log is a release asset, stdout: .keeper/keeper.out)
cd "${0:A:h}/.."
MODE=${1:-block}
export PATH=$HOME/.foundry/bin:$PATH
[[ -f .env ]] && { set -a; source ./.env; set +a; }
umask 077; mkdir -p .keeper   # private state dir, not world-writable /tmp
if [[ -n "$KEEPER_ACCOUNT" ]]; then
  [[ -n "${KEEPER_PASSWORD_FILE:-$SNAPLINE_PASSWORD_FILE}" ]] || {
    echo "keeper needs a password file. Fix: set KEEPER_PASSWORD_FILE (mode 600) in .env"; exit 1; }
  export KEEPER_ACCOUNT KEEPER_PASSWORD_FILE SNAPLINE_PASSWORD_FILE
  unset KEEPER_KEY
elif [[ -n "$PRIVATE_KEY" ]]; then
  echo "warning: no KEEPER_ACCOUNT keystore set; deriving the keeper key from PRIVATE_KEY" >&2
  export KEEPER_KEY=$(python3 -c 'import os;print(os.environ["PRIVATE_KEY"].removeprefix("0x")+b"snapline-keeper-v1".hex())' | sed 's/^/0x/' | cast keccak)
else
  echo "no signer. Fix: cast wallet import snapline-keeper --interactive, then KEEPER_ACCOUNT=snapline-keeper in .env"; exit 1
fi
unset PRIVATE_KEY
export KEEPER_VAULT_ADDRESS=$(python3 -c "import json;print(json.load(open('deployments/keeper-vault.json'))['keeperVault'])")
nohup python3 -u script/keeper.py --poll "$MODE" "${@:2}" >> .keeper/keeper.out 2>&1 &
echo "keeper started (mode $MODE, pid $!)"
