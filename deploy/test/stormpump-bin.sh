#!/usr/bin/env bash
# The stormpump root takes its programs from the stormpump-bin golden (#1667).
#
#   sc-build deploy/test/stormpump-bin.sh
#
#   1. lay_stormpump_bin, out of the recipe, refuses a bad tree;
#   2. the root staged with no stormpump-bin mounted (stormpump's own recipe
#      makes it) and the one staged from that tree mounted at $STAGE_IN, with no
#      stormpump source at all, are the same root;
#   3. that root boots in KVM: its /sbin/init is PID 1, reads the shipped boot.d
#      and starts a host task.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
if [ -z "${STAGE_BUILD_NS:-}" ]; then
    exec unshare --map-root-user --map-auto --mount -- env STAGE_BUILD_NS=1 bash "$here/stormpump-bin.sh" "$@"
fi
W=$(mktemp -d "$HOME/stormpump-bin.XXXXXX"); trap 'rm -rf "${W:?}"' EXIT
fail() { echo "FAIL: stormpump-bin: $*" >&2; exit 1; }

# 1.
eval "$(sed -n '/^lay_stormpump_bin() {/,/^}$/p' "$here/../build-goldens.sh")"
good() {   # a small tree of the golden's shape, fresh, with ext4's lost+found
    rm -rf "$W/t" "$W/m"; mkdir -p "$W/t"/{sbin,usr/sbin,usr/lib/stormport/usr/bin,lost+found} "$W/m/usr/bin"
    echo init > "$W/t/sbin/init"; echo port > "$W/t/usr/lib/stormport/usr/bin/stormport"; chmod 755 "$W/t/sbin/init"
    ln -s init "$W/t/sbin/modprobe"; ln -s ../../sbin/init "$W/t/usr/sbin/modprobe"; echo keep > "$W/m/usr/bin/keep"
    (cd "$W/t" && sha256sum sbin/init usr/lib/stormport/usr/bin/stormport > SHA256SUMS)
}
good; lay_stormpump_bin "$W/t" "$W/m" || fail "a good tree was refused"
[ "$(cd "$W/m" && find . ! -type d | LC_ALL=C sort | tr '\n' ' ')" = "./sbin/init ./sbin/modprobe ./usr/bin/keep ./usr/lib/stormport/usr/bin/stormport ./usr/sbin/modprobe " ] || fail "a good tree was not laid as it is"
refused() { ! lay_stormpump_bin "$W/t" "$W/m" 2> "$W/err" && grep -q "$2" "$W/err" || fail "$1: not refused as '$2': $(cat "$W/err")"; }
good; echo x >> "$W/t/sbin/init";              refused "a changed file" 'does not match'
good; echo x > "$W/t/sbin/extra";              refused "a file SHA256SUMS does not list" 'not the ones'
good; mkdir "$W/t/lib64";                      refused "a directory the recipe does not place" 'at its top'
good; rm "$W/t/usr/sbin/modprobe";             refused "no modprobe link" 'no usr/sbin/modprobe'
good; rm "$W/t/SHA256SUMS";                    refused "no SHA256SUMS" 'no SHA256SUMS'
echo "   [ok] a changed, unlisted, unexpected or missing file is refused; lost+found is not"

# 2.
# In this namespace: a second one cannot map the subuids.
stage() { env "$@" ONLY=stormpump "$here/stage-build.sh"; }
stage STORMPUMP_KEEP="$W/a" > "$W/a.log" 2>&1 || { tail -60 "$W/a.log" >&2; fail "the stage with no stormpump-bin mounted"; }
grep -q "made by stormpump's own recipe" "$W/a.log" || fail "the first stage did not say it made stormpump-bin itself"
[ -x "$W/a/stormpump-bin/sbin/init" ] || fail "the first stage left no stormpump-bin"
mkdir -p "$W/in"; mv "$W/a/stormpump-bin" "$W/in/"
stage STAGE_IN="$W/in" STORMPUMP_KEEP="$W/b" > "$W/b.log" 2>&1 || { tail -60 "$W/b.log" >&2; fail "the stage from a mounted stormpump-bin"; }
grep -q 'its programs from $STAGE_IN/stormpump-bin' "$W/b.log" || fail "the second stage did not take the mounted stormpump-bin"
grep -Eq '^ +stormpump +- +not needed by ONLY' "$W/b.log" || fail "the second stage still wanted stormpump's source"
grep -h '   stormpump: init, stormport' "$W/b.log"
tree() { (cd "$1" && find . ! -path ./etc/stormcos/build-manifest.tsv \( -type f -printf '%P %m ' -exec sh -c 'sha256sum < "$1"' sh {} \; -o -printf '%P %m %y %l\n' \) | LC_ALL=C sort); }
tree "$W/a/root" > "$W/a.tree"; tree "$W/b/root" > "$W/b.tree"
diff "$W/a.tree" "$W/b.tree" > "$W/diff" || { head -40 "$W/diff" >&2; fail "the two roots differ"; }
echo "   [ok] $(wc -l < "$W/b.tree") paths, the same root both ways; only build-manifest.tsv says where the programs came from:"
diff "$W/a/root/etc/stormcos/build-manifest.tsv" "$W/b/root/etc/stormcos/build-manifest.tsv" | sed 's/^/        /' || true

# 3.
K="/lib/modules/$(uname -r)/vmlinuz"; [ -r "$K" ] || fail "no $K"
R="$W/b/root"
# The kernel opens /dev/console before init, and an initramfs has no nodes.
printf '%s\n' '#!/usr/bin/busybox sh' '/usr/bin/busybox mount -t devtmpfs dev /dev' 'exec /sbin/init < /dev/console > /dev/console 2>&1' > "$R/init"; chmod 755 "$R/init"
(cd "$R" && find . | cpio -o -H newc --quiet) > "$W/initrd.img"
accel=tcg; [ -w /dev/kvm ] && accel=kvm
timeout 90 qemu-system-x86_64 -accel "$accel" -m 2048 -nographic -no-reboot -nic none \
    -kernel "$K" -initrd "$W/initrd.img" -append "console=ttyS0 panic=-1 rdinit=/init" < /dev/null > "$W/console" 2>&1 || true
tr -d '\r' < "$W/console" > "$W/con"
for want in 'supervising [1-9][0-9]* static asset' 'stormpump: started '; do
    grep -aEq "$want" "$W/con" || { grep -a stormpump "$W/con" | head -60 >&2; tail -40 "$W/con" >&2; fail "the boot has no '$want'"; }
done
! grep -aq 'Attempted to kill init\|Failed to execute /init' "$W/con" || { tail -40 "$W/con" >&2; fail "PID 1 died"; }
grep -aoE 'supervising [0-9]+ static asset|stormpump: started .*' "$W/con" | head -6 | sed 's/^/   [ok] booted: /'
echo "PASS: stormpump-bin ($(uname -r), $accel)"
