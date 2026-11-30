#!/usr/bin/env bash
# Offline test for script/debt_guard.sh: runs a scratch copy against a fake `cast` (exported bash function,
# so it wins over ~/.foundry/bin on PATH); no network, no real sends.
# GUARD=<file> / LATENCY=<file> test another copy (the mutants in script/tests/fx must FAIL this test).
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
GUARD="${GUARD:-$here/../debt_guard.sh}"
LATENCY="${LATENCY:-$here/../latency.sh}"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/script"; cp "$GUARD" "$tmp/script/debt_guard.sh"; cp "$here/../signer.sh" "$tmp/script/"; chmod +x "$tmp/script/debt_guard.sh"
printf 'SNAPLINE_ADDRESS=0x1111111111111111111111111111111111111111\nLASNA_RPC=http://127.0.0.1:9\nPRIVATE_KEY=0xfake\n' > "$tmp/.env"
unset SNAPLINE_ACCOUNT ETH_KEYSTORE_ACCOUNT  # offline: the PRIVATE_KEY fallback path, fake key
cast() {
  case "$1" in
    call) echo "$FAKE_DEBT [fake]" ;;
    balance) echo "$FAKE_BAL" ;;
    send) echo send >> "$SENDLOG" ;;
    *) echo "fake cast: unexpected $1" >&2; return 9 ;;
  esac
}
export -f cast
fails=0
# run <name> <debt> <bal> <min_balance|-> <want_rc> <want_sends> <want_fix 0|1>
run() {
  local name=$1 want_rc=$5 want_sends=$6 want_fix=$7 rc sends fix
  export SENDLOG="$tmp/sends.$name" FAKE_DEBT=$2 FAKE_BAL=$3; : > "$SENDLOG"
  if [ "$4" = "-" ]; then unset MIN_BALANCE_WEI; else export MIN_BALANCE_WEI=$4; fi
  "$tmp/script/debt_guard.sh" > "$tmp/out.$name" 2> "$tmp/err.$name"; rc=$?
  sends=$(wc -l < "$SENDLOG" | tr -d ' ')
  fix=0; grep -q 'Fix:' "$tmp/err.$name" && fix=1
  if [ "$rc" = "$want_rc" ] && [ "$sends" = "$want_sends" ] && [ "$fix" = "$want_fix" ]; then
    echo "ok   $name rc=$rc sends=$sends fix=$fix"
  else
    echo "FAIL $name rc=$rc sends=$sends fix=$fix (want rc=$want_rc sends=$want_sends fix=$want_fix): $(tail -1 "$tmp/err.$name")"
    fails=$((fails + 1))
  fi
}
# pass cases
run debt0-funded        0                 100000000000000000   - 0 0 0
run debt-covered        5000000000000000  100000000000000000   - 0 1 0
run at-floor-exact      5000000000000000  55000000000000000    - 0 1 0
run big-balance-2pow64  0                 20000000000000000000 - 0 0 0
run floor-lowered       0                 1000                 0 0 0 0
# refusal cases: rc 1, zero sends, Fix: on stderr
run loop24              17000000000000000 12000000000000000    - 1 0 1
run low-balance-debt0   0                 1000                 - 1 0 1
run below-debt-plus-floor 5000000000000000 20000000000000000   - 1 0 1
run rpc-error-balance   5000000000000000  "Error: rpc"         - 1 0 1
run sum-past-2pow63      9223372036854775000 9223372036854775100 - 1 0 1
run one-wei-short       5000000000000000  54999999999999999    - 1 0 1
# latency.sh must call the guard as its own line (set -e stops the batch on rc 1)
if grep -qx '  ./script/debt_guard.sh' "$LATENCY"; then echo "ok   latency-calls-guard"
else echo "FAIL latency-calls-guard: no exact '  ./script/debt_guard.sh' line in $LATENCY"; fails=$((fails + 1)); fi
echo "fails=$fails"
[ "$fails" = 0 ]
