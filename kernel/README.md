# Kernel: RHEL-kABI lineage (issue #10)

> **History (2026-07).** This was the plan before the pivot. Releases do not
> ship a Rocky kernel: they ship Fedora's signed kernel RPMs as kernel goldens
> (`modules`, `gpu`, `misc`), staged from `KERNEL=<n-v-r>` (e.g.
> `7.2.8-200.fc44`) by `deploy/build-goldens.sh`; see docs/goldens.md and
> docs/BOOT.md. The Rocky pin below is kept as the record of that evaluation.
>
> What the build checks today: the fetched kernel's own config against
> `deploy/kernel-requirements.txt` (ublk and io_uring, flowsdn's socket
> termination, pstore and kdump; `deploy/check-kernel-config.sh`, #266, #461),
> refused before its `modules` image is made. Its firmware is Fedora's signed
> linux-firmware packages for the kernel's release, extracted beside it and
> listed in `usr/lib/firmware/.fedora-packages.tsv`; a staged build never takes
> the build host's firmware (#465). `modules` is the core set; `gpu` and `misc`
> (wireless, bluetooth, sound and media) are optional images mounted at `/usr/lib/kernel-gpu`
> and `/usr/lib/kernel-wireless`, which a server release does not carry (#254).

stormcos ships a RHEL-kABI-compatible kernel from a rebuild project — the
stable-kABI contract is what lets vendor kmod RPMs built for RHEL (NVIDIA
precompiled, Mellanox/Broadcom NIC, HBA, DPU) load unmodified. We consume
vendor-published and rebuild-project packages only; no Red Hat-built binaries
are redistributed.

## Source selection (decision pending)

| Candidate | kABI fidelity | Update latency | Notes |
|---|---|---|---|
| **AlmaLinux** | kABI-tracking (post-2024 it targets ABI compatibility, not 1:1) | Fast — often first with z-streams and CVE picks | Also ships extra hardware enablement (`kernel-modules-extra` divergences) |
| **Rocky Linux** | 1:1 bug-for-bug RHEL rebuild | Slower — waits on Stream/RHEL srpm publication | Closest to "RHEL kABI exactly" |
| **CentOS Stream** | Leads RHEL — kABI not yet frozen for the next minor | Immediate | Good for early driver-layer CI, wrong for release pinning |

Working position: **pin releases on Rocky** (strict kABI = vendor kmod
guarantee), **track CentOS Stream in CI** to see kABI breaks before they reach
a release. Revisit once the driver-layer CI gate (issue #8) has data.

## Validated pin (2026-07-18)

Rocky 10 stock kernel **`6.12.0-211.34.1.el10_2.x86_64`** (BaseOS
`kernel-core` + `kernel-modules-core` + `kernel-modules`) validated against
the full requirement checklist — **every option is present with zero custom
config**, confirming the consume-as-is strategy holds for RHEL 10:

| Requirement | Setting | | Requirement | Setting |
|---|---|---|---|---|
| `BLK_DEV_UBLK` | `=m` | | `FUSE_FS` / `FUSE_PASSTHROUGH` | `=m` / **`=y`** |
| `IO_URING` | `=y` | | `OVERLAY_FS` | `=m` |
| `NVME_TCP` | `=m` | | `DEBUG_INFO_BTF` / `BPF_SYSCALL` | `=y` / `=y` |
| `EROFS_FS` / `SQUASHFS` | `=m` / `=m` | | `XDP_SOCKETS` | `=y` |
| `DM_VERITY` / `FS_VERITY` | `=m` / `=y` | | `KVM` / `VHOST` / `VHOST_VSOCK` | `=m` |
| `VSOCKETS` / `VIRTIO_BLK` | `=m` / `=m` | | `CHECKPOINT_RESTORE` / `USERFAULTFD` | `=y` / `=y` |
| `MODULE_SIG` | `=y` | | | |

`FUSE_PASSTHROUGH=y` matters specifically: rspacefs needs it (≥6.9) and 6.12
carries it. `vmlinuz` (16 MB) + `ublk_drv.ko.xz`, `erofs.ko.xz`,
`nvme-tcp.ko.xz`, `kvm.ko.xz` all present in the modules RPMs — the boot
kernel artifact + initramfs modules are covered. `MODULE_SIG=y` (not
`_FORCE`) matches the MOK-enrollment posture below.

Rocky publishes 6.12.0-211 z-streams (…16.1 → …34.1 as of this pin); track
the newest and re-run the checklist on each bump.

## Config requirements (review against the rebuild kernel's shipped config)

Must be enabled in the RHEL 10-era line we pin:

- KVM + vhost (compute role: Cloud Hypervisor / Firecracker)
- vsock (guest control channels)
- **ublk** (`BLK_DEV_UBLK`, needs `IO_URING_CMD`; 6.0+ — verify the rebuild
  line carries it; RHEL 10 kernels are 6.12-based, so present unless distro-disabled)
- nvme-tcp initiator (root-on-stormblock netboot)
- eBPF: JIT, BTF/CO-RE (`DEBUG_INFO_BTF`), XDP, cgroup programs (Cilium, stormnet)
- dm-verity + squashfs (immutable base)
- CRIU prerequisites (`CHECKPOINT_RESTORE`, userfaultfd, PROC_CHILDREN)
- Kernel lockdown + module signature enforcement (`MODULE_SIG_FORCE` stays
  off — vendor kmods carry vendor/MOK signatures, not our build key; lockdown
  requires *a* valid signature, satisfied via MOK enrollment)
- seccomp, userns, cgroup v2

We do **not** rebuild the kernel with a custom config in the normal path —
that would break the kABI guarantee's point. The rebuild project's binary
kernel package is consumed as-is by the driver-layer dev container and the
image composer; a config knob missing from the distro build is an upstream
conversation or a documented feature cut, not a fork.

## Runtime gotchas found booting a real node (2026-07-19)

Two things the stock RHEL10 kernel gets right in config but wrong at runtime
for our boot path — both bit us on the first real boot:

- **`kernel.io_uring_disabled=2`** — RHEL10/Rocky10 ship io_uring *fully
  disabled* as a hardening default even though `CONFIG_IO_URING=y`. ublk is an
  io_uring interface, so the root export fails with `EPERM`
  (`io_uring create failed: Operation not permitted`). The initramfs sets it to
  0 before starting stormblock; nodes need the same via `/etc/sysctl.d/` since
  the ublk server keeps running after `switch_root`.
- **Storage + fs drivers are modules, not builtin**: `SCSI_VIRTIO=m`,
  `BLK_DEV_SD=m`, `EROFS_FS=m`. An initramfs carrying only `ublk_drv` never
  sees the disk (and couldn't mount the erofs root anyway). Ship
  `virtio_scsi`, `sd_mod`, `erofs` and `ublk_drv` **decompressed** — busybox
  has no `xzcat`, so `.ko.xz` silently fails to load.

Also note the kernel prints `TECH PREVIEW: ublk may not be fully supported` on
RHEL10 — expected, not an error.

## Pinning

- One kernel version pinned per stormcos release (recorded in the release
  payload; `[kernel] version` in the edition TOML is a dev override only).
- Kernel bump ⇒ CI rebuilds **all** driver layers against the new kver and
  fails the release if any vendor kmod breaks kABI expectations (issue #8).

## flowsdn networking configuration check (2026-09-22)

A booted official Rocky Linux 10.0 GenericCloud x86-64 VM running
`6.12.0-55.14.1.el10_0.x86_64` provides all 73 symbols in the flowsdn kernel
requirements §2.6 fragment. In particular `NETKIT=y`, `NET_SCH_FQ=m`,
`TCP_CONG_BBR=m`, `NFT_TPROXY=m`, `NFT_SOCKET=m`, `INET_DIAG_DESTROY=y`
and `XFRM_STATISTICS=y`. `VETH=m` must be packaged in the node image; thirteen
other symbols are built in instead of modular. No custom kernel configuration
is needed for this checklist. This checks configuration, not module packaging
or physical NIC behavior, and does not replace the newer release pin above.
The [full configuration comparison](https://github.com/glennswest/flowsdn/blob/main/docs/validation/rocky-kernel-config-2026-09-22.md)
records the official image checksum and all 73 results.
