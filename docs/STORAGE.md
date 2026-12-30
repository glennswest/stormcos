# Node storage layout

How a stormcos node's disk is carved up, and the **baseline size set** we ship.

The governing idea: **ship small, size once to a baseline, then leave the user
room.** A released boot image has to be downloadable, so it can't carry the
node's real capacity. But we also don't want the node to creep upward on its
own until the disk is gone — the operator should be able to grow or move things
deliberately. So sizing happens once, to a documented baseline, and stops.


## A disk that is a list of goldens

**Status: built and proven on forge, 2026-09-02;** every release since 09-07 is
such a composition.

The layout above is written twice. Every golden is landed into a pallet
partition *and* into the slab — 8.7 GB of pallet partitions plus 2.3 GB of slab
for about 2.4 GB of distinct content, in the 10.21 image. Per node. A hundred
nodes is a hundred copies of the same fedora, the same cilium, the same kernel.

It does not have to be. A volume is an extent map over slab slots, and slots are
already ref-counted and copy-on-write — that is how `fedora` and `fedora.golden`
are two names for one 407 MB in every image we build. `POST
/api/v1/volumes/compose` extends that outward: give it a name and a list of
`{volume, at}` components and it builds a map that shares their slots.

```
POST /api/v1/volumes/compose
{"name": "node-7", "components": [{"volume": "fedora.golden",  "at": 0},
                                  {"volume": "cilium.golden",  "at": 1073741824}]}
```

Nothing is read and nothing is written. What it costs is the map. Measured on
forge: two 64 MB goldens composed into a 128 MB disk moved the slab's free-slot
count by **zero**, and the composition read back as `0xAA` at 0 and `0xBB` at
64 MB. Writing to it copies on write, so the goldens it shares with are
untouched — which is what makes one golden safe to hand to a fleet.

Two placements are refused rather than accepted quietly, both because the
failure would otherwise be silent: an offset that is not slot-aligned (an
extent map cannot express it, so the component would land at the slot below)
and two components that overlap (each would believe it owned the shared
extent).

### Reaching the goldens inside an image

An appliance handed a whole-disk image serves it as a namespace, and until it
opens the slab *inside* that image the goldens are not addressable — there is
nothing to compose from. `POST /api/v1/drives/{id}/adopt` opens them where they
lie: every slab in the drive's partitions, and the volume records each carries,
restored into the live map with nothing written.

On forge, `stormcos-sno-10.21.img` gave up its data and system slabs and **102
volumes in about six seconds** — the 51 goldens among them (8.2 GB virtual,
2.3 GB allocated) and the clones that share their slots.

A slab whose slot size disagrees with the engine's extent size is refused, both
sizes named. Adoption is a door into the engine from a disk someone else
formatted, and that mismatch is what corrupted the serving path.

### What it costs, measured

Composed from five of those goldens — `stormpump`, `fedora`, `cilium`, `qemu`,
`modules`:

```
free slots before compose: 21973
free slots after  compose: 21973      delta 0
node-disk-1: 2.8 GB addressable, 1.5 GB of golden content
first MiB of the composition  4aee70b9abacec1e
first MiB of stormpump.golden 4aee70b9abacec1e
```

A 2.8 GB disk that costs nothing but its map, reading back as the goldens it
names. A hundred of those is still one set of goldens.

### A release that is entirely a map (2026-09-07)

That gap is closed. A release is now assembled from three compositions and
copies nothing:

| piece | how | what is written |
|---|---|---|
| each pallet | `POST /api/v1/volumes/compose/pallet` over the members' blob volumes | the pallet header |
| each slab | `POST /api/v1/volumes/compose/slab` over the goldens' blob volumes | superblock, slot table, `volumes.dat`, one slot per stamped clone |
| the disk | `POST /api/v1/volumes/compose/disk` over the ESP, the pallets and both slabs | the GPT, minted once per layout |

