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

# Container runtime. RHCOS ships CRI-O in the OS image itself (not as a
# day-2 add-on), and an immutable node has no package manager to add it later —
# so it is baked into the base, same shape.
#
# Rocky 10 carries crun/conmon/container-selinux but NOT cri-o or cri-tools;
# those come from the Kubernetes-hosted repos. v1.32 is the current published
# CRI-O stable stream (1.33+ are not up) and matches our kubelet's v1.32 line.
CRIO_VER="${CRIO_VER:-v1.32}"
K8S_VER="${K8S_VER:-v1.32}"
CRIO_REPO="https://pkgs.k8s.io/addons:/cri-o:/stable:/${CRIO_VER}/rpm"
K8S_REPO="https://pkgs.k8s.io/core:/stable:/${K8S_VER}/rpm"

command -v dnf >/dev/null || { echo "ERROR: dnf required (run on a Linux host)"; exit 1; }

echo "Building base rootfs into $BASE (Rocky $RELEASEVER + systemd)..."
rm -rf "$BASE"; mkdir -p "$BASE"

dnf -y --installroot="$(realpath "$BASE")" --releasever="$RELEASEVER" --forcearch=x86_64 \
    --repofrompath="baseos,$RB/BaseOS/x86_64/os/" \
    --repofrompath="appstream,$RB/AppStream/x86_64/os/" \
    --repofrompath="crio,$CRIO_REPO/" \
    --repofrompath="k8s,$K8S_REPO/" \
    --setopt=baseos.gpgkey="$GPG" --setopt=appstream.gpgkey="$GPG" \
    --setopt=crio.gpgkey="$CRIO_REPO/repodata/repomd.xml.key" \
    --setopt=k8s.gpgkey="$K8S_REPO/repodata/repomd.xml.key" \
    --setopt=install_weak_deps=False --nodocs --setopt=reposdir=/dev/null \
    install \
        rocky-release systemd systemd-udev NetworkManager \
        openssh-server sudo passwd shadow-utils \
        util-linux iproute e2fsprogs xfsprogs cloud-utils-growpart \
        cloud-init \
        cri-o cri-tools crun conmon container-selinux

# SELinux: ENFORCING (RHCOS shape).
#
# This only works because the compose step relabels the rootfs with setfiles
# against the image's own file_contexts before sealing the erofs (#14). The base
# is built via `dnf --installroot=<layers>/base`, so without that relabel every
# file carries the BUILD HOST's label for /root/... (admin_home_t), PID 1 never
# leaves kernel_t, and enforcing bricks the boot.
#
# Known remaining denial: the ublk queue thread (kernel_t) issuing io_uring cmd
# on /dev/ublkc* — our root device. Upstream policy predates ublk, so it needs a
# policy module; tracked in #14.
#
# Set it explicitly rather than trusting the package default, so the mode is a
# property of our image and not of whatever selinux-policy happens to ship.
mkdir -p "$BASE/etc/selinux"
if [ -f "$BASE/etc/selinux/config" ]; then
    sed -i 's/^SELINUX=.*/SELINUX=enforcing/' "$BASE/etc/selinux/config"
else
    printf 'SELINUX=enforcing\nSELINUXTYPE=targeted\n' > "$BASE/etc/selinux/config"
fi
echo "SELinux: $(grep -E '^SELINUX=' "$BASE/etc/selinux/config") (labels applied at compose; #14)"

# stormcos policy module: allow the ublk ROOT DEVICE to work under enforcing.
#
# The ublk queue threads are genuine KERNEL threads (kernel_t) and issue
# io_uring commands against the ublk control device /dev/ublkc*, which the
# initramfs creates before any policy loads, so it carries the generic device_t
# label. Upstream selinux-policy predates ublk and has no rule for this: without
# the module, enforcing denies it, root I/O fails EACCES, and the node hangs
# with no readable root.
#
# Installed into the IMAGE's policy store (semodule -p), which recompiles the
# image's policy binary — the module must be in the policy at build time
# because the denial happens the instant systemd loads it, long before anything
# could install a module at runtime.
if command -v checkmodule >/dev/null && command -v semodule >/dev/null; then
    echo "Installing SELinux policy module stormcos_ublk ..."
    POLDIR="$(mktemp -d)"
    cat > "$POLDIR/stormcos_ublk.te" <<'POLICY'
