# The floor — getting the boot chain into stormblock

**Status: design, 2026-08-19. Nothing here is implemented.** Recommendations
are marked as such; the decisions are not made.

Goal: **kernel and initramfs become CoW volumes like everything else**, leaving
only an irreducible floor outside stormblock. Companion to
[RUNTIME.md](RUNTIME.md).

## Decided: systemd-boot stays

stormcos already boots **systemd-boot** — release
`stormcos-2026-08-19-a0791bd4` ships `EFI/BOOT/BOOTX64.EFI` with
`loader/loader.conf` and `loader/entries/stormcos.conf`. GRUB is not in the
picture and is not being introduced; "teach GRUB about stormblock" would have
meant adopting the largest available piece of C legacy at the moment Rule 1
says stop inheriting legacy.

**We do not modify the boot loader at all.** What gets built is a small
stormblock reader beside it.

## What the loader actually has to do

Much less than a general filesystem driver. To boot, it must:

1. Find the slab (a partition or whole disk)
2. Read stormblock metadata and resolve a **named volume → extent list**
3. Read bytes through that extent map
4. Load the kernel and initramfs, set up boot params, `ExitBootServices`, jump

That is **the read path only, and a thin slice of it**: no CoW allocation, no
writes, no snapshot logic, no GC, no RAID reconstruction (read one good leg and
stop). Bounded work, and the same shape whether the loader is GRUB, systemd-boot
plus a driver, or something written for the job.

## The decisive argument: one format reader or two

Whatever the loader is, teaching it stormblock creates a **second consumer of
the on-disk format that runs before the kernel exists**. The question is
whether that consumer shares code with the engine or reimplements it.

- **Rust UEFI loader** → the extent-map reader is a crate compiled for two
  targets (`x86_64-unknown-uefi` and the host). One implementation, one set of
  format bugs, changes land in both places at once.
- **GRUB** → the format reader is written a second time, in C, in another
  project's build system, and must stay bit-compatible with the Rust engine
  **forever**. Every format change becomes a two-implementation migration, and
  the failure mode of drift is "the node does not boot".

That asymmetry says: **write it in Rust and share the reader with stormblock.**
It satisfies Rule 3 and keeps the floor small enough to audit.

But the next section shrinks the problem far enough that the argument almost
stops mattering — because the pre-kernel reader stops being a format reader at
all.

## The minimal reader: presets, not a format

The pre-boot code does not need to understand stormblock. It needs to **pick
from a small set of preset mappings** — one for the kernel, one for the
initramfs, or one for a combined UKI.

That is the whole requirement, and it collapses the design. Three levels of
minimality, cheapest last:

| Level | What the reader parses | Cost |
|---|---|---|
| Full reader | GEM, `volumes.dat`, thin mapping, name resolution | the entire on-disk format, frozen forever |
| Boot descriptor + extent lists | one small struct; extents pre-flattened | moderate |
| **Boot descriptor + contiguous presets** | one small struct: `(offset, length)` per entry | **a few hundred lines** |

Take the third. Boot volumes are tiny and sealed — 16 MB `vmlinuz` plus 5 MB
initramfs today, or one ~25 MB UKI — so requiring the allocator to place *these*
volumes contiguously costs nothing. Then a "mount" is literally an offset and a
length, and the reader is arithmetic plus a block read.

### Why this matters more than it looks

It **dissolves the frozen-contract problem** raised above. The pre-kernel
consumer no longer reads stormblock's format — it reads a descriptor that
stormblock *writes*. So:

- The GEM, thin mapping and volume metadata stay **free to evolve**. No second
  implementation to keep in sync, no format change that risks an unbootable node.
- The only frozen surface is a small, deliberately boring struct: magic,
  version, and a table of entries. That is a contract worth freezing.

### The catalog: one descriptor for everything

The presets generalise. Rather than a boot-only descriptor, make it a **catalog
volume** — a data volume whose whole job is to say where assets are:

