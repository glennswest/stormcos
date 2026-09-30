#!/usr/bin/env bash
# The release ESP is a FAT whose type matches its cluster count (#188).
#
#   sc-build deploy/test/esp-fat.sh
#
# compose-release.py's own esp_mkfs_args and esp_fat, on image files formatted
# with 4096-byte sectors as the engine's volumes are: the 64 MiB ESP comes out
# FAT16 and fsck.fat finds nothing to say; the old `-F 32` on 64 MiB, the ESP
# every release carried until #188, is refused; a 1 GiB ESP is a real FAT32.
set -euo pipefail
cd "$(dirname "$0")/../.."
export PATH="$PATH:/usr/sbin:/sbin"
command -v mkfs.vfat > /dev/null || { echo "FAIL: no mkfs.vfat on this host"; exit 1; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/esp-fat.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

python3 - "$WORK" << 'PY'
import importlib.util, os, subprocess, sys
work = sys.argv[1]
spec = importlib.util.spec_from_file_location("compose", "deploy/compose-release.py")
c = importlib.util.module_from_spec(spec)
spec.loader.exec_module(c)

def image(name, size, args):
    p = os.path.join(work, name)
    with open(p, "wb") as f:
        f.truncate(size)
    subprocess.run(f"mkfs.vfat {args} -n EFI {p}", shell=True, check=True, capture_output=True)
    return p

def fsck_clean(p):
    r = subprocess.run(["fsck.fat", "-n", p], capture_output=True, text=True)
    return r.returncode == 0, (r.stdout + r.stderr).strip()

fails = 0
def case(what, ok, detail=""):
    global fails
    print(f"   [{'ok' if ok else 'FAIL'}] {what}{': ' + detail if detail else ''}")
    fails += not ok

# 64 MiB, the image's ESP: FAT16 at 4K sectors.
args = c.esp_mkfs_args(c.parse_size("64M"))
case("64M → -F 16 -S 4096 -s 1", args == "-F 16 -S 4096 -s 1", args)
p = image("esp64", 64 << 20, args)
fat, clusters, bps = c.esp_fat(p)
case("64M is FAT16 by its cluster count", (fat, bps) == (16, 4096) and 16000 <= clusters < 65525,
     f"FAT{fat}, {clusters} clusters, {bps}-byte sectors")
ok, out = fsck_clean(p)
case("fsck.fat -n is clean", ok, "" if ok else out[-300:])

# The ESP #188 found on 11.53: FAT32 BPB, 16,384 clusters.
p = image("old", 64 << 20, "-F 32 -S 4096")
try:
    c.esp_fat(p)
    case("the old -F 32 ESP is refused", False, "accepted")
except RuntimeError as e:
    case("the old -F 32 ESP is refused", "reads as FAT16" in str(e), str(e))

# A large ESP is a real FAT32.
args = c.esp_mkfs_args(1 << 30)
p = image("esp1g", 1 << 30, args)
fat, clusters, _ = c.esp_fat(p)
case("1G is FAT32 with >= 65525 clusters", fat == 32 and clusters >= 65525, f"{args}: FAT{fat}, {clusters} clusters")

sys.exit(1 if fails else 0)
PY
echo "PASS: esp-fat"
