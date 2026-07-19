#!/bin/bash
# build-base-rootfs.sh — assemble the stormcos base layer directly with
# dnf --installroot (the OS-image-native way, like RHCOS/rpm-ostree assembly —
# no container engine). Run on a Linux host with dnf.
#
# Produces layers/base: a Rocky 10 minimal rootfs with systemd PID1
# (OpenShift/RHCOS model, decision 2026-07-18) on the pinned RHEL10-kABI
# lineage (kernel/README.md). The pinned kernel /lib/modules is copied in so
# modprobe works at runtime. The edition composer then flattens layers/base
# (+ driver + edition layers) into the erofs root.
#
# Usage: ./scripts/build-base-rootfs.sh [layers-dir] [kernel-modules-dir]
#   layers-dir          default: ./layers        (base lands in <layers-dir>/base)
#   kernel-modules-dir  optional: a /lib/modules/<kver> dir to copy in

set -euo pipefail

LAYERS_DIR="${1:-layers}"
KMOD_DIR="${2:-}"
BASE="$LAYERS_DIR/base"
RELEASEVER=10
RB="https://dl.rockylinux.org/pub/rocky/${RELEASEVER}"
GPG="$RB/RPM-GPG-KEY-Rocky-${RELEASEVER}"

command -v dnf >/dev/null || { echo "ERROR: dnf required (run on a Linux host)"; exit 1; }

echo "Building base rootfs into $BASE (Rocky $RELEASEVER + systemd)..."
rm -rf "$BASE"; mkdir -p "$BASE"

dnf -y --installroot="$(realpath "$BASE")" --releasever="$RELEASEVER" --forcearch=x86_64 \
    --repofrompath="baseos,$RB/BaseOS/x86_64/os/" \
    --repofrompath="appstream,$RB/AppStream/x86_64/os/" \
    --setopt=baseos.gpgkey="$GPG" --setopt=appstream.gpgkey="$GPG" \
    --setopt=install_weak_deps=False --nodocs --setopt=reposdir=/dev/null \
    install \
        rocky-release systemd systemd-udev NetworkManager \
        openssh-server sudo passwd \
        util-linux iproute e2fsprogs

# PID1 is systemd; kubelet/CRI-O/Cilium/stormblock are edition-layer components.
chroot "$BASE" systemctl set-default multi-user.target 2>/dev/null || \
    ln -sf /usr/lib/systemd/system/multi-user.target "$BASE/etc/systemd/system/default.target"

if [ -n "$KMOD_DIR" ] && [ -d "$KMOD_DIR" ]; then
    echo "Copying kernel modules from $KMOD_DIR ..."
    mkdir -p "$BASE/lib/modules"
    cp -a "$KMOD_DIR" "$BASE/lib/modules/"
fi

echo "Done: $(du -sh "$BASE" | cut -f1)  (init -> $(readlink "$BASE/sbin/init" 2>/dev/null || echo '?'))"
echo "Next: stormcos-compose edition kubernetes --layers-dir $LAYERS_DIR"
