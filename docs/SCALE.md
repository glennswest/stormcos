# PB/EB scale, level by level (#93)

**Owner, 2026-09-25:** the biggest drives today are 256 TB, a Supermicro
ASG-4116S-NU160R holds 160 of them in 4U, and those stack in a rack. 1 PB drives
are coming.

**The unit is the shelf:** 160 × 256 TB ≈ 41 PB. A rack of about 10 shelves is
≈ 400 PB. With 1 PB drives that becomes 160 PB a shelf and ≈ 1.6 EB a rack.
Redundancy is per volume, never across drives: each volume's members are placed
on different drives, shelves and racks by policy.

Sizes are `u64` bytes everywhere, and 16 EiB is not the wall. The walls are
**counts** (slots, extents, inodes) and **resident metadata**.

## Where each level stands (2026-09-27)

| level | state | measured / proven | left | issue |
|---|---|---|---|---|
| allocation metadata | **designed; first fix shipped** (stormblock v18.4.0); metadata format 2 (paged index, 64-bit indexes, extent size per pool) is the default for new slabs (stormblock#158, 44fc8e3) | `examples/metadata_footprint`: ~41 B per free slot, ~70 B per allocated slot, ~215 B per extent. That is ~10 GB for an empty 256 TB drive at 1 MiB, ~80 GB for a full one, ~313 GB per PB. Allocation is flat at ~27 µs a slot to 90% full (per-chunk free summary) | resident compaction | stormblock#145 (closed), #155, #157, #156 and #158 (closed) |
| redundancy and rebuild | **shipped** (stormblock v18.5.0) | per-volume rebuild after a drive fails: automatic, parallel, most endangered first, throttled node-wide; placement by domain rung (`mirror:2@shelf`, `raid6:8+2@rack`) | a 256 TB rebuild on real or emulated drives | stormblock#146 (closed), stormcos#92 |
| failure domains, multi-drive | **designed and proven over the API** (stormblock v18.3.1) | `tests/integration_multidrive.rs`: 4 drives in 2 shelves; spread, `mirror:2@shelf`, refusal, drain | at shelf and rack counts, on hardware or emulated | stormblock#140 and #142 (closed) |
| filesystem | **measured** | mkfs.ext4.rs v4.1.0 formats and checks clean to 256 TiB, and 1 PiB formats (docs/STORAGE.md); the inode wrap and format RAM are fixed (mkfs.ext4.rs#9, #10), and its fsck no longer needs a bit per block (mkfs.ext4.rs#11, on its main after v4.1.0, untagged) | the engine still carries v3.0.0 (stormblock#300); mount/fill on a node | stormcos#91 (closed) |
| claims | **the ladder goes to 1 PiB** (rustkube-node#67, closed) | x4 classes; filesystem claims to 16 TiB, raw block (`volumeMode: Block`) at every class, 64T–1P block only | ext4 classes past 16 TiB once the engine carries v4 | stormblock#300 |
| drives | stormdrive knows shelves and bays | — | 160 per node, 1,600 per rack: discovery, polling, alerting at that count | stormdrive#6, #15 |
| capacity accounting | **enforced for the built-in class** (stormcos#151): each node publishes `CSIStorageCapacity` (rustkube-node#62), and the CSIDriver's `storageCapacity: true` makes the scheduler honour it | a claim larger than a slab's free space stays Pending | external drivers | stormdrive#13 (closed: per-drive overcommit setting) |
| UI | **shipped** (stormconsole v0.20.0) | chassis drawn bay by bay, every node's drives, grouping and search | at 1,600 bays | stormconsole#32 (closed) |
| testing without hardware | **a shelf and a PB set, on dev** (stormcos#92, 2026-10-06) | `tools/pb-scale`: a real engine with 160 × 256 TiB emulated drives (40 PiB) and 8 × 1 PiB; format, ext4, clone, snapshot, fsck, mirror fail + resync, restart: see below | ext4 at 64T and past in the engine (stormblock#300); restart speed (stormblock#307); a node-level run and the console at 160 bays | stormblock#208 (closed) |

## The owner's decisions (made)

- **stormblock#156 (closed):** extent size by pool class, 1 MiB hot and 8 MiB bulk. Built with #158; the install lays the 8 MiB bulk slab when the data half is 256 GiB or more.
- **stormblock#158 (closed):** 64-bit slot and extent indexes ship with the paged on-disk index, as metadata format 2, the default since stormblock 44fc8e3.

## A shelf on emulated drives (#92, 2026-10-06)

`sc-build 'tools/pb-scale/run.sh'` builds stormblock (08b6d72) and starts real
engines as the build user, with no root and no ublk: the engine's API is the
whole surface. Emulated drives (stormblock#208) report their full size and
keep only what is written, in sparse chunk files on the job's drive. The run
takes ~45–47 min, one engine after another. Figures are from the passing runs of 2026-10-06 (ranges where two runs differed):

| | shelf: 160 × 256 TiB | pb: 8 × 1 PiB | fs: 2 × 256 TiB, in memory |
|---|---|---|---|
| capacity | 40 PiB | 8 PiB | 0.5 PiB |
| drives open | 0.51 s | 0.01 s | 0.51 s |
| format (a slab per drive) | 0.043 s a drive (worst 0.10 s) | 0.12 s a drive | 0.03 s a drive |
| **engine RAM, formatted** | **5.1 GiB = 129 MiB/PiB** | 1.0 GiB = 131 MiB/PiB | 87 MiB |
| ext4 template, formatted + sealed | 64G: 1.7 s | 64G: 0.9 s | 1T 5.6 s · 16T 57.6 s (peak 2.1 GiB) · 64T 236.7 s (peak 9.7 GiB) |
| clone (CoW) / 256 files / snapshot | 0.20 s / 3.19 s / 0.36 s | 0.04 s / 0.13 s / 0.09 s | 64T: 0.74 s / 38.5 s / 0.84 s |
| fsck of the clone | 0.8–1.2 s, clean | 0.1–1.0 s, clean | 64T: 39.8 s clean; one run not done in 600 s |
| mirror:2, a drive failed under a leg | **write fails with EIO in 2 of 4 runs** (stormblock#308); otherwise resync 0.41 s, read back intact | write goes on, resync 0.09 s, intact (4 of 4) | — |
| API lists at that count | drives 2 ms (79 KB), slabs 4 ms (87 KB) | 2 ms / 4 ms | — |
| **restart: /health again** | **1311–1734 s for 160 slabs** (stormblock#307) | 149–195 s for 8 | — |
| restart: clone and mirror still there | yes, RSS 132 MiB/PiB | yes | — |
| data actually stored | 223 MiB | 668 MiB | (memory) |

What this says:

- **RAM per PiB is flat at ~130 MiB for formatted, nearly empty drives.**
  An empty 40 PiB shelf is 5.1 GiB of engine memory. The figures in the next
  section are for *full* drives (per allocated slot and extent). This run
  allocates little, so it measures the floor, not the ceiling.
- **The shelf works end to end** at 160 drives: placement, CoW, a failed drive
  under a mirror, resync and restart.
- **What doesn't scale yet:**
  - **Restart.** Slabs reopen one at a time, ~8 s per 256 TiB slab: 22 min
    for a shelf (stormblock#307).
  - **ext4 at drive size inside the engine.** At 256T the engine's in-core
    formatter (mkfs-ext4 v3.0.0) plus in-memory drives pass a 40 GiB cap and
    the engine dies, and a 64T fsck took 40 s in one run and over 10 min in
    another. mkfs-ext4 4.0.0 (the
    streaming format, mkfs.ext4.rs#10) is released, and the engine moving to
    it is stormblock#300. 1 PiB filesystems wait on the same.
  - **A flush to a mirror whose drive has just failed** returned EIO instead
    of degrading the leg in 2 of 4 shelf runs. Fixed in stormblock 428b11a
    (stormblock#308, closed); `tools/pb-scale` pins 08b6d72, which predates it.
- **Not covered here:** a node mounting these over ublk, and the console at
  160 bays. Both need a machine, and the owner chose the simulator first
  (#204). The API list sizes above are what the console reads.

## What a shelf costs in RAM today

At 1 MiB extents, a full 256 TB drive is ~80 GB of resident metadata, so a full
160-drive shelf is ~12.8 TB. **That is the wall.** #155 (compaction), #157
(incremental persistence) and #158 (paged index) are how it comes down. #156
(64 MiB bulk extents) divides the extent side by 64.
