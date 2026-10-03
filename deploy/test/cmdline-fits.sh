#!/usr/bin/env bash
# The kernel command line fits, in every edition, and mounts what the
# manifests use (#236).
#
#   sc-build deploy/test/cmdline-fits.sh
#
# x86 takes 2047 bytes of command line; the EFI stub drops whole words past
# that and boots anyway. 11.68's 2208 bytes lost all of rd.stormblock.mount=:
# nothing was mounted and no workload started. So:
#
#   1. each edition's line, as compose writes it, is within the limit, and
#      compose's own guard refuses one byte more;
#   2. every mount path is /p/, /d/ or /l/ (the stormpump root links pallets,
#      data and logs to them) or one of the few system paths, and each
#      data and logs path is one a boot manifest registers;
#   3. the stormpump root carries the three links.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import importlib.util, re, sys, tomllib
s = importlib.util.spec_from_file_location("cr", "deploy/compose-release.py")
cr = importlib.util.module_from_spec(s); s.loader.exec_module(cr)
spec = tomllib.load(open("deploy/image.toml", "rb"))
raw = re.search(r'text = "(console[^"]*)"', open("deploy/image.toml").read()).group(1)
build = open("deploy/build-goldens.sh").read()
used = set(re.findall(r"^volume\s+\S+\s+(\S+)", build, re.M))
SYSTEM = {"/opt/cni/bin", "/var/lib/kubelet", "/var/log/pods", "/usr/lib/kernel",
          "/state", "/etc/stormcos/release"}
LINK = {"/p/": "/pallets/", "/d/": "/data/", "/l/": "/logs/"}
fails = 0
def ok(m): print(f"   [ok] {m}")
def bad(m):
    global fails; fails += 1; print(f"   [FAIL] {m}")

for ed in ("cilium", "flowsdn"):
    line = cr.cmdline_for(raw, spec, ed)
    try:
        n = cr.cmdline_fits(line)
        ok(f"{ed}: {n} bytes, within {cr.CMDLINE_MAX}")
    except RuntimeError as e:
        bad(f"{ed}: {e}")
    for pair in re.search(r"rd\.stormblock\.mount=(\S+)", line).group(1).split(","):
        name, path = pair.split(":", 1)
        pre = next((p for p in LINK if path.startswith(p)), None)
        if pre:
            long = LINK[pre] + path[len(pre):]
            # A pallet may be an image, reached through the kubelet's and
            # stormvm's /pallets rather than a manifest volume of its own.
            if pre != "/p/" and long not in used:
                bad(f"{ed}: {name} mounts at {path} ({long}), which no manifest registers")
        elif path not in SYSTEM:
            bad(f"{ed}: {name} mounts at {path}: not /p/, /d/ or /l/ (#236)")
    if not fails:
        ok(f"{ed}: every mount path is short and one a manifest uses")

try:
    cr.cmdline_fits("x" * (cr.CMDLINE_MAX + 1)); bad("compose accepts a 2048-byte line")
except RuntimeError:
    ok("compose refuses a 2048-byte line")

for l, tgt in (("pallets", "p"), ("data", "d"), ("logs", "l")):
    if f'ln -sfn {tgt} "$MNT/{l}"' in build: ok(f"stormpump root: {l} -> {tgt}")
    else: bad(f"stormpump root has no {l} -> {tgt}")
sys.exit(1 if fails else 0)
PY
echo "PASS: cmdline-fits"
