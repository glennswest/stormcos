#!/usr/bin/env bash
# Every golden built inside build-goldens.sh's control-plane block is named in
# the block's own `wanted_any` guard (#216). A golden missing from that list is
# skipped when it is the only one in ONLY, as the platform stages special
# goldens, and the build ends in "named in ONLY and not staged".
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import re, sys
s = open("deploy/build-goldens.sh").read().split("\n")
start = next(i for i, l in enumerate(s) if l.startswith("if ! wanted_any fastetcd rustkube-apiserver"))
end = next(i for i in range(start, len(s)) if s[i].startswith("fi   # stormd present"))
listed = set(s[start].split("wanted_any")[1].split(";")[0].split())
inside = set()
for l in s[start + 1:end]:
    for m in re.finditer(r'^if !? ?(?:wanted|wanted_any) ([a-z0-9 _-]+);|\*" ([a-z0-9-]+) "\*\)', l):
        inside.update((m.group(1) or m.group(2)).split())
missing = sorted(inside - listed)
print(f"   built in the block: {' '.join(sorted(inside))}")
if missing:
    print(f"FAIL: not in its wanted_any guard: {' '.join(missing)}")
    sys.exit(1)
print("PASS: only-guards")
PY
