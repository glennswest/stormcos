#!/usr/bin/env python3
"""A propagating bind's source must be a real path (#814, stormpump#213).

    propagation-sources.py <stormpump golden root>

stormpump compares a propagating mount's source with its own mountinfo at start,
and an older stormpump does so literally: a source that is a symlink (/pallets ->
p) never matches, so the unit refuses to start, every time, and with stormcert and
the kubelet that is a node with no control plane (12.62). Every `mount ... rslave`
or `rshared` in boot.d must name a volume whose path has no symlink on the root.
"""
import glob
import os
import sys

root = sys.argv[1]
vols, prop = {}, []
for f in sorted(glob.glob(root + "/etc/stormpump/boot.d/*")):
    for line in open(f):
        w = line.split("#", 1)[0].split()
        if len(w) >= 3 and w[0] == "volume":
            vols[w[1]] = w[2]
        elif len(w) >= 3 and w[0] == "mount" and {"rslave", "rshared"} & set(w[3:]):
            prop.append((os.path.basename(f), w[1]))
bad = 0
for f, v in prop:
    path = vols.get(v)
    if path is None:
        print(f"FAIL: {f}: propagating mount of an undeclared volume {v}")
        bad += 1
        continue
    cur = root
    for part in path.strip("/").split("/"):
        cur = os.path.join(cur, part) if part else cur
        if os.path.islink(cur):
            print(f"FAIL: {f}: volume {v} ({path}) goes through a symlink at {cur[len(root):]}: stormpump refuses it at start (#814)")
            bad += 1
            break
if bad:
    sys.exit(1)
print(f"PASS: {len(prop)} propagating mounts, each from a real path (#814)")
