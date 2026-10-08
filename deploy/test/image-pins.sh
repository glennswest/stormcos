#!/usr/bin/env bash
# Every pinned image names where it came from (#447, stormcentral#570).
#
# Each non-comment line of deploy/pinned-images.txt is
#   name repository sha256:<64 hex> <ref> upstream=<project>@<tag> commit=<40 hex> built-by=<...> notes=<url>
# A pin with no upstream record is an image with no trace, and fails here.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import re, sys
bad, n = [], 0
for i, l in enumerate(open("deploy/pinned-images.txt"), 1):
    l = l.strip()
    if not l or l.startswith("#"):
        continue
    n += 1
    p = l.split()
    kv = dict(x.split("=", 1) for x in p[4:] if "=" in x)
    why = []
    if len(p) < 4 or not re.fullmatch(r"sha256:[0-9a-f]{64}", p[2]): why.append("digest")
    if not re.fullmatch(r"[\w.-]+@[\w.-]+", kv.get("upstream", "")): why.append("upstream=<project>@<tag>")
    if not re.fullmatch(r"[0-9a-f]{40}", kv.get("commit", "")): why.append("commit=<40 hex>")
    for k in ("built-by", "notes"):
        if not kv.get(k): why.append(f"{k}=")
    if why:
        bad.append(f"line {i} ({p[0]}): missing {', '.join(why)}")
    else:
        print(f"   [ok] {p[0]}: {kv['upstream']} {kv['commit'][:12]} by {kv['built-by']}")
if bad:
    print("FAIL: pins without their upstream record (#447):\n  " + "\n  ".join(bad)); sys.exit(1)
print(f"PASS: image-pins ({n} pins, each traced)")
PY
