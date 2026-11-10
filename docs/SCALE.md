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

## Where each level stands (2026-10-29)

| level | state | measured / proven | left | issue |
|---|---|---|---|---|
| allocation metadata | **shipped**: compaction (stormblock#155), incremental persistence (#157), paged index with 64-bit indexes and extent size per pool class (#158, #156), all closed | a formatted, nearly empty 40 PiB shelf is **49 MiB** of engine memory (1.2 MiB/PiB, was 129 MiB/PiB on 10-06); 92 MiB after a restart | the ceiling: RAM for *full* drives, last measured before these fixes (~80 GB per full 256 TB drive, below) | stormblock#145, #155–#158 (closed) |
| redundancy and rebuild | **shipped** (stormblock v18.5.0) | `mirror:2` with a drive failed under a leg: the write goes on, health `degraded`, resync 0.03 s, read back intact (shelf and 1 PiB set; the 10-06 EIO, stormblock#308, is fixed) | a 256 TB rebuild with real data in it | stormblock#146, #308 (closed) |
| failure domains, multi-drive | **proven over the API** at 160 drives | placement across 160 emulated drives; `mirror:2@shelf` and drain in stormblock's own tests | on hardware | stormblock#140, #142 (closed) |
| filesystem | **ext4 is clean to 256 TiB in the engine, files written into a clone included** (stormblock v24.1.1) | 1T 4.6 s · 16T 36 s · 64T 150 s (peak 4.3 GiB) · **256T 647 s (peak 14 GiB): clone 7.7 s, fsck 99 s, 256 files 149 s, snapshot 9.6 s, fsck after the writes 114 s, clean** (11-10; on 10-29 the same steps gave every inode checksum wrong, fixed by stormblock#512's mkfs-ext4 v4.1.3) | 1 PiB in the engine (below); bigalloc (mkfs.ext4.rs#12, P3); stormblock#300 (closed: mkfs-ext4 v4.1.1 in the engine), stormblock#512
| claims | **the ladder goes to 1 PiB** (rustkube-node#67) | x4 classes; raw block (`volumeMode: Block`) at every class; ext4 clean to 256 TiB since stormblock#512 | 1 PiB ext4 classes (below) | rustkube-node#67 (closed) |
| drives | stormdrive knows shelves, expanders and bays (stormdrive#6) | — | discovery, polling and alerting at 160 per node on hardware | stormdrive#6 (closed) |
| capacity accounting | **enforced for the built-in class** (stormcos#151, shipped; rustkube-node#62) | a claim larger than a slab's free space stays Pending | external drivers; #151 closes with a release | stormcos#151 |
| UI | **shipped** (stormconsole v0.20.0) | chassis bay by bay, grouping and search; the API it reads lists 160 drives in 1 ms (69 KB) | at 1,600 bays on hardware | stormconsole#32 (closed) |
| restart | **fast**: 160 × 256 TiB slabs back in **3.5 s** (was 22–29 min on 10-06), 8 × 1 PiB in 0.5 s | `tools/pb-scale` restart step, clone and mirror still listed | — (stormblock#307 is still open; these numbers say it can close) | stormblock#307 |
| testing without hardware | `tools/pb-scale` on build VMs (default pin stormblock v23.2.0; the 256T rerun at v24.1.1) | the whole default run (shelf, fs to 64T, 1 PiB set) in 471 s; drive-size filesystems on their own (`FS_DRIVE=1P`) | 1 PiB ext4 in the engine (directory-backed drives; in memory it runs out of RAM); a node-level run (ublk, a real mount) and the console at 160 bays | stormcos#92, stormblock#208 (closed) |

## The owner's decisions (made)

- **stormblock#156 (closed):** extent size by pool class, 1 MiB hot and 8 MiB bulk. Built with #158; the install lays the 8 MiB bulk slab when the data half is 256 GiB or more.
- **stormblock#158 (closed):** 64-bit slot and extent indexes ship with the paged on-disk index, as metadata format 2, the default since stormblock 44fc8e3.

## A shelf on emulated drives, again (2026-10-29, stormblock v23.2.0)

`sc-build 'tools/pb-scale/run.sh'` at stormcos 4c671ac, with stormblock be07ea3
(v23.2.0), passed every check in 471 s; the 10-06 run took ~45 min.

| | shelf: 160 × 256 TiB | pb: 8 × 1 PiB | fs: 2 × 256 TiB, in memory |
|---|---|---|---|
| capacity | 40 PiB | 8 PiB | 0.5 PiB |
| drives open | 0.51 s | 0.51 s | 0.50 s |
| format (a slab per drive) | 0.001 s a drive (worst 0.01 s) | 0.001 s | 0.001 s |
| **engine RAM, formatted** | **49 MiB = 1.2 MiB/PiB** (10-06: 5.1 GiB) | 32 MiB = 3.9 MiB/PiB | 28 MiB |
| ext4 template, formatted + sealed | 64G: 1.0 s | 64G: 0.6 s | 1T 4.6 s · 16T 36.1 s · 64T 149.7 s (peak 4.3 GiB) |
| clone (CoW) / 256 files / snapshot | 0.02 s / 0.43 s / 0.02 s | 0.01 s / 0.27 s / 0.01 s | 64T: 1.61 s / 27.2 s / 1.69 s |
| fsck of the clone | 0.2 s, clean | 0.1 s, clean | 64T: 28.2 s, clean |
| mirror:2, a drive failed under a leg | write goes on, `degraded`, resync 0.03 s, intact | the same, resync 0.02 s | — |
| API lists at that count | drives 1 ms (69 KB), slabs 1 ms (91 KB) | — | — |
| **restart: /health again** | **3.51 s, 160/160 slabs** (10-06: 1311–1734 s) | 0.50 s | — |
| restart: clone and mirror still there | yes, RSS 92 MiB = 2.3 MiB/PiB | yes | — |
| data actually stored | 58 MiB | 55 MiB | (memory) |

**Drive-size filesystems** (`FS_DRIVE=1P FS_ENGINE_SIZES="256T"`, 16 GB VM, 4
runs at 4c671ac and 0b18fa0): a 256 TiB ext4 template formats and seals in
600–614 s at a ~14 GiB peak, and its clone checks clean (fsck exit 0, 94.8 s).
**Writing 256 small files into it corrupts it**: the write answers
`clean: false`, then fsck finds every inode's checksum wrong, `i_blocks` values
that are other data, and no directories (exit 4). 64 TiB is clean with the
same steps. Filed as **stormblock#512**.

**1 PiB in the engine is not measured yet.** With `FS_ENGINE_SIZES="1024T"`
(the fstemplates API takes no `P`) on 1 PiB in-memory drives, the engine was
killed by the kernel (SIGKILL, the OOM killer) about 4 min into the format, on
a 16 GB build VM: in-memory emulated drives keep everything written in RAM,
and 256 TiB's template already wrote 12.4 GiB. It needs directory-backed
drives (`BACKING=1`, no longer superlinear since stormblock#300) and a run of
its own. The formatter alone does 1 PiB in core in 258 s at a 1 GiB peak
(stormblock#300's own check).

What changed since 10-06: the metadata work (stormblock#155–#158) took the
formatted floor from 129 to 1.2 MiB/PiB and the restart from 22 minutes to 3.5
seconds; the mirror EIO (stormblock#308) is fixed; mkfs-ext4 v4.1.1 in the
engine (stormblock#300) formats 256 TiB in core.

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

## What a shelf costs in RAM when full

Measured before stormblock#155–#158 (stormblock `examples/metadata_footprint`):
at 1 MiB extents, a full 256 TB drive was ~80 GB of resident metadata, so a full
160-drive shelf ~12.8 TB. Those fixes have all shipped: compaction (#155),
incremental persistence (#157), the paged index (#158) and 8 MiB bulk extents
(#156). The empty floor fell 100-fold (above). **The full-drive figure has not
been measured since**: `tools/pb-scale` writes megabytes, not a full drive, so
it measures the floor. That number is what still decides a full shelf
(asked of stormblock as stormblock#513).
