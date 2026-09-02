# forge.g16.lo — the artifact host

**Status: planned, 2026-09-02.** Nothing below is built yet. This file is the
intention; `CHANGELOG.md` records what actually landed, and every "verified"
claim here has to be earned the same way the rest of the repo earns them.

## What it is

One VM on `pve.g8.lo` that owns everything a node or a build needs to *fetch*,
and owns no compiling. Three jobs, one box:

| Job | Service | Port |
|---|---|---|
| Serve the whole-disk golden a node netboots from | `stormblock-serve` | NVMe/TCP `:4420`, API `:9090` |
| The pallet/stack view of those goldens | `sbregistry` | `:5100` |
| Destination for crates, container images and CI artifacts | (to be chosen) | — |

**It does not build.** `dev.g8.lo` keeps every `cargo build`, and the
cross-project rule in `~/CLAUDE.md` is unchanged. What moves is the *output*:
forge exports its golden store, dev mounts it, and `stormblock image build
--out` writes into it directly. There is no build-then-copy step — the image
is written once, where it will be served from.

## Why it is not dev.g8.lo

Today `dev.g8.lo` is both. That is wrong in three ways at once:

1. **The wire.** Everything dev serves leaves through `vmbr0` on `lan0`, a
   2.5 GbE Realtek. A node pulling a 32 GB namespace over that is bounded at
   ~280 MB/s no matter what the storage does.
2. **The disk.** `/build/serve` lives on `impulse1` — an 8 TB ST8000DM004,
   spinning. A golden read cold comes off a platter.
3. **The blast radius.** A build that fills the SSD, or a `cargo` run that
   pins every core, degrades the thing nodes boot from. Serving should not
   share a failure domain with compiling.

forge fixes all three: its own NIC leg on the g16 fabric, goldens on NVMe, and
no compiler on the box at all.

## Shape

```
pve.g8.lo
  VM 2060  forge.g16.lo   8 cores · 24 GB (balloon floor 8 GB)
    net0     virtio → vmbr0            192.168.8.151/24     management
    hostpci0 ConnectX-5 VF (SR-IOV)    192.168.31.202/20    g16 data
    scsi0    services-lvm-thin   80 G  /                    SATA SSD
    scsi1    test-lvm-thin      800 G  /srv/goldens         NVMe
    scsi2    services-lvm-thin 1200 G  /srv/cache           SATA SSD
```

Fedora 43 Cloud, matching `dev.g8.lo`, so a binary built on dev runs on forge
without a libc argument.

### Storage, and why each disk is where it is

**Goldens on NVMe (`test-lvm-thin`, Crucial P3 Plus 2 TB).** This is the disk
that has to feed the wire on a cold read, before page cache exists. Its thin
pool has ~1.5 TB free; `production-lvm` (Samsung 990 EVO Plus) is the faster
device but has only 276 GB free, which is eight goldens.

> The pool is named `test-lvm-thin` and this is not test data. Renaming it is
> a separate job — flagged, not done.

**Caches on SATA (`services-lvm-thin`, 2× Samsung 870 QVO).** Crate mirrors,
container layers and CI artifacts are read warm and written once. ~1.8 TB free.

**RAM is the serving asset.** After the first node reads a golden it is in page
cache, and the second node reads it from memory. 24 GB is sized for that, with
a balloon floor of 8 GB because `pve` has only ~34 GB uncommitted.

## The 100G leg — read this before believing the number

The ConnectX-5 is real and the optic is seated, and **the link will not do
100 Gb/s on this machine.**

```
mlx5_core 0000:85:00.1: 31.504 Gb/s available PCIe bandwidth, limited by
8.0 GT/s PCIe x4 link at 0000:80:1d.0 (capable of 126.016 Gb/s ... x16)
```

The card is in a **PCIe 3.0 x4** slot. The ceiling is ~31.5 Gb/s — about
3.5 GB/s — and it is shared by both ports. That is still ~12× the 2.5 GbE path
everything uses today, and it is the number to design against. Moving the card
to an x16 slot is the only thing that changes it.

**And the link is currently down.**

```
mlx100g0  100G-SR4 MPO optic seated ("Cable plugged")
          autoneg off, forced 100000baseCR4/SR4
          Link detected: no — "No partner detected during force mode"
mlx100g1  no transceiver
```

`dsw1` (Dell S5148F-ON) is not reachable from `pve`, and its recorded port plan
assigns `1/1/49` to Rose, `1/1/50` to the 40G switch and `1/1/51` to the GB10 —
**no port is allocated to `pve`**. So the g16 leg is switch-side work that has
to happen whatever gets built in the VM:

- a QSFP28 port on `dsw1` assigned to forge, with a matching **SR4** optic
  (the pve side is MPO parallel optic, not DAC — a DAC on the switch end will
  not mate)
- that port placed on the g16 fabric, and a decision on whether g16 arrives
  **tagged or untagged** — the VF is configured untagged until this is known
- link settings agreed: pve is forcing 100G with autoneg off

Until then forge is reachable on `192.168.8.151` only, and it can already take
over serving over the 2.5 GbE path. It gets faster when the wire lands; nothing
about the design changes.

### Why SR-IOV and not passthrough

The PF stays on the host and the VM gets a VF, so the same wire can carry a
second consumer later without rebuilding forge. `sriov_totalvfs` is 8 and
`intel_iommu=on iommu=pt` is already on the host cmdline. The cost is that all
VFs share the same x4 slot budget — which, given the budget is 31.5 Gb/s and
one consumer is planned, costs nothing today.

## Build order

1. Enable and persist 8 VFs on `mlx100g0`; pin VF0's MAC; bind it to `vfio-pci`.
2. Create VM 2060 from the Fedora 43 cloud image, disks as above.
3. DNS: `forge.g16.lo` → `192.168.31.202` (+ PTR), `forge.g8.lo` → `192.168.8.151`.
4. Install `stormblock` + `sbregistry` from dev's pinned copies; units repointed
   from `/build/serve` to `/srv`.
5. Export `/srv/goldens` to dev; dev builds straight into it.
6. Cut over: stop the units on dev, start them on forge, update `docs/BOOT.md`.
7. **Blocked on the switch:** bring the g16 leg up and re-measure.

## Open

- **Crate and container destination.** "Destination for crates, containers etc"
  is agreed as a role; *what serves them* is not chosen. Candidates: a crates.io
  mirror/`sparse` cache, and either `sbregistry` growing an OCI distribution
  face or a separate registry alongside it.
- **The golden store export.** NFS is the obvious first cut and the wrong long
  term answer for a box that already speaks NVMe/TCP. Starting with NFS.
- **`test-lvm-thin` naming** — see above.
