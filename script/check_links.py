#!/usr/bin/env python3
"""Fail if a .md file links to a repo path that does not exist (http links and #anchors are skipped)."""
import pathlib, re, sys

bad = []
for md in pathlib.Path(".").rglob("*.md"):
    if any(p in md.parts for p in ("lib", "node_modules", ".git")):
        continue
    for target in re.findall(r"\]\(([^)\s]+)\)", md.read_text(errors="replace")):
        if target.startswith(("http://", "https://", "mailto:", "#")):
            continue
        path = (md.parent / target.split("#")[0]).resolve()
        if not path.exists():
            bad.append(f"{md}: {target}")
print("\n".join(bad) or "all linked paths exist")
sys.exit(1 if bad else 0)
