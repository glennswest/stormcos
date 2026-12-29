#!/usr/bin/env bash
# The log volumes (#1842): forge1's 64 MiB one filled and stayed full.
#
#   sc-build deploy/test/log-volumes.sh
#
# 1. stormcert/apiserver's and the kubelet's are built at 1 GiB, and every other
#    `-logs` in image.toml has a grow policy (check-image-spec.py rule 8).
# 2. The spec check refuses a log volume with no policy, and a broken one.
# 3. A 64 MiB ext4 made as the build makes a blank, mounted and past 80 % used,
#    grows online to 1 GiB with the call the engine uses (EXT4_IOC_RESIZE_FS,
#    stormblock src/fs/grow.rs), its files unharmed. This is the kernel's half;
#    the engine's own trigger is stormblock's to test (stormblock-test#8).
set -euo pipefail
cd "$(dirname "$0")/../.."
W=$(mktemp -d "${TMPDIR:-/tmp}/logvol.XXXXXX")
dev=
trap 'umount "$W/m" 2>/dev/null || true; [ -n "$dev" ] && losetup -d "$dev" 2>/dev/null; rm -rf "${W:?}"' EXIT
fail() { echo "FAIL: log-volumes: $*" >&2; exit 1; }

python3 - "$W" << 'PY' || fail "the sizes or the grow policies"
import re, subprocess, sys
w = sys.argv[1]
src, spec = open("deploy/build-goldens.sh").read(), open("deploy/image.toml").read()
for n in ("rustkube-apiserver-logs", "rustkube-node-logs"):
    assert re.search(rf"^blank_golden {n} 1G$", src, re.M), f"{n} is not built at 1G"
def check(body):
    open(f"{w}/image.toml", "w").write(body)
    r = subprocess.run([sys.executable, "deploy/check-image-spec.py", f"{w}/image.toml"], capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr
rc, out = check(spec)
assert rc == 0, out
print("   [ok] two log volumes built at 1 GiB; every other one may grow to it")
entry = '  name = "stormlb-logs"\n  from = "pallet:system1/stormlb-logs"\n'
grow = '  grow = { max = "1G" }\n'
assert spec.count(entry + grow) == 1
for what, new, want in (
    ("no policy", "", "stays full"),
    ("no max", '  grow = { step = "1G" }\n', "with max given"),
    ("a step over max", '  grow = { max = "1G", step = "2G" }\n', "not over max"),
    ("a size it can't read", '  grow = { max = "big" }\n', "not over max"),
):
    rc, out = check(spec.replace(entry + grow, entry + new))
    assert rc != 0 and want in out, f"{what}: not refused as '{want}' (rc {rc}): {out}"
    print(f"   [ok] refused: {what}")
PY

truncate -s 64M "$W/img"
mkfs.ext4 -q -F -b 4096 -L stormlb-logs "$W/img"
dev=$(losetup -f --show "$W/img") || fail "no loop device: needs root on the build VM"
mkdir "$W/m"; mount "$dev" "$W/m"
head -c 44M /dev/urandom > "$W/m/old.log"
sum=$(sha256sum < "$W/m/old.log")
sync
used=$(df --output=pcent "$W/m" | tail -1 | tr -dc 0-9)
[ "$used" -ge 80 ] || fail "only $used % used before the grow"
truncate -s 1G "$W/img"; losetup -c "$dev"
python3 - "$W/m" << 'PY' || fail "EXT4_IOC_RESIZE_FS"
import fcntl, os, struct, sys
fd = os.open(sys.argv[1], os.O_RDONLY)
fcntl.ioctl(fd, 0x40086610, struct.pack("Q", (1 << 30) // 4096))
PY
size=$(df -BM --output=size "$W/m" | tail -1 | tr -dc 0-9)
[ "$size" -ge 900 ] || fail "$size MiB after the grow"
head -c 200M /dev/zero > "$W/m/new.log" || fail "no room after the grow"
echo 3 > /proc/sys/vm/drop_caches || true
[ "$(sha256sum < "$W/m/old.log")" = "$sum" ] || fail "old.log changed"
umount "$W/m"
e2fsck -fn "$dev" > "$W/fsck" 2>&1 || { cat "$W/fsck" >&2; fail "e2fsck after the grow"; }
echo "   [ok] 64 MiB ext4, $used % used and mounted, grown to $size MiB; files and fsck clean"
echo "PASS: log-volumes"
