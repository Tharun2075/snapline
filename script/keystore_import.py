#!/usr/bin/env python3
"""Import a key into a Foundry keystore without putting the key or the password on argv.

Drives `cast wallet import <name> --interactive` through a pseudo-terminal, so the key and the
password only travel over the tty. Nothing is printed except the address cast reports.

Usage:  PRIVATE_KEY=0x.. python3 script/keystore_import.py snapline-deployer <password-file>
        PRIVATE_KEY=0x.. python3 script/keystore_import.py snapline-keeper <password-file> --derive-keeper
--derive-keeper stores keccak256(PRIVATE_KEY || utf8("snapline-keeper-v1")), the keeper's own key.
Most people can simply run `cast wallet import snapline-deployer --interactive` by hand instead.
"""
import os
import pty
import re
import subprocess
import sys


def keeper_key(pk: str) -> str:
    data = "0x" + pk.removeprefix("0x") + b"snapline-keeper-v1".hex()
    return subprocess.run(["cast", "keccak"], input=data, capture_output=True, text=True,
                          check=True).stdout.strip()


def main() -> int:
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    name, pw_file = sys.argv[1], sys.argv[2]
    key = os.environ.get("PRIVATE_KEY") or sys.exit("set PRIVATE_KEY in the environment")
    if "--derive-keeper" in sys.argv[3:]:
        key = keeper_key(key)
    password = open(pw_file).read().rstrip("\n")
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp("cast", ["cast", "wallet", "import", name, "--interactive"])
    out, answers = b"", [key, password, password]
    while True:
        try:
            chunk = os.read(fd, 1024)
        except OSError:
            break
        if not chunk:
            break
        out += chunk
        # cast asks for the key, then the password twice; answer each prompt once it appears
        if answers and out.rstrip().endswith(b":"):
            os.write(fd, (answers.pop(0) + "\n").encode())
            out = b""
    _, status = os.waitpid(pid, 0)
    addr = re.search(rb"0x[0-9a-fA-F]{40}", out)
    print(f"{name}: {addr.group().decode() if addr else 'no address reported'}")
    return os.waitstatus_to_exitcode(status)


if __name__ == "__main__":
    sys.exit(main())
