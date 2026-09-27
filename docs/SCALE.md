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
| allocation metadata | **designed; first fix shipped** (stormblock v18.4.0) | `examples/metadata_footprint`: ~41 B per free slot, ~70 B per allocated slot, ~215 B per extent. That is ~10 GB for an empty 256 TB drive at 1 MiB, ~80 GB for a full one, ~313 GB per PB. Allocation is flat at ~27 µs a slot to 90% full (per-chunk free summary) | resident compaction; incremental persistence; paged extent index and 64-bit indexes (u32 slots cap a slab at 4 PiB at 1 MiB) | stormblock#145 (closed), #155, #157, **#156 and #158: owner decisions** (listed in stormblock#192) |
| redundancy and rebuild | **shipped** (stormblock v18.5.0) | per-volume rebuild after a drive fails: automatic, parallel, most endangered first, throttled node-wide; placement by domain rung (`mirror:2@shelf`, `raid6:8+2@rack`) | a 256 TB rebuild on real or emulated drives | stormblock#146 (closed), stormcos#92 |
| failure domains, multi-drive | **designed and proven over the API** (stormblock v18.3.1) | `tests/integration_multidrive.rs`: 4 drives in 2 shelves; spread, `mirror:2@shelf`, refusal, drain | at shelf and rack counts, on hardware or emulated | stormblock#140 and #142 (closed) |
| filesystem | **measured** | mkfs.ext4.rs formats and checks clean to 256 TiB (docs/STORAGE.md); ext4 as a format holds | the default inode count wraps at 256 TiB; format RAM ~8 KiB per group (1 PiB > 32 GiB); mount/fill on a node | stormcos#91, mkfs.ext4.rs#9, #10 |
| claims | the ladder stops at 1 TiB | — | classes past 1 TiB, `volumeMode: Block` | rustkube-node#67 |
| drives | stormdrive knows shelves and bays | — | 160 per node, 1,600 per rack: discovery, polling, alerting at that count | stormdrive#6, #15 |
| capacity accounting | **no enforcement today**: claims can overcommit a slab | — | nodes publish real capacity; per-drive overcommit ratio; the CSIDriver honours it | rustkube-node#62, stormdrive#13, stormcos#151 |
| UI | **shipped** (stormconsole v0.20.0) | chassis drawn bay by bay, every node's drives, grouping and search | at 1,600 bays | stormconsole#32 (closed) |
| testing without hardware | **engine level only** | the tools above run on dev | an emulated 256 TB / 1 PB drive; where the 160 of them live (owner) | stormcos#92, stormblock#208 |

## The owner's decisions this is waiting on

- **stormblock#156:** which extent-size classes (1 MiB hot, 64 MiB bulk?) and how tier and size map to them. Larger extents divide every metadata figure above.
- **stormblock#158:** whether 64-bit slot and extent indexes ship with the paged on-disk index or first. u32 caps a slab at 4 PiB at 1 MiB.
- **stormcos#92:** where 160 emulated drives live (C2NR0Q2, a second machine over NVMe/TCP, or dev only for now).

## What a shelf costs in RAM today

At 1 MiB extents, a full 256 TB drive is ~80 GB of resident metadata, so a full
160-drive shelf is ~12.8 TB. **That is the wall.** #155 (compaction), #157
(incremental persistence) and #158 (paged index) are how it comes down. #156
(64 MiB bulk extents) divides the extent side by 64.
