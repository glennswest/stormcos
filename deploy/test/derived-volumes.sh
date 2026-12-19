#!/usr/bin/env bash
# The disposable-volume policy (#1766, stormblock#241).
#
#   sc-build deploy/test/derived-volumes.sh
#
# 1. image.toml marks cni-bin, and only cni-bin, with rd.stormblock.derived=.
# 2. Each edition's command line, as compose writes it (compose-release.py's
#    cmdline_for, which stormcentral's releases.rs mirrors), still carries it.
# 3. check-image-spec.py passes the real spec, and refuses every spec that
#    marks a volume whose writes matter, or one that some boot cannot find:
#    a data-slab blank, state, a -data volume, a log volume, a name no
#    golden makes, a volume one edition lacks, a repeated name and a
#    repeated word.
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/derived.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
python3 - "$WORK" << 'PY'
import importlib.util, re, subprocess, sys, tomllib
work = sys.argv[1]
text = open("deploy/image.toml").read()
spec = tomllib.loads(text)
line = re.search(r'text = "(console[^"]*)"', text).group(1)
words = [w for w in line.split() if w.startswith("rd.stormblock.derived=")]
assert words == ["rd.stormblock.derived=cni-bin"], f"the marked volumes are {words}, not cni-bin alone"
print("   [ok] image.toml marks cni-bin, and nothing else, disposable")

s = importlib.util.spec_from_file_location("cr", "deploy/compose-release.py")
cr = importlib.util.module_from_spec(s); s.loader.exec_module(cr)
for edition in ("cilium", "flowsdn"):
    out = cr.cmdline_for(line, spec, edition)
    assert "rd.stormblock.derived=cni-bin" in out.split(), f"{edition}: compose drops the marker: {out}"
    print(f"   [ok] {edition}: the composed command line keeps rd.stormblock.derived=cni-bin")

def check(body):
    p = f"{work}/image.toml"
    open(p, "w").write(body)
    r = subprocess.run([sys.executable, "deploy/check-image-spec.py", p], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr

rc, out = check(text)
assert rc == 0 and "1 disposable volume(s) (cni-bin)" in out, out
print("   [ok] check-image-spec.py passes the real spec: " + out.strip())

def marked(names):
    return text.replace("rd.stormblock.derived=cni-bin", "rd.stormblock.derived=" + names)

data_blank = next(g["name"] for g in spec["data_slab"]["golden"])
log = next(m["name"] for p in spec["pallet"] for m in p.get("members", []) if m.get("role") == "logs"
           and any(g["name"] == m["name"] for g in spec["slab"].get("golden", [])))
editioned = next(g["name"] for g in spec["slab"]["golden"] if "edition" in g)
bad = {
    f"a [data_slab] volume ({data_blank})": (marked(data_blank), "[data_slab] volume"),
    f"a log volume ({log})": (marked(log), "holds what the node writes"),
    "a name no golden makes": (marked("cni-bin,nosuch"), "no [[slab.golden]] creates"),
    f"one edition's volume ({editioned})": (marked(editioned), "only one edition composes"),
    "a repeated name": (marked("cni-bin,cni-bin"), "names 'cni-bin' twice"),
    "a repeated word": (marked("cni-bin rd.stormblock.derived=cni-bin"), "appears more than once"),
}
for what, (body, want) in bad.items():
    rc, out = check(body)
    assert rc != 0 and want in out, f"{what}: not refused as '{want}' (rc {rc}): {out}"
    print(f"   [ok] refused: {what}")
PY
echo "PASS: derived-volumes"
