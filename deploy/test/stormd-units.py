#!/usr/bin/env python3
"""stormd-units.py <boot.d dir> (#371): every stormd container can see what its
[api] names, at the paths stormcentral's service config and this repo's goldens
use: tier-0 at /data/stormcert and /run/stormblock (its own bind, or the host's
/run). A missing pair would not stop stormd (stormd#71); the API would just
never answer, on one service, for good.
"""
import glob, os, re, sys

specs, cur = {}, None
for path in sorted(glob.glob(os.path.join(sys.argv[1], "*"))):
    for line in open(path, errors="replace"):
        m = re.match(r"spec\s+(\S+)", line)
        if m:
            cur = specs.setdefault(m.group(1), {"stormd": False, "mounts": set()})
            continue
        if re.match(r"(volume|start)\b", line):
            cur = None
        if cur is None:
            continue
        m = re.match(r"\s+mount\s+(\S+)\s+(\S+)", line)
        if m:
            cur["mounts"].add(m.group(2))
        if re.match(r"\s+argv\s+/stormd\b", line):
            cur["stormd"] = True

units = [n for n, s in specs.items() if s["stormd"]]
if len(units) < 5:
    sys.exit(f"only {len(units)} stormd units found: {units}")
bad = []
for n in units:
    m = specs[n]["mounts"]
    if "/data/stormcert" not in m:
        bad.append(f"{n}: no tier-0 at /data/stormcert")
    if not m & {"/run/stormblock", "/run"}:
        bad.append(f"{n}: no /run/stormblock")
if bad:
    sys.exit("\n".join(bad))
print(f"   stormd units: {len(units)} see tier-0 and /run/stormblock (#371)")
