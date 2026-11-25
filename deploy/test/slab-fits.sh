#!/usr/bin/env bash
# The data slab holds every golden image.toml puts in it (#122), and the
# system slab's explicit size and the disk fit the pve VMs' 64 GiB (#996).
#
#   sc-build deploy/test/slab-fits.sh
#
# The slab reserves each blank's full size in slots, not what it occupies, so
# compose refuses a spec whose data goldens add up to more than [data_slab]
# size (11.83: "needs 4096 slots and the slab has 748 left of 8189"). This adds
# them up from the sizes build-goldens.sh gives them, for image.toml, and fails before a compose does. A golden whose size it
# can't find fails too, rather than counting as zero.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import re, sys, tomllib
src = open("deploy/build-goldens.sh").read()
def mib(s):
    n = float(s[:-1])
    return int(n * 1024) if s[-1] in "Gg" else int(n)
sizes = {m.group(1): m.group(2) for m in
         re.finditer(r'(?:blank_golden|mkfs_golden)\s+"?([A-Za-z0-9_.-]+)"?\s+"?([0-9]+[MG])"?', src)}
# The loops: each service's -data and -logs, and the PVC classes.
for loop in re.finditer(r'blank_golden\s+"\$who-(data|logs)"\s+([0-9]+[MG])', src):
    sizes.setdefault("*-" + loop.group(1), loop.group(2))
fails = 0
for spec in ("deploy/image.toml",):
    d = tomllib.load(open(spec, "rb")).get("data_slab")
    if not d:
        continue
    total, unknown = 0, []
    for g in d.get("golden", []):
        n = g["name"]
        s = sizes.get(n)
        if not s and (m := re.fullmatch(r"pvc-ext4j-(\d+)m", n)):
            s = m.group(1) + "M"
        if not s and n.endswith(("-data", "-logs")):
            s = sizes.get("*-" + n.rsplit("-", 1)[1])
        if not s:
            unknown.append(n)
            continue
        total += mib(s)
    cap = mib(d["size"])
    ok = total <= cap and not unknown
    print(f"   [{'ok' if ok else 'FAIL'}] {spec}: data goldens {total} MiB of [data_slab] {d['size']} ({cap - total} MiB left)"
          + (f"; no size found for {unknown}" if unknown else ""))
    fails += not ok
# The system slab and the disk (#996). The system slab has an explicit size,
# never `rest`: as `rest` it took what the data slab and the pallets left of
# the disk and fell to 1 GiB when the data slab grew. compose grows the disk
# to fit every part, and the disk must stay within the smallest test
# machine's (the pve VMs' 64 GiB). The pallets were ~26 GiB at 12.99 (48 GiB
# disk - 1022 MiB of system slab - 21 GiB of data slab, from its refusal);
# PALLETS_MIB says the figure this check uses.
import os
spec = tomllib.load(open("deploy/image.toml", "rb"))
sl, dl = spec.get("slab", {}), spec.get("data_slab", {})
ssize = str(sl.get("size", "rest"))
if ssize.lower() == "rest":
    print("   [FAIL] [slab] size is `rest`: give the system slab an explicit size (#996)")
    fails += 1
else:
    pallets = int(os.environ.get("PALLETS_MIB", 26 * 1024))
    esp = mib(spec.get("esp", {}).get("size", "64M"))
    disk = esp + pallets + mib(dl["size"]) + mib(ssize)
    ceiling = 64 * 1024
    ok = disk <= ceiling
    print(f"   [{'ok' if ok else 'FAIL'}] disk: ESP {esp} + pallets ~{pallets} + [data_slab] {dl['size']} + [slab] {ssize}"
          f" = {disk} MiB of the 64 GiB pve disk ({ceiling - disk} MiB left)")
    fails += not ok
sys.exit(1 if fails else 0)
PY
echo "PASS: slab-fits"
