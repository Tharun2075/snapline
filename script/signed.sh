#!/usr/bin/env bash
# Runs `<tool> <subcommand> <signer flags> <rest>` with the signer from script/signer.sh (keystore first).
# Usage: script/signed.sh cast send <to> <sig> ...   |   script/signed.sh forge create <contract> ...
set -euo pipefail
. "$(dirname "$0")/signer.sh"
snapline_signer
exec "$1" "$2" "${SIGNER[@]}" "${@:3}"
