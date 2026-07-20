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
        util-linux iproute e2fsprogs xfsprogs cloud-utils-growpart \
        cloud-init

# PID1 is systemd; kubelet/CRI-O/Cilium/stormblock are edition-layer components.
chroot "$BASE" systemctl set-default multi-user.target 2>/dev/null || \
    ln -sf /usr/lib/systemd/system/multi-user.target "$BASE/etc/systemd/system/default.target"

# Zeroboot writable storage: the boot image carries separate xfs partitions for
# /var and /var/lib/containers (PARTLABEL var/containers). x-systemd.makefs
# formats them xfs on first boot; they mount over the read-only erofs root's
# overlay so container + node state is persistent (not the ephemeral tmpfs
# upper). cloud-utils-growpart + xfsprogs also enable auto-expand on pressure.
cat >> "$BASE/etc/fstab" <<'FSTAB'
# stormcos writable storage (boot image partitions; xfs; makefs on first boot)
PARTLABEL=var         /var                xfs  defaults,x-systemd.makefs,nofail  0 0
PARTLABEL=containers  /var/lib/containers xfs  defaults,x-systemd.makefs,nofail  0 0
FSTAB
mkdir -p "$BASE/var/lib/containers"

# cloud-init = first-boot config (SSH keys, users, network). CloudID is
# EC2-compatible metadata, so this is the mechanism that consumes it; the
# NoCloud datasource also reads Proxmox's config drive for the test loop.
# Enable the units explicitly — package presets don't apply under --installroot.
for u in cloud-init-local cloud-init cloud-config cloud-final sshd; do
    chroot "$BASE" systemctl enable "$u.service" 2>/dev/null || \
        ln -sf "/usr/lib/systemd/system/$u.service" \
            "$BASE/etc/systemd/system/multi-user.target.wants/$u.service" 2>/dev/null || true
done
# Restrict datasources to the ones we actually use (faster, deterministic boot).
mkdir -p "$BASE/etc/cloud/cloud.cfg.d"
printf 'datasource_list: [ NoCloud, ConfigDrive, Ec2, None ]\n' \
    > "$BASE/etc/cloud/cloud.cfg.d/90-stormcos-datasources.cfg"

if [ -n "$KMOD_DIR" ] && [ -d "$KMOD_DIR" ]; then
    echo "Copying kernel modules from $KMOD_DIR ..."
    mkdir -p "$BASE/lib/modules"
    cp -a "$KMOD_DIR" "$BASE/lib/modules/"
    # CRITICAL: without modules.dep, udev/modprobe can't load ANY module by
    # alias — virtio_net never loads and the node has no network. The RPM's
    # depmod output doesn't survive the extract, so regenerate it here.
    KVER="$(basename "$KMOD_DIR")"
    depmod -b "$BASE" "$KVER"
fi

# DEBUG builds (STORMCOS_DEBUG=1): serial root autologin, SSH keys, and an
# empty root password, so there is always a way in even before cloud-init.
# NEVER set for production images.
if [ -n "${STORMCOS_DEBUG:-}" ]; then
    echo "STORMCOS_DEBUG: adding serial autologin + SSH keys + open root"
    # Autologin must edit the unit itself — a serial-getty@ttyS0.service.d
    # drop-in silently did not apply under this generator/overlay setup.
    sed -i "s#^ExecStart=-/sbin/agetty #ExecStart=-/sbin/agetty --autologin root #" \
        "$BASE/usr/lib/systemd/system/serial-getty@.service"
    # Empty root password (pam_unix nullok) — console login with just Enter.
    python3 - "$BASE/etc/shadow" <<'PY'
import sys
p=sys.argv[1]; ls=open(p).read().splitlines()
for i,l in enumerate(ls):
    f=l.split(":")
    if f and f[0]=="root": f[1]=""; ls[i]=":".join(f)
open(p,"w").write("\n".join(ls)+"\n")
PY
    # SSH authorized_keys from $STORMCOS_DEBUG_SSH_KEYS (newline-separated).
    if [ -n "${STORMCOS_DEBUG_SSH_KEYS:-}" ]; then
        mkdir -p "$BASE/root/.ssh"; chmod 700 "$BASE/root/.ssh"
        printf '%s\n' "$STORMCOS_DEBUG_SSH_KEYS" > "$BASE/root/.ssh/authorized_keys"
        chmod 600 "$BASE/root/.ssh/authorized_keys"
        mkdir -p "$BASE/etc/ssh/sshd_config.d"
        printf 'PermitRootLogin prohibit-password\n' \
            > "$BASE/etc/ssh/sshd_config.d/10-stormcos-debug.conf"
    fi
fi

echo "Done: $(du -sh "$BASE" | cut -f1)  (init -> $(readlink "$BASE/sbin/init" 2>/dev/null || echo '?'))"
echo "Next: stormcos-compose edition kubernetes --layers-dir $LAYERS_DIR"
