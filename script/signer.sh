# Signer flags for cast/forge, shared by the Makefile and every script (bash and zsh; source it).
# Default: an encrypted Foundry keystore (~/.foundry/keystores), so no key ever sits on the command line:
#   SNAPLINE_ACCOUNT (or ETH_KEYSTORE_ACCOUNT) = keystore name, e.g. snapline-deployer;
#   SNAPLINE_PASSWORD_FILE = optional password file (without it cast asks for the password).
# Fallback for CI and quick tests: PRIVATE_KEY, passed as --private-key (visible in `ps`), with a warning.
# `snapline_signer` sets the SIGNER array; script/signed.sh <tool> <subcommand> ... runs a tool with it.
snapline_signer() {
  local acct="${SNAPLINE_ACCOUNT:-${ETH_KEYSTORE_ACCOUNT:-}}"
  if [ -n "$acct" ]; then
    SIGNER=(--account "$acct")
    if [ -n "${SNAPLINE_PASSWORD_FILE:-}" ]; then SIGNER+=(--password-file "$SNAPLINE_PASSWORD_FILE"); fi
  elif [ -n "${PRIVATE_KEY:-}" ]; then
    echo "warning: no SNAPLINE_ACCOUNT keystore set; falling back to PRIVATE_KEY on the command line" >&2
    SIGNER=(--private-key "$PRIVATE_KEY")
  else
    echo "no signer. Fix: cast wallet import snapline-deployer --interactive, then SNAPLINE_ACCOUNT=snapline-deployer in .env (or PRIVATE_KEY as a fallback)" >&2
    return 1
  fi
}