module stormcos_ublk 1.0;

require {
    type kernel_t;
    type device_t;
    class io_uring { cmd };
}

# ublk queue threads (kernel_t) -> ublk control device (device_t).
allow kernel_t device_t:io_uring cmd;
POLICY
    checkmodule -M -m -o "$POLDIR/stormcos_ublk.mod" "$POLDIR/stormcos_ublk.te"
    semodule_package -o "$POLDIR/stormcos_ublk.pp" -m "$POLDIR/stormcos_ublk.mod"
    semodule -p "$BASE" -i "$POLDIR/stormcos_ublk.pp"
    rm -rf "$POLDIR"
    echo "  stormcos_ublk installed into the image policy"
else
    echo "  WARNING: checkmodule/semodule missing (policycoreutils, checkpolicy)" >&2
    echo "  WARNING: without stormcos_ublk the node will NOT boot under enforcing (#14)" >&2
fi

# Relabel the writable volumes on boot.
#
# /var and /var/lib/containers are fresh xfs made by x-systemd.makefs, and a
# freshly-formatted filesystem carries NO SELinux labels — it comes up
# unlabeled_t. Under enforcing that means init_t cannot even create a directory
# there, which breaks anything that needs a mount point or state under /var:
#
#   systemd[1]: Failed to create mount point '/var/lib/stormcos/image-store',
#               ignoring: Permission denied
#   avc: denied { add_name } scontext=init_t tcontext=unlabeled_t name="lib"
#
# The read-only root is labelled at build time (mkfs.erofs --file-contexts),
# but these volumes only exist at runtime, so they must be relabelled on the
# node. Ordered before the mounts that live underneath /var so their mount
# points can actually be created. Cheap once labelled.
cat > "$BASE/usr/lib/systemd/system/stormcos-relabel-var.service" <<'UNIT'
[Unit]
Description=Relabel writable filesystems for SELinux
DefaultDependencies=no
ConditionSecurity=selinux
After=var.mount var-lib-containers.mount
# BEFORE everything that writes to a writable filesystem under enforcing:
#  - the mounts under /var (their mount points can't be created on unlabeled /var)
#  - NetworkManager/resolved: /etc is the tmpfs overlay upper and comes up
#    tmpfs_t, so without relabeling NetworkManager cannot write /etc/resolv.conf
#    (avc denied create ... NetworkManager_t -> tmpfs_t) and DNS is dead.
#  - sshd: authorized_keys under a tmpfs_t /home would be unreadable too.
Before=local-fs.target var-lib-stormcos-image\x2dstore.mount \
       NetworkManager.service systemd-resolved.service sshd.service
RequiresMountsFor=/var

[Service]
Type=oneshot
RemainAfterExit=yes
# Create the image-store mount point ourselves: systemd would, but only if /var
# is already labelled — which is what this unit is here to fix.
ExecStartPre=/usr/bin/mkdir -p /var/lib/stormcos/image-store
# The read-only erofs root is labelled at build time (mkfs.erofs
# --file-contexts), but the OVERLAY tmpfs upper and the runtime volumes are not.
# Relabel every writable tree: /etc + /run (overlay upper) and /var + /home
# (their own or copied-up). Once /etc is etc_t, new files in it (resolv.conf)
# transition to their correct types instead of tmpfs_t.
ExecStart=/usr/sbin/restorecon -R /etc /run /var /home
# A relabel failure must not wedge the boot; the AVCs will say why.
SuccessExitStatus=0 1

[Install]
WantedBy=local-fs.target
UNIT
mkdir -p "$BASE/etc/systemd/system/local-fs.target.wants"
ln -sf /usr/lib/systemd/system/stormcos-relabel-var.service \
    "$BASE/etc/systemd/system/local-fs.target.wants/stormcos-relabel-var.service"

