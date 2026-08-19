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

### Verified on the bench, 2026-08-19

Tested in OVMF against systemd-boot from systemd 262~devel (`8e3d6dc`), with
`scripts/xbootldr-probe.sh`. Two Type 1 entries, one on the ESP as a control
and one on the partition under test:

| Layout | Control (ESP) | Probe (XBOOTLDR) |
|---|---|---|
| ESP + XBOOTLDR as a **real, non-overlapping** GPT partition | found | **found** |
| ESP + XBOOTLDR **aliasing** LBAs also claimed by another partition | found | **not found** |

**Result 1: the intended shape works.** An unmodified systemd-boot boots
entries that live on a second GPT partition, not on the ESP.

**Result 2: GPT aliasing does not work, and the source says why.** The tempting
trick — declare a GPT entry covering the same bytes as a volume inside the slab,
so firmware sees a partition and stormblock sees a volume — is dead.
`try_gpt()` in `src/boot/part-discovery.c` does *not* check for overlap; it
skips only entries where `EndingLBA < StartingLBA`. So systemd-boot matched our
entry and built a device path for it. The failure is one step later, in
`partition_open()`:

```c
err = find_device(type, device, &partition_path);
...
err = BS->LocateDevicePath(MAKE_GUID_PTR(EFI_BLOCK_IO_PROTOCOL), &dp, &new_device);
```

