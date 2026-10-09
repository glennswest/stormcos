# The stormcos storage story

**One storage system, from a single disk to an exabyte rack.** No SAN, no
separate storage cluster, no drive-level RAID arrays to plan around: every
stormcos node's drives are the cluster's storage, and every volume carries
its own protection.

## The scale we build for

The largest drives today hold **256 TB**. A 4U shelf (the Supermicro
ASG-4116S-NU160R class) holds **160 of them — about 41 PB in 4U** — and shelves
stack: roughly **400 PB per rack**. Drives of **1 PB** are coming, which makes
**160 PB per shelf and over 1.5 EB per rack**. stormcos is designed for that
envelope, not retrofitted to it.

## What you get

**Volumes in an instant.** Every volume starts as an instant copy of a
sealed, pre-formatted *image*. A Kubernetes claim is a copy of an empty image of its
size: no formatting, no copying, no provisioner round trip — it exists the
moment it is asked for and takes no space until written. Boot images work the
same way: a machine boots a fresh clone of its own sealed image, so nothing
written to a running image survives a reboot.

**Protection per volume, not per array.** Each volume chooses its redundancy —
mirrored, parity, or erasure coded — and its members are placed on different
drives, different 160-drive shelves and, when asked, different racks. There is
no array to size, grow or rebuild as a unit. When a drive fails, only the
volumes that had a member on it are rebuilt, each onto different drives, all
at once across the pool: a 256 TB drive's worth of data is back to full
protection in hours, not the days a single spare would take.

**Two first-class filesystems — ext4 and XFS — in our own code.** stormcos
formats, checks, reads and writes both without a kernel, a mount or a loop
device, in pure Rust implementations held byte-for-byte to the reference tools
(`mkfs.ext4.rs`, `fio.ext4.rs`, `mkfs.xfs.rs`, `fio.xfs.rs`). Claims are
ext4, measured clean to 256 TiB; databases and VM disks can take the raw block
device. Claims run from **1 MiB to 1 PiB**: a filesystem up to 16 TiB, raw
block at every size.

**Kubernetes-native, without the plumbing.** The built-in driver serves claims
directly from the node — no CSI sidecars on the data path — and every volume
appears as a proper PersistentVolume and claim, carrying where it lives: its
drives, shelf and bay, and its redundancy partners. Standard CSI drivers still
work for third-party storage.

**Every drive is known.** Drives are identified by what they are (serial and
WWN), located by shelf and bay, watched for health and wear, and shown with
what they hold and how much is free. Each drive says whether it may be
overcommitted, so thin volumes never quietly promise more than the hardware has.

**Managed from the cluster itself.** A stormcos node booted as a *bastion*
serves boot images and releases and manages the fleet's servers through their
BMCs — power, console, which release each machine runs — so a site needs no
separate management or image infrastructure.

**Secure by default.** Every API on a node speaks TLS with a certificate from
the cluster's own CA, clients authenticate, and a machine can claim only its
own boot image.

## How it holds up at a petabyte

- **Metadata that scales with capacity, not with drive count.** Extents are
  sized by tier (small for hot volumes, large for bulk), the index lives on disk
  and is paged, and every count is 64-bit — RAM per petabyte is bounded and
  stated.
- **Failure domains that match the hardware**: drive, shelf (160 drives), rack.
- **Proven before the hardware arrives**: the storage engine is tested
  against emulated 256 TB and 1 PB drives, 160 to a machine (`tools/pb-scale`).

## Where each part stands

What ships today and what is being built, so every claim above is backed.

| | status | tracked in |
|---|---|---|
| Volumes as instant copies of images; instant claims from pre-formatted empty images | **shipping**; classes past 1 GiB are formatted on the node on first use | rustkube-node `storage.rs`, stormblock#141 |
| Fresh boot clone per boot | **shipping** | stormbootx, stormblock |
| Per-host sealed boot images, claimable only by that host | **shipping** | stormblock#107 |
| Built-in PVC driver, PV/PVC objects, placement info on PVs | **shipping** | rustkube-node#59, #60 |
| Per-volume redundancy, placement across drive/shelf/rack, parallel rebuild | **shipping** | stormblock#146, #142 |
| A volume mirrored onto other servers (RAID1 over NVMe/TCP, live leg move) | **shipping** in stormstorage and as a Kubernetes claim; re-legging when a node is lost, building | rustkube-node#68, stormstorage#1, #2 |
| Real drive identity, one failure domain per disk | **shipping** | stormblock#140 |
| ext4 in Rust (format, check, read/write) | **shipping** | mkfs.ext4.rs, fio.ext4.rs |
| XFS in Rust (format, check, read/write) | **shipping** in the storage engine; claims are ext4 | mkfs.xfs.rs#1, fio.xfs.rs#1, stormblock#147 |
| Claims to 1 PiB, raw block volumes | **shipping**; filesystem claims past 16 TiB, building | rustkube-node#67, stormblock#300 |
| Scale metadata (extent sizing, on-disk index, 64-bit) | **shipping** | stormblock#145, #158 |
| Drives at 160 per shelf; usage, overcommit per drive | **shipping** | stormdrive#15, #12, #13 |
| Shelf and rack views in the console | **shipping** | stormconsole#29, #32 |
| Bastion: boot images and server management from the cluster | building | stormcos#90, stormipmi#12 |
| TLS and authentication on every API | building | stormcos#81 |
| Emulated PB drives (`tools/pb-scale`, run on demand) | **shipping**; a nightly run, not yet | stormcos#92 |

This page is kept current with those issues: when one closes, its row moves
to **shipping**.
