#!/usr/bin/env bash
# The log volumes (#1842): forge1's 64 MiB one filled and stayed full.
#
#   sc-build deploy/test/log-volumes.sh
#
# 1. stormcert/apiserver's and the kubelet's are built at 1 GiB, and every other
#    `-logs` in image.toml has a grow policy (check-image-spec.py rule 8).
# 2. The spec check refuses a log volume with no policy, and a broken one.
# 3. A 64 MiB ext4 made as the build makes a blank, mounted and past 80 % used,
#    grows online to 1 GiB, its files unharmed: resize2fs in a guest, the call the
#    engine makes (EXT4_IOC_RESIZE_FS, stormblock src/fs/grow.rs). This is the kernel's half;
#    the engine's own trigger is stormblock's to test (stormblock-test#8).
set -euo pipefail
cd "$(dirname "$0")/../.."
W=$(mktemp -d "${TMPDIR:-/tmp}/logvol.XXXXXX")
trap 'rm -rf "${W:?}"' EXIT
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
entry = re.search(r'  name = "stormlb-logs"\n(?:  owner = .*\n)?  from = "pallet:system1/stormlb-logs"\n', spec).group(0)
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

# A blank's digest carries its size, or a resized one is "unchanged" to the
# platform and never sealed.
digest() (
    STAGE_DIR="$W/dg"; GOLDEN_MAP="$W/dg/map"; GOLDEN_STATE="$W/dg"; mkdir -p "$W/dg/tree"
    eval "$(sed -n '/^tree_digest() {/,/^}/p; /^stage_record() {/,/^}/p' deploy/build-goldens.sh)"
    echo "$1" > "$W/dg/x.size"; echo "$2" > "$W/dg/x.kind"
    stage_record x "$W/dg/tree" 2>&1 | sed -n 's/.*"content_sha256":"\([0-9a-f]\{64\}\)".*/\1/p'
)
d64=$(digest 64M blank); d1g=$(digest 1G blank)
[ -n "$d64" ] && [ "$d64" = "$(digest 64M blank)" ] && [ "$d64" != "$d1g" ] || fail "a blank's digest does not follow its size"
[ "$(digest 64M ro)" = "$(digest 1G ro)" ] || fail "a filled image's digest changed with its size"
echo "   [ok] a blank's digest follows its size"

# A guest of this VM's own kernel: a build job has no root here, so no mount.
K="/lib/modules/$(uname -r)/vmlinuz"
for t in qemu-system-x86_64 busybox cpio mkfs.ext4 resize2fs e2fsck; do command -v "$t" > /dev/null || fail "no $t on the build VM"; done
[ -r "$K" ] || fail "no $K"
truncate -s 4G "$W/disk"
mkfs.ext4 -q -F -b 4096 -L stormlb-logs "$W/disk" 64M
I="$W/initrd"; mkdir -p "$I"/{bin,dev,proc,sys,m,mods}
cp -L "$(command -v busybox)" "$I/bin/busybox"
cp -L "$(command -v resize2fs)" "$I/bin/resize2fs"
for b in busybox resize2fs; do
    { ldd "$I/bin/$b" 2>/dev/null || true; } | { grep -o '/[^ ]*' || true; } | while read -r l; do
        mkdir -p "$I$(dirname "$l")"; cp -L "$l" "$I$l"; done
done
n=10
for m in virtio_pci virtio_blk; do
    for ko in $(/usr/sbin/modprobe --show-depends "$m" 2>/dev/null | awk '$1=="insmod"{print $2}'); do
        d="$I/mods/$n-$(basename "${ko%.xz}")"; n=$((n + 1))
        case "$ko" in *.xz) xz -dc "$ko" > "$d" ;; *) cp "$ko" "$d" ;; esac
    done
done
cat > "$I/init" << 'INIT'
#!/bin/busybox sh
/bin/busybox --install -s /bin
export PATH=/bin
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev
for m in /mods/*.ko; do insmod "$m" 2>/dev/null; done
for i in 1 2 3 4 5 6 7 8 9 10; do [ -b /dev/vda ] && break; sleep 1; done
say() { echo "GROW $*"; }
mount -t ext4 /dev/vda /m || { say FAIL mount; poweroff -f; }
dd if=/dev/urandom of=/m/old.log bs=1M count=44 2>/dev/null; sync
a=$(sha256sum < /m/old.log)
set -- $(df -k /m | tail -1); say used "${5%\%}"
resize2fs /dev/vda 1G || say FAIL resize
set -- $(df -k /m | tail -1); say size "$(($2 / 1024))"
dd if=/dev/zero of=/m/new.log bs=1M count=200 2>/dev/null || say FAIL no room after the grow
sync; echo 3 > /proc/sys/vm/drop_caches
[ "$(sha256sum < /m/old.log)" = "$a" ] && say same || say FAIL old.log changed
# On to a service data volume's max (#1049), still mounted.
resize2fs /dev/vda || say FAIL resize to 4G
set -- $(df -k /m | tail -1); say data "$(($2 / 1024))"
umount /m && say done
poweroff -f
INIT
chmod +x "$I/init"
(cd "$I" && find . | cpio -o -H newc --quiet) > "$W/initrd.img"
accel=tcg; [ -w /dev/kvm ] && accel=kvm
timeout 300 qemu-system-x86_64 -accel "$accel" -m 1024 -nographic -no-reboot -nic none \
    -kernel "$K" -initrd "$W/initrd.img" -append "console=ttyS0 panic=-1 quiet" \
    -drive "file=$W/disk,format=raw,if=none,id=d" -device virtio-blk-pci,drive=d < /dev/null > "$W/console" 2>&1 || true
tr -d '\r' < "$W/console" | grep -o 'GROW .*' > "$W/grow" || true
get() { awk -v k="$1" '$2 == k {print $3}' "$W/grow"; }
if grep -q FAIL "$W/grow" || ! [[ "$(get used) $(get size)" =~ ^[0-9]+\ [0-9]+$ ]] || ! grep -qx 'GROW same' "$W/grow" || ! grep -qx 'GROW done' "$W/grow"; then
    tail -40 "$W/console" >&2; fail "the grow in the guest"
fi
used=$(get used); size=$(get size)
[ "$used" -ge 80 ] || fail "only $used % used before the grow"
[ "$size" -ge 900 ] || fail "$size MiB after the grow"
[[ "$(get data)" =~ ^[0-9]+$ ]] && [ "$(get data)" -ge 3800 ] || fail "'$(get data)' MiB after the grow to 4 GiB"
e2fsck -fn "$W/disk" > "$W/fsck" 2>&1 || { cat "$W/fsck" >&2; fail "e2fsck after the grow"; }
echo "   [ok] 64 MiB ext4, $used % used and mounted, grown to $size and then $(get data) MiB on $(uname -r); files and fsck clean"
echo "PASS: log-volumes"
