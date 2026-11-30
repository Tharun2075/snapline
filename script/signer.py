"""Signer flags for cast, same rules as script/signer.sh (keystore account first, raw key only as a fallback).

Deployer: SNAPLINE_ACCOUNT or ETH_KEYSTORE_ACCOUNT (+ SNAPLINE_PASSWORD_FILE), else PRIVATE_KEY.
Keeper:   KEEPER_ACCOUNT (+ KEEPER_PASSWORD_FILE or SNAPLINE_PASSWORD_FILE), else KEEPER_KEY.
"""
import functools
import os
import sys

DEPLOYER = dict(accounts=("SNAPLINE_ACCOUNT", "ETH_KEYSTORE_ACCOUNT"), passwords=("SNAPLINE_PASSWORD_FILE",),
                key="PRIVATE_KEY")
KEEPER = dict(accounts=("KEEPER_ACCOUNT",), passwords=("KEEPER_PASSWORD_FILE", "SNAPLINE_PASSWORD_FILE"),
              key="KEEPER_KEY")


@functools.lru_cache(maxsize=None)
def _args(accounts, passwords, key):
    E = os.environ
    acct = next((E[v] for v in accounts if E.get(v)), "")
    if acct:
        pw = next((E[v] for v in passwords if E.get(v)), "")
        return ("--account", acct) + (("--password-file", pw) if pw else ())
    if E.get(key):
        print(f"warning: no {accounts[0]} keystore set; falling back to {key} on the command line", file=sys.stderr)
        return ("--private-key", E[key])
    sys.exit(f"no signer. Fix: import a keystore (cast wallet import <name> --interactive) and set {accounts[0]}, "
             f"or set {key} as a fallback")


def signer_args(who=DEPLOYER):
    """Flags to put after the cast subcommand, e.g. ["cast", "send", *signer_args(), ...]."""
    return list(_args(**who))