# CRI-O: enable it, and give it the base CNI plugins. With CRI-O the *runtime*
# invokes CNI from /etc/cni/net.d using binaries in /opt/cni/bin — the kubelet
# does not. Cilium drops 05-cilium.conflist there and supplies its own cilium-cni
# binary, but it still chains to the standard `loopback` plugin, so the base set
# has to be present or every pod sandbox fails to network.
#
# These are NOT in the Rocky repos (containernetworking-plugins is absent), so
# take the upstream release tarball.
CNI_PLUGINS_VER="${CNI_PLUGINS_VER:-v1.6.2}"
echo "Installing CNI base plugins $CNI_PLUGINS_VER into /opt/cni/bin ..."
mkdir -p "$BASE/opt/cni/bin"
CNI_TGZ="cni-plugins-linux-amd64-${CNI_PLUGINS_VER}.tgz"
if curl -fsSL -o "/tmp/$CNI_TGZ" \
    "https://github.com/containernetworking/plugins/releases/download/${CNI_PLUGINS_VER}/${CNI_TGZ}"; then
    tar -xzf "/tmp/$CNI_TGZ" -C "$BASE/opt/cni/bin"
    rm -f "/tmp/$CNI_TGZ"
    echo "  CNI plugins: $(ls "$BASE/opt/cni/bin" | tr '\n' ' ')"
else
    echo "  WARNING: could not fetch CNI plugins — pod networking will fail" >&2
fi

# Image store → CRI-O (stormcos#18). The preloaded store is a containers-storage
# overlay store, mounted read-only at /var/lib/stormcos/image-store (the System
# crate). Point containers-storage at it as an ADDITIONAL, read-only image store:
# CRI-O then finds the preloaded images there and never pulls — the whole point
# of zeroboot. additionalimagestores is a LIST, so more crates (Integrator /
# Customer / Updates, stormcos#20) are added here as extra entries later.
mkdir -p "$BASE/etc/containers"
cat > "$BASE/etc/containers/storage.conf" <<'STORAGE'
[storage]
driver = "overlay"
runroot = "/run/containers/storage"
graphroot = "/var/lib/containers/storage"

[storage.options]
# Read-only crates, searched in order. The writable graphroot above stacks on
# top for any image pulled at runtime.
additionalimagestores = [
  "/var/lib/stormcos/image-store",
]
STORAGE

# CRI-O sandbox (pause) image: use the LOCAL preloaded copy, never pull
# registry.k8s.io/pause at boot. Matches imagestore::local_ref, which stores the
# recipe's `registry.k8s.io/pause:3.10` as `localhost/pause:3.10`. A booted node
# must not reach an external registry (OpenShift-shape: images are embedded).
mkdir -p "$BASE/etc/crio/crio.conf.d"
cat > "$BASE/etc/crio/crio.conf.d/10-stormcos.conf" <<'CRIO'
[crio.image]
pause_image = "localhost/pause:3.10"
CRIO

# CRI-O runs as a systemd unit; enable explicitly (package presets don't apply
# under --installroot). The kubelet dials /run/crio/crio.sock at startup.
chroot "$BASE" systemctl enable crio.service 2>/dev/null || \
    ln -sf /usr/lib/systemd/system/crio.service \
        "$BASE/etc/systemd/system/multi-user.target.wants/crio.service" 2>/dev/null || true

# PID1 is systemd; kubelet/Cilium/stormblock are edition-layer components.
chroot "$BASE" systemctl set-default multi-user.target 2>/dev/null || \
    ln -sf /usr/lib/systemd/system/multi-user.target "$BASE/etc/systemd/system/default.target"

# Zeroboot writable storage: /var and /var/lib/containers are stormblock THIN
# volumes inside the slab (not disk partitions), exported as ublk devices at
# boot. The initramfs appends their fstab entries at boot (it knows the exact
# ublk index) with x-systemd.makefs (format xfs first boot) + x-systemd.growfs
# (grow after auto-expand). Each thin volume grows its backing independently, so
# container storage and /var expand without the last-partition-only limit of
# growpart. We only pre-create the mount point here.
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

