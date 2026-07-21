# Node storage layout

How a stormcos node's disk is carved up, and the **baseline size set** we ship.

The governing idea: **ship small, size once to a baseline, then leave the user
room.** A released boot image has to be downloadable, so it can't carry the
node's real capacity. But we also don't want the node to creep upward on its
own until the disk is gone — the operator should be able to grow or move things
deliberately. So sizing happens once, to a documented baseline, and stops.

## The three sizes

A volume has three distinct numbers, and conflating them is the usual source of
confusion:

| | what it is | example |
|---|---|---|
| **used** | bytes actually written | `/var` right after boot: a few MiB |
| **virtual** | what the filesystem believes it has | `/var`: 32 GiB |
| **physical** | what the pool has actually allocated | thin: grows on write |

Thin volumes overcommit: virtual can exceed physical, and physical is only
consumed on write. That's why `/var` can show 32 GiB free while the pool is
nearly full — see "Failure mode" below.

## Disk layout (200 GiB reference)

200 GiB is the reference size, not a requirement; the percentages carry to other
disks.

| Region | Size | Why |
|---|---|---|
| `p1` ESP | 512 MiB | systemd-boot + kernel + initramfs, with room for an A/B kernel pair |
| `p2` stormblock slab (the pool) | 160 GiB (80%) | every volume below lives in here |
| unallocated tail | ~39 GiB (20%) | **deliberate**: room to extend the pool, add a second pool/tier, or carve a partition later |

The unallocated tail is the point. It is not waste — it's what makes "increase
or move the partitions" possible without destroying and rebuilding the node.

## Volumes inside the pool

All thin. Virtual sizes are free — they cost nothing in the image or on disk
until written — so they're set generously enough that the node doesn't hit an
artificial wall.

| Volume | Virtual | Used today | Why this size |
|---|---|---|---|
| `boot-template-*` (root) | 2 GiB | 412 MiB | read-only erofs; headroom for driver/GPU layers |
| `image-store-*` | 8 GiB | 1.4 GiB | read-only erofs preload; grows as we preload more (csi, registry, the Cilium set) |
| `var-*` → `/var` | 32 GiB | ~0 | kubelet state, journald, and **etcd on control-plane nodes** |
| `containers-*` → `/var/lib/containers` | 64 GiB | ~0 | image layers + container overlays; in line with OpenShift worker guidance (~40–60 GB) |
| PVCs (stormblock-csi) | remainder (~54 GiB) | — | provisioned on demand from the same pool |

Virtual total is 106 GiB against a 160 GiB pool, so the fixed volumes are
**not** overcommitted against each other — the remainder is genuine PVC space.

Physical at rest after first boot is ~2 GiB (root + image store + fresh xfs
metadata). Everything else allocates on write.

## What ships vs. what the node gets

The boot image cannot carry a 160 GiB pool, so:

- **In the image**: the slab is `payload + ~4 GiB` physical reserve — enough to
  boot, format `/var` and `/var/lib/containers`, and start services. That is
  what keeps the image ~6 GB instead of ~32 GB.
- **On the node**: the pool must be grown to the baseline once the real disk is
  known. **This step does not exist yet** — see below.

## Failure mode this prevents

Without the grow step, a node runs with only the ~4 GiB baked-in reserve.
Writes fail once that is consumed — **while `df` still reports 32 GiB and
64 GiB free**, because that's the virtual size. Invisible until it bites, and
misleading when it does.

## Status / gaps

- ✅ Thin volumes, correct virtual sizes, exported and mounted at boot.
- ❌ **Install-time pool growth.** Nothing grows the slab partition into the
  disk, so a node today has only the image's reserve. Note that
  `qm importdisk` sizes a VM disk to the image, so the test rig has *no* free
  space at all — a real deployment needs the disk sized ahead of the image.
- ❌ **Pressure backstop** — stormblock#18 (add a slab at 80% used). That is a
  safety net, not the primary mechanism: baseline sizing is.
