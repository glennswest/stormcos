#!/usr/bin/env bash
# The kernel command line fits, in every edition, and the mount list the
# initramfs reads mounts what the manifests use (#236, #259).
#
#   sc-build deploy/test/cmdline-fits.sh
#
# x86 takes 2047 bytes of command line; the EFI stub drops whole words past
# that and boots anyway. 11.68's 2208 bytes lost all of rd.stormblock.mount=:
# nothing was mounted and no workload started. So:
#
#   1. each edition's line, as compose writes it, is within the limit with
#      room for stormuefi's 140 bytes, carries no rd.stormblock.mount= (the
#      list is image.toml's [mounts] since #259), and compose's own guard
#      refuses one byte more;
#   2. every [mounts] path is /p/, /d/ or /l/ (the stormpump root links
#      pallets, data and logs to them) or one of the few system paths, each
#      data and logs path is one a boot manifest registers, and each volume
#      is a golden the image spec carries;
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
# The control plane's static pods (#559) reach their volumes as hostPaths.
import glob
for f in glob.glob("deploy/static-pods/*.yaml"):
    used |= set(re.findall(r"hostPath:\s*\{\s*path:\s*([^,\s}]+)", open(f).read()))
# Kept on purpose until no release carries a stormpump from before #559, whose
# units still mount them (#592): the static pods log to /var/log/pods.
RETAINED = {"/logs/fastetcd", "/logs/rustkube-controller-manager", "/logs/rustkube-scheduler"}
used |= RETAINED
SYSTEM = {"/opt/cni/bin", "/etc/cni/net.d", "/var/lib/flowsdn", "/var/lib/kubelet", "/var/log/pods", "/usr/lib/kernel",
          "/state", "/etc/stormcos/release",
          "/l"}  # node-logs: every service's logs, a directory each (#647)
LINK = {"/p/": "/pallets/", "/d/": "/data/", "/l/": "/logs/"}
fails = 0
def ok(m): print(f"   [ok] {m}")
def bad(m):
    global fails; fails += 1; print(f"   [FAIL] {m}")

# What stormuefi >= 0.8 appends when there is room: stormuefi.pallet= and
# stormuefi.disk= (two GUIDs, 106 bytes), stormuefi.version= (#21) and the SPCR
# console= (0.9.0). Past that it drops its own words and still counts the boot,
# so boot-ok cannot mark it (#381): keep room for all of them.
STORMUEFI = 140
for ed in ("cilium", "flowsdn"):
    line = cr.cmdline_for(raw, spec, ed)
    try:
        n = cr.cmdline_fits(line)
        ok(f"{ed}: {n} bytes, within {cr.CMDLINE_MAX}")
    except RuntimeError as e:
        bad(f"{ed}: {e}")
        n = len(line)
    if "rd.stormblock.mount=" in line:
        bad(f"{ed}: the line carries rd.stormblock.mount= again; the list is image.toml [mounts] (#259)")
    if n + STORMUEFI > cr.CMDLINE_MAX:
        bad(f"{ed}: {n} bytes leaves no room for stormuefi's {STORMUEFI}")
    else:
        ok(f"{ed}: {cr.CMDLINE_MAX - n} bytes to spare, room for stormuefi's {STORMUEFI}")

goldens = {g["name"] for s in ("slab", "data_slab") for g in spec.get(s, {}).get("golden", [])}
for pair in spec["mounts"]["list"]:
    name, path = pair.split(":", 1)
    if name not in goldens and name != "release":
        bad(f"[mounts]: {name} is not a golden image.toml carries")
    pre = next((p for p in LINK if path.startswith(p)), None)
    if pre:
        long = LINK[pre] + path[len(pre):]
        # A pallet may be an image, reached through the kubelet's and
        # stormvm's /pallets rather than a manifest volume of its own.
        if pre != "/p/" and long not in used:
            bad(f"[mounts]: {name} mounts at {path} ({long}), which no manifest registers")
    elif path not in SYSTEM:
        bad(f"[mounts]: {name} mounts at {path}: not /p/, /d/ or /l/ (#236)")
if not fails:
    ok(f"[mounts]: {len(spec['mounts']['list'])} volumes, every path short and one a manifest uses")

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
