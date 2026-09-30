#!/usr/bin/env bash
# A pallet that carries a kernel is labelled with that kernel (#57).
#
#   sc-build deploy/test/pallet-label.sh
#
# compose-release.py's own kernel_version and pallet_label, on a build
# manifest shaped as build-goldens.sh's record_asset writes it
# (`kernel vmlinuz <sha> <bytes> kernel <uname -r>`), and on the real specs.
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/pallet-label.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/root/build" "$WORK/none/build"
printf 'build\t20260930T000000Z-abc\tabc\t0\tdev\n' > "$WORK/root/build/manifest.tsv"
printf 'initramfs\tinitramfs\t%064d\t100\tstormblock@1234567 kernel 7.2.5-100.fc43.x86_64\n' 1 >> "$WORK/root/build/manifest.tsv"
printf 'kernel\tvmlinuz\t%064d\t200\tkernel 7.2.5-100.fc43.x86_64\n' 2 >> "$WORK/root/build/manifest.tsv"
printf 'build\t20260930T000000Z-abc\tabc\t0\tdev\n' > "$WORK/none/build/manifest.tsv"
python3 - "$WORK" << 'PY'
import importlib.util, sys, tomllib
work = sys.argv[1]
spec = importlib.util.spec_from_file_location("compose", "deploy/compose-release.py")
c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
fails = 0
def case(what, ok, detail=""):
    global fails
    print(f"   [{'ok' if ok else 'FAIL'}] {what}{': ' + str(detail) if detail else ''}")
    fails += not ok
def refused(f):
    try:
        f(); return None
    except RuntimeError as e:
        return str(e)

kver = c.kernel_version(f"{work}/root")
case("the build's kernel, without the arch", kver == "7.2.5-100.fc43", kver)
case("no kernel row: None", c.kernel_version(f"{work}/none") is None)

kp = {"name": "kernel1", "kind": "boot", "members": [{"name": "kernel", "role": "kernel"}]}
case("kernel pallet, no spec label → the kernel's", c.pallet_label(kp, kver) == kver)
case("kernel pallet, spec label that agrees", c.pallet_label({**kp, "version_label": kver}, kver) == kver)
e = refused(lambda: c.pallet_label({**kp, "version_label": "6.17.1-300.fc43"}, kver))
case("kernel pallet, the stale 6.17.1 label is refused", e and "6.17.1-300.fc43" in e and kver in e, e)
e = refused(lambda: c.pallet_label(kp, None))
case("kernel pallet, no recorded kernel is refused", e and "no kernel version" in e, e)
other = {"name": "system1", "version_label": "stormpump-0.1.0", "members": [{"name": "root", "role": "root"}]}
case("other pallets keep their spec label", c.pallet_label(other, kver) == "stormpump-0.1.0")

for f in ("deploy/image.toml", "deploy/image-storage.toml"):
    s = tomllib.load(open(f, "rb"))
    labels = {p["name"]: c.pallet_label(p, kver) for p in s["pallet"]}
    case(f"{f}: kernel1 is labelled {kver}", labels.get("kernel1") == kver, labels.get("kernel1"))
sys.exit(1 if fails else 0)
PY
echo "PASS: pallet-label"