```
catalog (found at a known location)
  ├── kernel        → offset, length, digest
  ├── initramfs     → offset, length, digest      (or one UKI entry replacing both)
  ├── root          → volume id
  ├── image store   → volume id
  ├── var, containers → volume ids
  ├── pallets       → volume ids
  └── app data PVCs → volume ids
```

Now every layer uses one mechanism to answer "where is X":

| Consumer | Reads the catalog for |
|---|---|
| Pre-boot reader | kernel / initramfs / UKI — by offset, no format knowledge |
| initramfs | root, image store, writable volumes — by volume id |
| stormboot / stormpump | pallets |
| applications | their data PVCs |

Find one thing, and everything else is an entry in it. The catalog is itself
just a stormblock volume, so it is versioned, snapshotted and replicated like
any other.

### What this requires of stormblock

Three constraints, all small, all worth stating before code:

1. **Sealed extents.** A volume referenced by the catalog must be immutable and
   never relocated or garbage-collected while referenced. This is the golden
   property sbregistry already has, applied to boot assets — so it is a reuse,
   not a new concept.
2. **A/B slots and a generation counter.** Publishing a new kernel must be
   atomic and rollback must be a pointer change. Two catalog slots with a
   generation counter is the standard superblock answer; boot the higher valid
   generation.
3. **RAID: physical offsets on one leg.** The reader has no business
   reconstructing anything. Store offsets per leg and read one good leg; a
   read-only consumer needs nothing more.

### Where the descriptor lives

Fixed and findable without parsing anything: a superblock at a known LBA of the
stormblock partition, or its own small GPT partition. The second is easier to
inspect and harder to lose; the first costs no partition. Undecided.

## The simplification: make the volume *be* a UKI

The loader needs a filesystem driver only if it has to find *files* inside the
volume. It does not have to.

A **Unified Kernel Image** is a single PE binary bundling kernel, initramfs and
command line. If the boot volume's contents are literally that binary, the
loader's job collapses to:

```
resolve volume name → extent list → read contiguous bytes → that is the UKI → execute
```

**No erofs driver, no filesystem code at all in the floor.** This is the
cleanest way to get "initramfs is just another CoW volume", because the
initramfs stops being a file that must be located and becomes a byte range that
is already accounted for.

Three things fall out of it:

- **Signing gets simpler and stronger.** A UKI is signed as a unit, so kernel,
  initramfs *and* cmdline are covered by one signature. Today the initramfs is
  unverified — and it is the component that carries stormblock and opens the
  slab, which is the most security-relevant code in the boot path.
- **It closes part of an audited gap.** The README's "immutable + verified" rule
  currently does not hold: no dm-verity, no signature verification on-node. A
  signed UKI plus verity on the root volume is a concrete way to make it true,
  rather than a fourth restatement of the intent.
- **Rollback is a volume swap.** Boot version N-1 by pointing at another volume;
  no file shuffling on a FAT partition.

## How it attaches to an unmodified systemd-boot

The Boot Loader Specification already has the hook, because "the boot partition
is not the ESP" is a case it was written for. A conforming loader scans **both
the ESP and XBOOTLDR**, merging the results:

> "The primary place for such unified images is the `/EFI/Linux/` directory in
> `$BOOT`. Boot loaders should also look in the `/EFI/Linux/` of the ESP" — and
> for Type 1 entries, "a boot loader should enumerate both directories and
> present a merged list".

So the intended shape is:

```
firmware
  → ESP (tiny FAT): systemd-boot + our stormblock UEFI driver
  → driver publishes the sealed boot volume as a block device
  → systemd-boot finds /EFI/Linux/<uki>.efi on it and boots
```

systemd-boot is untouched, and the UKI lives in a stormblock CoW volume. The
driver is the "minimal stormblock" above: read the catalog, expose one preset.
If the published volume carries a FAT filesystem, firmware's own FAT driver
does the rest and **we ship no filesystem code whatsoever** — the volume is
read-only and tiny, so FAT costs nothing.