# Default login: a 'storm' user with sudo (datacenter product — no direct root
# login, like RHCOS's 'core'). root is reachable only via `sudo -i`. wheel gets
# sudo; cloud-init provisions storm's SSH keys as the default user on first boot.
# Full path: chroot's default PATH excludes /usr/sbin, so bare `useradd` is
# not found (exit 127) and storm silently never gets created.
chroot "$BASE" /usr/sbin/useradd -m -G wheel -s /bin/bash storm 2>/dev/null || \
    echo "  (storm user may already exist)"
mkdir -p "$BASE/etc/sudoers.d"
printf '%%wheel ALL=(ALL) ALL\n' > "$BASE/etc/sudoers.d/10-wheel"
chmod 0440 "$BASE/etc/sudoers.d/10-wheel"
printf 'system_info:\n  default_user:\n    name: storm\n    groups: [wheel]\n    sudo: ["ALL=(ALL) ALL"]\n    shell: /bin/bash\n' \
    > "$BASE/etc/cloud/cloud.cfg.d/91-stormcos-user.cfg"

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

# QE access key — baked into EVERY image so QA (and operators) can always reach
# a booted node over SSH as `storm` with passwordless sudo to root. Source of
# truth is keys/qe.pub (committed); STORMCOS_DEBUG_SSH_KEYS overrides it for a
# build, STORMCOS_NO_QE_KEY=1 bakes no key (hardened/production). PermitRootLogin
# stays no — you come in as storm and sudo. See keys/README.md.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QE_KEY_FILE="$(dirname "$SCRIPT_DIR")/keys/qe.pub"
QE_KEYS="${STORMCOS_DEBUG_SSH_KEYS:-}"
if [ -z "$QE_KEYS" ] && [ -f "$QE_KEY_FILE" ]; then QE_KEYS="$(cat "$QE_KEY_FILE")"; fi
if [ -z "${STORMCOS_NO_QE_KEY:-}" ] && [ -n "$QE_KEYS" ]; then
    echo "QE access: baking storm authorized_keys ($(printf '%s\n' "$QE_KEYS" | grep -c .) key(s)) + passwordless sudo"
    mkdir -p "$BASE/home/storm/.ssh"; chmod 700 "$BASE/home/storm/.ssh"
    printf '%s\n' "$QE_KEYS" > "$BASE/home/storm/.ssh/authorized_keys"
    chmod 600 "$BASE/home/storm/.ssh/authorized_keys"
    chroot "$BASE" chown -R storm:storm /home/storm/.ssh 2>/dev/null || true
    printf 'storm ALL=(ALL) NOPASSWD: ALL\n' > "$BASE/etc/sudoers.d/20-storm-qe"
    chmod 0440 "$BASE/etc/sudoers.d/20-storm-qe"
    mkdir -p "$BASE/etc/ssh/sshd_config.d"
    printf 'PermitRootLogin no\n' > "$BASE/etc/ssh/sshd_config.d/10-stormcos-qe.conf"
fi

# DEBUG builds (STORMCOS_DEBUG=1): additionally, serial autologin as storm and an
# empty storm password, so there is a console way in even before SSH. NEVER set
# for production images.
if [ -n "${STORMCOS_DEBUG:-}" ]; then
    echo "STORMCOS_DEBUG: adding serial autologin + empty password for storm"
    # Autologin must edit the unit itself — a serial-getty@ttyS0.service.d
    # drop-in silently did not apply under this generator/overlay setup.
    sed -i "s#^ExecStart=-/sbin/agetty #ExecStart=-/sbin/agetty --autologin storm #" \
        "$BASE/usr/lib/systemd/system/serial-getty@.service"
    # Empty storm password (pam_unix nullok) — console login with just Enter.
    python3 - "$BASE/etc/shadow" <<'PY'
import sys
p=sys.argv[1]; ls=open(p).read().splitlines()
for i,l in enumerate(ls):
    f=l.split(":")
    if f and f[0]=="storm": f[1]=""; ls[i]=":".join(f)
open(p,"w").write("\n".join(ls)+"\n")
PY
fi

echo "Done: $(du -sh "$BASE" | cut -f1)  (init -> $(readlink "$BASE/sbin/init" 2>/dev/null || echo '?'))"
echo "Next: stormcos-compose edition kubernetes --layers-dir $LAYERS_DIR"