which needs **firmware** to have published a handle for that partition — and it
had not. (I did not isolate whether OVMF's partition driver declined to publish
the overlapping partition or the FAT driver declined to bind it; either way it
is firmware behaviour, not systemd-boot's.) That is the worse of the two
failure modes: it makes the trick depend on each vendor's firmware, so it could
never be relied on portably even where it happened to work.

### And why a UEFI driver does not rescue it

`src/boot/drivers.c` does load EFI drivers — from
`\EFI\systemd\drivers\*x64.efi` on the ESP it was itself loaded from — and then
calls `reconnect_all_drivers()`, which is `LocateHandleBuffer(AllHandles)` plus
a recursive `ConnectController` on every handle. So a stormblock UEFI driver
*would* load and *would* get its devices connected.

It still would not be found. `find_device()` never enumerates handles looking
for a filesystem. It takes its own ESP's device path, chops off the last
`MEDIA_HARDDRIVE_DP` node to get the **parent physical disk**, and parses *that
disk's* GPT for the type GUID. A device published by a driver is not a
partition entry in that disk's GPT, so no amount of driver work puts it in
scope.

**Conclusion: with an unmodified systemd-boot, the boot partition must be a
real, non-overlapping GPT partition on the same physical disk as the ESP.**
That is not a limitation to work around — it removes the entire pre-boot
stormblock reader from the design.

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

## Recommendation, after the bench results

The pre-boot reader is **not needed at all.** The bench result inverts the
design in the platform's favour:

```
p1  ESP        tiny FAT — systemd-boot only
p2  XBOOTLDR   real GPT partition, FAT — /EFI/Linux/*.efi (signed UKIs)
p3  stormblock slab — root, image store, var, containers, pallets, PVCs
```

1. **Keep systemd-boot, unmodified.** No GRUB, no loader fork, no UEFI driver,
   no pre-boot stormblock code, and therefore **no frozen on-disk format
   contract for boot at all.** The concern raised two revisions ago disappears
   rather than being mitigated.
2. **p2 is a real partition, disjoint from the slab.** stormblock still owns
   the region — it is a contiguous, sealed extent range it writes and can
   snapshot and RAID-1 — but it lives *beside* the slab rather than inside the
   GEM, so firmware sees an ordinary FAT partition and publishes a handle for
   it. Non-overlapping is the hard requirement.
3. **Ship UKIs into p2**, signed. Kernel + initramfs + cmdline as one signed
   artifact, and the initramfs comes under signature for the first time.
4. **A/B lives inside p2, not in the partition table.** `try_gpt()` returns the
   *first* matching type GUID, so a second XBOOTLDR partition would simply never
   be seen. Ship two UKIs in `/EFI/Linux/` instead and use systemd-boot's
   existing automatic boot assessment (boot counting) for rollback — which is
   better than a hand-rolled generation counter, because it is already written.
5. **Keep shim** for Secure Boot; that is a cost of Secure Boot, not of the
   loader choice.

### What survives of the catalog

The catalog idea stands, but it moves **behind the kernel**. Nothing pre-boot
reads it, so it is not a frozen contract with a pre-kernel consumer — it is
ordinary stormblock metadata read by the initramfs and upwards: root, image
store, writable volumes, pallets, application data PVCs. That is where it was
always most useful, and it is now free to evolve.

## Boot code forever vs. a unified update mechanism

The first draft of this document called "files in a FAT partition" a small,
honest cost. That was one-sided. The real objection is not aesthetic — it is
that a node would then have **two update mechanisms**, and the exception would
sit at the highest-consequence point in the system:

| | Everything else | Boot chain, as files in FAT |
|---|---|---|
| Publish | golden, extract-once | write files into a mounted filesystem |
| Activate | CoW clone + swap | in-place file replacement |
| Atomicity | pointer change | partial writes are possible |
| Rollback | the snapshot is still there | put the old files back |
| Assimilation | mirror the volume | special-case: copy files |

A platform whose thesis is "everything is stormblock" having exactly one
exception is a smell; having that exception be the component whose failure mode
is a truck roll is worse. That argument is stronger than the one I made against
it.

### The bench collapses most of the tension

Because **A/B by GPT type-GUID flip works** (verified above), there is a third
option between "files in FAT" and "own the loader":

| Option | Boot code | Publish | Activate | Rollback |
|---|---|---|---|---|
| 1. Files in FAT | none | edit files in place | — | restore files |
| **2. Whole-region image + type flip** | **none** | **write image to inactive slot** | **flip one GPT type GUID** | **flip it back** |
| 3. Own the loader | forever | clone a golden | volume swap | snapshot |

**Option 2 is the recommendation.** Its shape is the same as everything else on
the node — whole-image publish, atomic pointer activation, pointer rollback —
without a line of boot code:

- Two slots, only one wearing the XBOOTLDR type GUID at a time. The other wears
  an inert vendor GUID nothing scans.
- "Update the kernel" writes a **block-level region image** into the inactive
  slot. Not file edits — the same materialisation any other volume gets.
- "Activate" rewrites one type GUID (two entries plus CRCs, primary and backup
  GPT). Small, well understood, and recoverable from the backup GPT.
- Assimilation mirrors the region as blocks, like anything else. No special case.

What option 3 would still buy is replacing a GPT type GUID with a stormblock
volume reference as the activation pointer.

### Re-weighing option 3: the cost is position, not size

"Boot code forever" overstated the maintenance burden, and the CoW interface is
the reason. It is small:

```
open(pointer to image on disk) -> a mapped drive
seek / read / write
  read  : look up the extent, redirect, return bytes        — remap only
  write : determine whether the extent already exists here,
          allocate if not, then write
```

The boot path needs **only the read half** — remap and return. No allocation, no
existence determination, no write path at all. That is a few hundred lines, and
it is the same logic the initramfs already runs, so it is shared code rather
than new code.

So the honest cost of option 3 is not line count. It is **position in the
stack**: it is the component whose bugs brick nodes, it must be debugged in the
field without a shell, and it owns the shim signing chain across firmware
quirks. Small code in that position still costs more than large code anywhere
else. Option 2 remains the recommendation — but on those grounds, not on
"it's a lot of code", which was wrong.

### One untested path that could change this

There is a route to a CoW-backed boot volume that does **not** require owning a
loader, and this document has not tested it: UEFI processes `Driver####` /
`DriverOrder` variables *before* `BootOrder`. So firmware could load a
stormblock CoW driver from the ESP, that driver publishes a block device with a
FAT volume on it, and a `Boot####` entry points directly at that device —
letting firmware's own boot manager start systemd-boot *from* the CoW volume.
This sidesteps `find_device()` entirely, because XBOOTLDR discovery is never
involved.

Whether real firmware cooperates is exactly the kind of thing this document has
already been wrong about once, so it is recorded as **untested** and worth a
bench run before it influences anything.

### Built: `stormuefi`

The reader that path needs now exists — **[stormuefi](https://github.com/glennswest/stormuefi)**,
a `no_std` descriptor + extent-map reader plus a UEFI binary, verified under
OVMF resolving a deliberately discontiguous asset across two extents and
reading its content back through the map.

It is an *application* today; publishing the mapped assets as
`EFI_BLOCK_IO_PROTOCOL` handles is what turns it into the driver the
`Driver####` path needs, and that is the next step there.

stormuefi keeps kernel, initramfs and boot config as **independent assets**, so
boot possibilities are an N×M matrix selected by a `BootConfig` pointer rather
than one fused artifact per combination. That is in direct tension with the
signed-UKI recommendation above: splitting them means each part can be signed
but **the combination is not**. Reconcilable — sign the boot config and have it
carry each named asset's digest, or fuse the chosen combination into a UKI at
build time — but it is an open decision, recorded in stormuefi's README.


### Sparse partitions are free

Firmware reads LBAs. It neither knows nor cares whether the backing store has
densely allocated them — the only requirement is that the bytes it reads are
the right ones. So the boot slots can be **declared generously and cost only
what is written**: a thin/CoW-backed region, sparse on disk, sized for headroom
rather than for today's 25 MB UKI. (Reasoned, not benched — but it follows from
firmware doing nothing but block reads.)

### Leaving out the filesystem does not work

Tested: a raw PE written straight into an XBOOTLDR partition at offset 0, no
filesystem at all. systemd-boot found **nothing** — only the ESP control entry
appeared. `partition_open()` ends in `open_volume()`, which needs an
`EFI_SIMPLE_FILE_SYSTEM_PROTOCOL`; and `/loader/entries` and `/EFI/Linux` are
read as directories. No filesystem, no entries.

Keeping FAT is the right call anyway. It costs a boot sector and a couple of
allocation tables — a few KB against a 25 MB UKI — so dropping it saves nothing
worth the unmodified loader. And FAT here is not the kind of legacy Rule 1
targets: UEFI is a **kept contract** under Rule 2, and UEFI mandates FAT. This
is the contract boundary doing its job.

Open: whether the diskless/network-boot floor is built now or later, and
whether verity on the root volume lands with this work or after it.
