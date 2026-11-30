#!/usr/bin/env python3
"""Fail if a .md file cites a src/*.sol line that no longer holds what it cites.

Checks, in every .md outside lib/:
- links `src/X.sol#Lnn` / `#Lnn-Lmm`: the range exists, the link text (if it names lines) matches the
  target, and the range holds the symbol registered for it in MANIFEST below (an unregistered ref fails);
- snippet comments `// src/X.sol:nn-mm` in ```solidity blocks: every code line of the snippet up to the
  next such comment (trailing // comments and `...` lines ignored) appears inside the cited range.
When the code moves, update the refs and the MANIFEST together.
"""
import pathlib, re, sys

# (file, first line, last line) -> text that must appear inside that range
MANIFEST = {
    ("src/Snapline.sol", 26, 31): "enum State",
    ("src/Snapline.sol", 70, 95): "State public state",
    ("src/Snapline.sol", 182, 184): "SYNC_TOPIC0",
    ("src/Snapline.sol", 192, 192): "onlySystem",
    ("src/Snapline.sol", 192, 205): "function react(",
    ("src/Snapline.sol", 195, 203): "log_.contractAddress == vault",
    ("src/Snapline.sol", 207, 244): "function _onSync(",
    ("src/Snapline.sol", 218, 222): "if (!baselined)",
    ("src/Snapline.sol", 232, 232): "epoch += 1",
    ("src/Snapline.sol", 245, 254): "retries < MAX_RETRIES",
    ("src/Snapline.sol", 259, 273): "function _onVaultPaused(",
    ("src/Snapline.sol", 265, 273): "function _onVaultUnpaused(",
    ("src/Snapline.sol", 275, 296): "requestCallbackV_1_0",
    ("src/Snapline.sol", 281, 281): "address(0)",
    ("src/Snapline.sol", 323, 333): "VAULT_UNPAUSED_TOPIC0",
    ("src/Snapline.sol", 338, 343): "function rearm(",
    ("src/Snapline.sol", 383, 383): "coverDebt",
    ("src/ProtectedVault.sol", 83, 83): "AbstractCallback(",
    ("src/ProtectedVault.sol", 103, 123): "epoch_ <= lastEpoch",
    ("src/ProtectedVault.sol", 109, 109): "onlyCallbackSender(rvmSender_)",
    ("src/ProtectedVault.sol", 134, 137): "function unpause(",
}

LINK = re.compile(r"\[([^\]]*)\]\(((?:\.\./)*src/[\w/]+\.sol)#L(\d+)(?:-L(\d+))?\)")
SNIP = re.compile(r"//\s*(src/[\w/]+\.sol):(\d+)(?:-(\d+))?")
TEXT_LINES = re.compile(r"#?L(\d+)(?:-L(\d+))?")

root = pathlib.Path(__file__).resolve().parent.parent
bad, n = [], 0


def src_lines(rel):
    p = root / rel
    return p.read_text().splitlines() if p.exists() else None


def check_range(where, rel, a, b, need=None):
    lines = src_lines(rel)
    if lines is None:
        return bad.append(f"{where}: {rel} does not exist") or None
    if not (1 <= a <= b <= len(lines)):
        return bad.append(f"{where}: {rel}:{a}-{b} is outside the file ({len(lines)} lines)") or None
    body = "\n".join(lines[a - 1:b])
    if need is not None:
        key = (rel, a, b)
        if key not in MANIFEST:
            bad.append(f"{where}: {rel}:{a}-{b} is not registered in MANIFEST")
        elif MANIFEST[key] not in body:
            bad.append(f"{where}: {rel}:{a}-{b} no longer contains {MANIFEST[key]!r}")
    return lines[a - 1:b]


def code(line):
    return re.sub(r"\s+", " ", line.split("//")[0]).strip()


for md in sorted(root.rglob("*.md")):
    if any(p in md.parts for p in ("lib", "node_modules", ".git")):
        continue
    text = md.read_text(errors="replace")
    name = md.relative_to(root)
    for m in LINK.finditer(text):
        n += 1
        rel = m.group(2).lstrip("./")
        a = int(m.group(3)); b = int(m.group(4) or a)
        where = f"{name}: [{m.group(1)}]"
        t = TEXT_LINES.search(m.group(1))
        if t and (int(t.group(1)), int(t.group(2) or t.group(1))) != (a, b):
            bad.append(f"{where}: link text names L{t.group(1)}-L{t.group(2) or t.group(1)} but targets L{a}-L{b}")
        check_range(where, rel, a, b, need=True)
    for block in re.findall(r"```solidity\n(.*?)```", text, re.S):
        cur = None
        for line in block.splitlines():
            s = SNIP.search(line)
            if s and line.strip().startswith("//"):
                n += 1
                a = int(s.group(2)); b = int(s.group(3) or a)
                rng = check_range(f"{name}: snippet {s.group(1)}:{a}-{b}", s.group(1), a, b)
                cur = (s.group(1), a, b, [code(x) for x in rng] if rng else None)
                continue
            c = code(line)
            if not c or c.startswith("..."):
                continue
            if cur is None:
                bad.append(f"{name}: snippet line without a src ref above it: {c!r}")
            elif cur[3] is not None and not any(c in x for x in cur[3]):
                bad.append(f"{name}: {c!r} is not in {cur[0]}:{cur[1]}-{cur[2]}")

print("\n".join(bad) or f"{n} src line refs ok")
sys.exit(1 if bad else 0)