The slab was the last copy. `image build` laid it by writing every golden into
it — the same bytes the pallets already carried, written a second time, and the
bulk of every release. A composed slab (stormblock v13.7.0) is formatted inside
a fresh volume; each golden's slots are taken from the nested slab explicitly,
since a thin volume maps nothing until written and nothing is going to be
written; and those slots are mapped onto the blob volume's slots through the
engine's extent map. The nested slot size is the engine's, so a nested slot
*is* an engine slot. The first clones are CoW snapshots inside the slab, and
the one write a clone costs is the slot its stamped superblock sits in (#76).
A node opens it as it opens any slab.

Every input is a blob volume named by its content digest, written once, ever.
Releases are composed by stormcentral from the same `image.toml` that `image
build` reads, so the layout is declared once. stormcos's
`deploy/compose-release.py` only makes a base (the master's, as root on dev).

**Measured, 10.39 on forge (2026-09-07):**

```
stormcos-sno-10.39            32.0 GB, 7 partitions, GPT in 4096-byte LBAs
  esp                          64 MB   shared (one ESP volume, content-addressed)
  kernel1 system1 kube1 data1          composed pallets, headers written
  stormblock-data             8.0 GB   composed slab: 16 goldens, 32 volumes, 19 MB written
  stormblock                 15.6 GB   composed slab: 34 goldens, 68 volumes, 39 MB written
slots spent for the release:  163   (1 MiB each; 98 of them the new initramfs blob)
```

10.35, built the copying way, allocated 10.8 GB of its own.

### The layout is still written twice — but only on paper

The duplication this page opens with is still in the image, and now it can be
counted rather than estimated:

| | |
|---|---|
| distinct content, in 53 content-addressed blob volumes | 8.41 GB |
| what the four pallets map | 8.35 GB |
| what the two slabs map | 8.29 GB |
| what the disk maps | 16.64 GB |
| **mapped ÷ distinct** | **1.98×** |

Every golden is described twice: once as a pallet member, once as a slab
golden. What changed is that both descriptions now point at the *same slots*,
so the appliance stores one copy — the whole 32 GB release cost 163 slots.
The 16.64 GB a volume listing reports is the map, counted at both offsets
(stormblock#103).

It was not free everywhere. A node that installs onto its own disk writes what
the image describes, and that was 16.6 GB of a 32 GB disk for 8.4 GB of
content.

**Collapsed in 10.40 (`--layout slim`).** Not by teaching a slab to reference
foreign extents, which it cannot do — by not laying down the partitions
nothing reads. Firmware reads the ESP, then the boot pallet, for a kernel, an
initramfs and a command line; everything after that comes out of the slab,
because `rd.stormblock.mount=` names slab volumes and the `/p/...` paths
it mounts them at (`/pallets` links to `/p`) are mount points, not partitions. `system1`, `kube1` and
`data1` are opened at no point in a boot: they are a staging area the
file-based build copied into the slab.

```
10.39   pallets 8.35 GB + slabs 8.29 GB  ->  disk maps 16.64 GB   1.98x
10.40   pallets 0.11 GB + slabs 8.29 GB  ->  disk maps  8.40 GB   1.00x
distinct content on the appliance: 8.41 GB
10.47   right-sized, read-only, uploaded sparse   ->  disk maps 2.40 GB
```

**10.47 maps 2.40 GB against 2.35 GB of actual content.** The 8.41 GB the
rows above measure against was never content: it was goldens sized 2.2x what
they hold, formatted with a journal and a 5% reserve a read-only filesystem
can never use, and uploaded zeros and all.

Four partitions instead of seven, and verified by attaching it: all 41 volumes
the command line mounts, plus the root, present across the two slabs' 100
volumes. The spec did not change — the layout is a composition choice, which
is what stormpump#20 said it would become once releases were compositions.

The golden and its first clone inside each slab are not a second copy either:
the clones cost 42 MB in total, the slots their stamped superblocks sit in,
against 5.3 GB of goldens they share.

Attached from dev and inspected, the disk reads as a disk should: every pallet
found, both slabs opening with every golden and its first clone mapped.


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

## Disk layout today (since 11.34)

A node's own disk, laid by the flow-over (stormblock v16.1): the **system slab
first at a fixed size** (the code goldens and their clones; replaced by an
install) and the **data slab last**, which **grows in place** into the rest of
the disk (`Slab::grow`, `grow_data_half`; its table keeps 4× room). On the
R230's 2 TB drive that is system 0–116.4 GiB and data 116.4–1863 GiB, verified
with a hard power cut in 11.34. PVCs are clones of the `pvc-ext4j-*` blanks in
the data slab (the built-in `stormblock` class).

**Where the blanks come from (#36).** The image ships five small blanks
(`pvc-ext4j-1m` … `pvc-ext4j-1024m`, `deploy/image.toml`), so that a node with
no usable drive of its own still has a ladder on its network clone. Every larger
class (4 GiB up to 1 PiB in x4 steps, rustkube-node's `SIZE_CLASSES`) is never
in the image: the kubelet mints that blank on the node's own engine the first
time a claim needs it (`POST /api/v1/fstemplates`, `role: data`), so it lands in
the local data slab and the ladder follows the drive rather than the image.
Filesystem classes stop at 16 TiB; 64T, 256T and 1P are raw block only
(`volumeMode: Block`), and a filesystem claim of those waits with the reason. A class is
offered only where the node's published capacity holds it (#151). The first
claim of a large class waits for its format (minutes at 1 TiB, stormblock#141);
later claims clone it. sbregistry's `SBREGISTRY_PVC_SIZES` is only the image's
five, which it reports on; it does not decide the ladder.

**What the image's data slab carries.** `[data_slab]` in `deploy/image.toml`
is 21 GiB (#227; 20 from #523, 16 before). The slab reserves each blank's full
size in slots, not what it occupies, so the size must hold them all;
`deploy/test/slab-fits.sh` adds them up. The blanks, from `build-goldens.sh`:

| blank | size | mounted at | slab |
|---|---|---|---|
| `kubelet-data` | 4 GiB | `/var/lib/kubelet` | data |
| `registry-data` | 4 GiB | `/d/registry` (the node registry's blobs, #122) | data |
| `fastetcd-data` | 2 GiB (#523; 1 GiB capped the store at ~240 MiB in use) | `/d/fastetcd` | data |
| `fastetcd-backup` | 6 GiB | `/d/fe-backup` (fastetcd's backups, #132; 2 kept, 3 at the peak, a store up to its 2 GiB data volume, #648, #523) | data |
| `pvc-ext4j-1m` … `-1024m` | 1 MiB – 1 GiB | (claims clone them) | data |
| `stormblock-data`, `stormcert-data`, each service's `-data` | 64 MiB, grown in place to 4 GiB as it fills (#1049; `ironprom-data` to 32 GiB, `registry-data` to 1 TiB) | `/d/<service>` | data |
| `stormcert-escrow` (CA escrow, #1726; never erased) | 16 MiB | `/d/stormcert-escrow` | data |
| `stormcos-state` | 64 MiB | `/state` (with `/config`) | data |
| `stormblock-state` | 64 MiB | not mounted (the engine reads it itself) | data |
| `pod-logs` | 2 GiB | `/var/log/pods` | system |
| `cni-bin` | 256 MiB | `/opt/cni/bin` | system; disposable: stormblock reseeds it from its golden at boot when it differs (`rd.stormblock.derived=cni-bin`, #1766) |
| `rustkube-apiserver-logs` (stormcert's too), `rustkube-node-logs` | 1 GiB (#1842) | `/l/<service>` | system |
| every other service's `-logs` | 64 MiB, grown in place to 1 GiB when it fills (#1842) | `/l/<service>` | system |
| `node-logs` (recipe only, #647) | 2 GiB | `/l`, a directory per service | system. Built by `build-goldens.sh` (`ONLY=node-logs`) but not in the release: the switch from 19 `-logs` to this one volume waits on its registry entry (branch `wip/647-node-logs`) |

All are thin: the size costs nothing until written. On an installed node the
data slab grows to the rest of the disk, so 21 GiB is only the image's share.
A node that keeps its data half across an install keeps its old 1 GiB
`fastetcd-data`; it can be grown in place through the engine's Volume
(`spec.sizeBytes`, stormblock v24.26.0).

**What keeps a log volume from filling (#1842).** forge1's stormcert volume
filled on 2026-12-29 and stayed full. Now, in order:

1. stormd keeps 3 rotations of 8 MiB and the last 3 finished runs per process,
   in every config of an image stormcos builds (`stormd_log_limits`).
2. The kubelet holds each service's directory at 75 % of its volume, and at most
   768 MiB, deleting the oldest files first (`--node-log-max-size`,
   rustkube-node#493).
3. If one still reaches 80 %, the engine grows it to 1 GiB in place
   (`grow = { max = "1G" }` in `image.toml`) and sets `VolumeFilling`.

The grow policy comes with a new system half.

**A service's data volume grows itself (#1049).** `grow = { max, step }` on its
golden in `image.toml`: at 80 % used the engine adds a step (1 GiB unless it
says), at most once in 5 minutes, up to `max` and never into the pool's margin.
It grows the volume and the mounted ext4. The Volume object says it:
`VolumeFilling` (80 %), `VolumeFull` (95 %), `status.filesystem`,
`status.grown`, and `status.growBlocked` when it could not. An install puts the
release's policy on the volumes a node keeps. `check-image-spec.py` refuses a
service data volume with none; `fastetcd-data` (#523), `kubelet-data` and
`control-data` are sized whole.

**A service's volumes name it as their owner (#1455).** `owner = { kind =
"Service", namespace = <its project>, name }` on its goldens in `image.toml`, so
a node's `Volume` objects carry `storm.io/owner-kind=Service` from birth, and
an unclaimed volume a node keeps takes the release's. It is a label: the engine
deletes nothing by it. Shared volumes (`fedora`, `modules`, `cni-bin`,
`pod-logs`, `stormcos-state`, the PVC blanks) and pinned images have none.

**The grow policies need an engine with stormblock#883.** An older one grows the volume but
not the ext4 of a volume the node booted with: forge1's `ironprom-data` was over
24 TB with a 451 MiB ext4. The stormpump golden requires such an engine
(`@@SHIPS_WITH`). A volume that ran ahead like that gets its ext4 grown a step
at a time, up to `max`, and is not grown itself; the space it was promised is
not taken back.

**A blank's size is the image's share, not the node's** (#1042). A node that
needs more grows the volume in place on day 2, through the engine's Volume
object (stormblock v24.26.0, stormblock#655):
`PATCH /apis/storage.storm.io/v1/volumes/<name>` on the engine's `:9090` with
`{"spec":{"sizeBytes":N}}`. The grow is thin and online and never shrinks. The
engine grows an ext4 it sees mounted itself, and says so in
`status.lastResize`. `registry-data` is the first case: 4 GiB holds a node that
runs images, but a node that a sync or Replication targets (a forge-role node,
forge1) needs room for the sync's blobs. The registry grows its own
`registry-data` for a sync (stormblock-registry#194, with #193's in-flight
bound). Until a registry has that, a node can be grown by hand with the same
PATCH, using the engine's token. Later, blobs become thin volumes of their own
on the data half (stormblock-registry#187), and `registry-data` keeps only state.

The two sections below are the
2026-08 layout (an ESP with systemd-boot, erofs root, `/var` and
`/var/lib/containers` volumes), kept for the reasoning about the three sizes.

## Disk layout (200 GiB reference, 2026-08)

200 GiB is the reference size, not a requirement; the percentages carry to other
disks.

| Region | Size | Why |
|---|---|---|
| `p1` ESP | 512 MiB | systemd-boot + kernel + initramfs, with room for an A/B kernel pair |
| `p2` stormblock slab (the pool) | 160 GiB (80%) | every volume below lives in here |
| unallocated tail | ~39 GiB (20%) | **deliberate**: room to extend the pool, add a second pool/tier, or carve a partition later |

The unallocated tail is the point. It is not waste — it's what makes "increase
or move the partitions" possible without destroying and rebuilding the node.

## Volumes inside the pool (2026-08)

All thin. Virtual sizes are free — they cost nothing in the image or on disk
until written — so they're set generously enough that the node doesn't hit an
artificial wall.

| Volume | Virtual | Used today | Why this size |
|---|---|---|---|
| `boot-template-*` (root) | 2 GiB | 412 MiB | read-only erofs; headroom for driver/GPU layers |
| `image-store-*` | 8 GiB | 1.4 GiB | read-only erofs preload; grows as we preload more (csi, registry, the Cilium set) |
| `var-*` → `/var` | 32 GiB | ~0 | kubelet state, journald, and **etcd on control-plane nodes** |
| `containers-*` → `/var/lib/containers` | 64 GiB | ~0 | image layers + container overlays; in line with OpenShift worker guidance (~40–60 GB) |
| PVCs (built-in `stormblock` class) | remainder (~54 GiB) | — | provisioned on demand from the same pool |

Virtual total is 106 GiB against a 160 GiB pool, so the fixed volumes are
**not** overcommitted against each other — the remainder is genuine PVC space.

Physical at rest after first boot is ~2 GiB (root + image store + fresh xfs
metadata). Everything else allocates on write.

## Volumes on the apiserver (#1050)

Each node's engine publishes its volumes as `Volume` objects
(`storage.storm.io/v1`, stormblock#655) on the cluster's apiserver, so
`sc get volumes` lists every node's. A storage-admin grows one there:
`sc patch volume <uuid> --type merge -p '{"spec":{"sizeBytes":N}}'`. The
node's engine applies it within 15 s, thin and online with the mounted ext4
grown, and says so in `status.lastResize`, or puts a refusal in
`status.specError`. The CRDs and the engine's right to write them ship in the
apiserver image (`82-stormblock-crds.yaml`).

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

## Filesystems at PB scale (#91): measured

**Owner, 2026-09-25: "ext4 might work."** Keep ext4, prove it by
measurement, and use XFS only if the numbers force it. Measured on 2026-09-27
with `sc-build 'tools/fs-scale/run.py'` on dev.g8.lo (16 cores, 62 GiB, shared,
with a 32 GiB address-space cap per run).

**Latest: mkfs.ext4.rs v4.1.0, 2026-10-07** (`sc-build 'SIZES="16T 64T" tools/fs-scale/run.py'`
and `SIZES="256T 1P" SKIP_THEIRS=1`, stormcos 36c5536). It has the streaming
format (#10) and an inode count that no longer wraps (#9). The RSS includes the
test device holding what was written.

| size | inode ratio | mkfs s | mkfs RSS | fsck s | fsck RSS | result |
|---|---|---|---|---|---|---|
| 16 TiB | default | 3.7 | 0.24 GiB | 8.1 | 0.28 GiB | clean, 268 M inodes |
| 16 TiB | 1 MiB | 2.5 | 0.24 GiB | 7.6 | 0.28 GiB | clean, 17 M inodes |
| 64 TiB | default | 15.7 | 0.99 GiB | 32.1 | 1.15 GiB | clean, 1.07 G inodes |
| 64 TiB | 1 MiB | 10.2 | 0.99 GiB | 30.0 | 1.15 GiB | clean, 67 M inodes |
| 256 TiB | default | 98.9 | 1.15 GiB | 128.4 | 2.02 GiB | **clean**, 4.26 G inodes (v3.0.0 wrapped here) |
| 256 TiB | 1 MiB | 41.9 | 1.15 GiB | 122.7 | 2.02 GiB | clean, 268 M inodes |
| 1 PiB | default | 213.2 | 4.57 GiB | — | — | formats (4.16 G inodes, 8.4 M groups); fsck cannot allocate its 32 GiB block map (mkfs.ext4.rs#11) |
| 1 PiB | 1 MiB | 168.3 | 4.57 GiB | — | — | formats; same fsck limit |

For comparison at 16 TiB on sparse files: mke2fs 6.0 s, e2fsck 4.4 s; mkfs.xfs
0.15 s, xfs_repair 0.19 s.

**What this settles (#91):** ext4 is fit at every size a claim takes, up to
256 TiB proven end to end. 1 PiB formats, and its check is our checker's
limit (one bit per block), not ext4's. mkfs.ext4.rs#11 is fixed on its main
after v4.1.0 (20e97d2, not tagged yet): its own measurement checks 1 PiB clean
in 314 s with about 1 GiB added. `tools/fs-scale` pins v4.1.0, so the table
above still shows the old limit. Nothing here forces
XFS. A single file past 16 TiB, and anything that manages its own layout, is
a raw block claim (`volumeMode: Block`, every class to 1 PiB; rustkube-node#67).
Inside the engine, filesystems of 64 TiB and over wait for stormblock to carry
v4 (stormblock#300): until then the kubelet offers those classes as raw block
only. Clone, write, snapshot and fsck at 64 TiB in the engine are
in docs/SCALE.md (#92). bigalloc is mkfs.ext4.rs#12.

The first measurements, with v3.0.0, follow.

**mkfs.ext4.rs v3.0.0** (the formatter stormcos ships) on a sparse in-memory
device: 4 KiB blocks, lazy itable init, zeroed medium. Then `fsck::check`,
forced. The RSS includes the device's stored blocks.

| size | inode ratio | mkfs s | peak RSS | metadata written | fsck s | result |
|---|---|---|---|---|---|---|
| 1 TiB | default | 0.5 | 87 MiB | 18 MB | 0.6 | clean, 67 M inodes |
| 16 TiB | default | 3.8 | 1.3 GiB | 246 MB | 7.6 | clean, 268 M inodes |
| 64 TiB | default | 17 | 5.1 GiB | 1.04 GB | 31 | clean, 1.07 G inodes |
| 256 TiB | default | 43 | 17.6 GiB | 1.21 GB | 112 | **not clean: the inode count wraps to 16.7 M** (mkfs.ext4.rs#9) |
| 256 TiB | 1 MiB | 47 | 17.6 GiB | 1.21 GB | 113 | clean, 268 M inodes |
| 1 PiB | either | — | >32 GiB | — | — | **aborted: out of memory** (mkfs.ext4.rs#10) |

**Re-measured 2026-09-28 at mkfs.ext4.rs ac2479b** (main after mkfs.ext4.rs#10:
the format streams its group pass, so its memory no longer grows with the group
count; ships in 4.0.0). `tools/fs-scale` pins that commit until 4.0.0 is tagged.

| size | inode ratio | mkfs s | mkfs peak RSS | metadata written | fsck s | fsck peak RSS | result |
|---|---|---|---|---|---|---|---|
| 16 TiB | default | 3.5 | 0.24 GiB | 246 MB | 8.2 | 0.28 GiB | clean, 268 M inodes |
| 256 TiB | default | 39 | 1.15 GiB | 1.21 GB | 120 | 2.02 GiB | **not clean: inode count wraps** (mkfs.ext4.rs#9) |
| 256 TiB | 1 MiB | 42 | 1.15 GiB | 1.21 GB | 122 | 2.02 GiB | clean, 268 M inodes |
| 1 PiB | default | 154 | 4.57 GiB | 4.83 GB | — | — | format done, inode count wrapped (67 M = 8 per group, #9); **fsck aborts: one 32 GiB allocation** |
| 1 PiB | 1 MiB | 169 | 4.57 GiB | 4.83 GB | — | — | format done, 1.07 G inodes; **fsck aborts: one 32 GiB allocation** |

The mkfs RSS is almost all the test device holding what was written (4.5 GiB
at 1 PiB); mkfs.ext4.rs measures the formatter's own share at about 70 MiB there.
The 32 GiB allocation is exactly one bit per block for 2^38 blocks: fsck's
pass-1 block map (mkfs.ext4.rs#11), not the format.

**e2fsprogs 1.47.3 and xfsprogs 6.15** on sparse files. The build box's
scratch filesystem is ext4, so files stop at 16 TiB, and "16T" is 16 TiB less
1 MiB. The mke2fs times are inflated by that disk, an SMR drive shared with
every build.

| size | fs | mkfs s | written | check s | check RSS |
|---|---|---|---|---|---|
| 1 TiB | ext4 (mke2fs) | 74 | 18 MB | 0.6 | 24 MiB |
| 1 TiB | XFS | 8.5 | 537 MB | 0.1 | 16 MiB |
| 4 TiB | ext4 (mke2fs) | 120 | 60 MB | 1.0 | 50 MiB |
| 4 TiB | XFS | 7.3 | 2.0 GB | 4.4 | 16 MiB |
| 16 TiB | ext4 (mke2fs) | 334 | 230 MB | 4.5 | 170 MiB |
| 16 TiB | XFS | 17 | 2.0 GB | 0.7 | 16 MiB |

**What the numbers say:**
- **ext4 as a format holds up to 256 TiB.** Our fsck of an empty 256 TiB
  filesystem takes under two minutes, and e2fsck's RAM grows gently (170 MiB
  at 16 TiB).
- **The limits we hit are bugs in our tools, not in ext4.** The default
  inode count wraps at 256 TiB and above (mkfs.ext4.rs#9, P1). Format RAM grew
  about 8 KiB per block group (mkfs.ext4.rs#10, fixed: a 1 PiB format now takes
  under three minutes in bounded memory). fsck's block map is one bit per block,
  32 GiB at 1 PiB (mkfs.ext4.rs#11). None is a reason for XFS.
- **XFS formats faster and checks in constant RAM,** but writes about 10x
  more metadata at format. Nothing here forces it.
- **A single file stops at 16 TiB** in ext4 with 4 KiB blocks. Objects that
  large go to raw block volumes (`volumeMode: Block`, rustkube-node#67), which
  are needed regardless.

**Not measured yet:**
- **mount, fill and delete on a node:** clone, write, snapshot and fsck in the
  engine on emulated drives are in docs/SCALE.md (#92); a node mounting them
  over ublk is not measured.
- **bigalloc:** mkfs.ext4.rs has no cluster allocation (log_cluster_size is
  the block size), so it cannot be measured with our formatter.
- **1 PiB fsck with our tool:** waits for a mkfs.ext4.rs tag carrying #11's fix (above).

## Shared claims over NFS (#519)

ReadWriteMany claims of the `storm-nfs` class are nextnfs exports that
nextnfs-operator makes per claim (nextnfs-operator#17). Its CSI node plugin
(`nfsop csi-node`) mounts them into pods with `mount(2)`: NFSv4.1 over
RPC-over-TLS (`xprtsec=tls`). The node carries the client half:

- **the kernel's NFSv4.1 client and kTLS**: `nfs`, `nfsv4`, `sunrpc` and `tls`
  stay in the core modules image, and PID 1 loads `nfs`, `nfsv4` and `tls` at
  boot (modules-load.d). The release kernel must have `NFS_FS`, `NFS_V4` (with 4.1, checked in `nfsv4.ko`),
  `SUNRPC`, `NET_HANDSHAKE` and `TLS`
  (`deploy/kernel-requirements.txt`, checked when the modules image is built);
- **tlshd** (Fedora's `ktls-utils`, in the fedora image), the agent the
  kernel's TLS handshake upcall goes to. It runs as boot.d 20-fedora `tlshd` on
  the host network, because the plugin mounts from the node's network
  namespace. `/etc/tlshd.conf` trusts the node CA (`/data/stormcert/ca.crt`,
  mounted read-only), which signs the nextnfs servers' stormcert certificates.

No `mount.nfs4` helper is needed, since the plugin calls `mount(2)` itself. No
NFS server runs on the host: nextnfs serves from its own containers. Mounts are
runtime state only, so nothing writes the read-only root (#470).

## Protection information (#1016)

End-to-end T10 PI (host-made tags, checked by the controller and the drive) needs
a controller whose driver offers DIX. The image asks Broadcom's tri-mode HBAs for
it (`options mpi3mr prot_mask=0x77 prot_guard_mask=1`); SAS3 HBAs on `mpt3sas`
(HBA330, 9300) do DIF only. Which controller to choose, and how to tell on a node:
[HARDWARE.md](HARDWARE.md).

## Status / gaps

- ✅ Thin volumes, correct virtual sizes, exported and mounted at boot.
- ✅ **Install-time growth** (11.34): the data slab is laid last and grows in
  place into the disk (above). More drives join by stormdrive's enrol step;
  an opt-in automatic policy is stormdrive#42.
- ✅ **Pressure backstop:** stormblock#18 (add a slab at 80% used) is closed.