⚠️ **One thing to verify on the bench.** XBOOTLDR is normally identified by GPT
partition type GUID on the same disk as the ESP, and it is not established that
systemd-boot's discovery accepts a volume published by a UEFI driver rather than
found as a GPT partition. That is a 30-minute experiment in OVMF — and the
builder VM already has `qemu-img`, `qemu-nbd` and the artifacts to try it
against. Do that before committing to the design; the fallback (a small
chainload stub that loads the UKI directly) is well understood but gives up the
"unmodified loader" property.

## How small can the floor get

UEFI firmware is only guaranteed to read FAT, and UEFI is a kept contract
(Rule 2) — firmware has to be able to boot us. So on a disk-booting node the
floor is realistically **an ESP containing exactly one binary**.

But that is a large reduction from today:

| | Today | Proposed |
|---|---|---|
| ESP contents | systemd-boot + `vmlinuz` (16 MB) + `initramfs.img` (5 MB) + loader config | one loader binary |
| ESP size | 256 MB | small enough to stop mattering |
| In stormblock | root, image store, `/var`, `/var/lib/containers` | all of that **plus kernel, initramfs, cmdline** |
| Updating the kernel | write files to a FAT partition | publish a new volume |

Below that, the floor only shrinks by leaving the disk entirely — network boot
(firmware fetches the loader over PXE/HTTP), or a stormblock UEFI driver in
firmware. Both are real options for diskless nodes and neither is needed to
start.

## The Secure Boot cost, stated honestly

This is the strongest argument for GRUB and should not be waved away: GRUB
arrives with the shim/vendor-signing ecosystem already solved, and a custom
loader does not.

The path for a custom loader is the one other distributions already walk:
**shim (Microsoft-signed) → our Rust loader (signed with our key) → signed
UKI**. It works, it is well-trodden, and the key infrastructure is partly in
place — the driver pipeline already MOK-signs kernel modules, so there is a
signing story to extend rather than invent.

The honest cost is that shim itself is another C component in the floor, and it
is not optional under Secure Boot regardless of which loader sits behind it. So
Secure Boot argues for *keeping shim*, not for adopting GRUB.

## What this does to the initramfs

If the loader has already read stormblock, the initramfs no longer has to
*discover* anything — the loader can hand forward the slab identity and the
resolved volume rather than making the initramfs repeat the search from the
kernel command line.

It does not disappear, though, and it is worth being precise about why: the
loader's read path is **firmware-side**, and what the running system needs is a
**kernel-side** block device. Something still has to bring up ublk and export
the volumes to the kernel after `ExitBootServices`. So the initramfs shrinks to
that job and stops owning discovery.

Which sharpens the second hazard from RUNTIME.md rather than removing it:
today's init runs `stormblock boot-local` in the background and then
`exec switch_root`, freeing the initramfs out from under the process serving
the root. Making the initramfs a CoW volume does not fix that — it makes the
engine's survival across the pivot more load-bearing, because more depends on
it. That decision is still owed.

## Recommendation

1. **Keep systemd-boot, unmodified.** No GRUB, no loader fork.
2. **Build a minimal stormblock as a Rust UEFI driver** — not a format reader.
   It finds the catalog and exposes preset `(offset, length)` mappings as block
   devices. A few hundred lines, and the stormblock format stays free to evolve
   because the driver never parses it.
3. **Ship the boot volume as a signed UKI**, so kernel + initramfs + cmdline are
   one signed artifact and the floor carries no filesystem code.
4. **Freeze only the catalog struct** — magic, version, entry table — and give
   it a compatibility policy. Not the on-disk format.
5. **Give stormblock sealed extents, A/B catalog slots with a generation
   counter, and per-leg offsets.** All three are prerequisites, all three are
   small.
6. **Keep shim** for Secure Boot; that is a cost of Secure Boot, not of the
   loader choice.

**First actionable step:** the OVMF experiment above — does an unmodified
systemd-boot discover a UKI on a driver-published volume? Everything else in
this document is shaped by that answer, and it is cheap to get.

Open: where the catalog lives (superblock at a known LBA vs its own small GPT
partition), whether the diskless/network-boot floor is built now or later, and
whether verity on the root volume lands with this work or after it.
