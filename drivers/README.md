# Driver layers: build-time RPM extraction pipeline (issue #8)

RPM is a **build-time format only**. Nodes never see rpm/dnf; they receive
finished rspacefs driver layers composed into the image. No DKMS, no
toolchains on nodes — ever (README rule 1).

## Pipeline (runs in the driver devkit container, per target kernel)

1. **Install**: `dnf install` the pinned kernel + `kernel-modules-*` +
   vendor kmod/firmware RPMs into a rootfs at the target kver
   (`containers/driver-devkit/`, Alma/UBI base).
2. **Resolve**: `depmod` + `weak-modules` against the target kver — this is
   where the kABI contract is exercised; a vendor kmod that doesn't resolve
   fails the build, not the boot.
3. **Sign**: MOK-sign every `.ko` (secure boot + kernel lockdown). Signing
   keys live in platform-release signing infra; CI uses an ephemeral dev key.
4. **Extract**: `/lib/modules/<kver>` + `/lib/firmware` out of the rootfs.
5. **Emit**: pack as an rspacefs driver layer (content-addressed, verity
   manifest) named `driver/<name>`. Its consumer, `stormcos-compose`, was retired
   (#42); a driver layer now has to become a member of the image spec
   (`deploy/image.toml`, built by `stormblock image build`), which is not built yet.

Source-only drivers (no vendor RPM) build their `.ko` in the same container
(our driver-toolkit equivalent) in CI and join the layer at step 3.

## Layer definitions

One TOML per layer in this directory (nothing consumes them since
`stormcos-compose` was retired in #42):

- `net-core` — Mellanox/Broadcom NIC, common NIC firmware
- `storage-hba` — HBA/RAID (megaraid, mpt3sas, smartpqi), NVMe vendor extras
- `nvidia` — NVIDIA precompiled-for-RHEL kmod + firmware (GPU pools only)

## CI gate

On any kernel bump: rebuild every driver layer against the new kver; a vendor
kmod that fails weak-modules resolution **fails the release**. This is the
early-warning system that makes the Rocky-pin / Stream-track kernel strategy
(kernel/README.md) safe.
