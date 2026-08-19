# The floor — getting the boot chain into stormblock

**Status: design, 2026-08-19. Nothing here is implemented.** Recommendations
are marked as such; the decisions are not made.

Goal: **kernel and initramfs become CoW volumes like everything else**, leaving
only an irreducible floor outside stormblock. Companion to
[RUNTIME.md](RUNTIME.md).

## First, a correction worth having

**stormcos does not use GRUB today.** Release `stormcos-2026-08-19-a0791bd4`
boots **systemd-boot** — `EFI/BOOT/BOOTX64.EFI` with `loader/loader.conf` and
`loader/entries/stormcos.conf`. So "teach GRUB about stormblock" would mean
*introducing* GRUB in order to extend it, and GRUB is the largest piece of C
legacy available to adopt at exactly the moment Rule 1 says stop inheriting
legacy.

That does not settle it — Secure Boot is a real argument in GRUB's favour, see
below — but the question should be framed as "which loader", not "how do we
extend the one we have".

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

That asymmetry is the recommendation: **write the loader in Rust and share the
reader with stormblock.** It also satisfies Rule 3, drops GRUB rather than
adopting it, and keeps the floor small enough to audit.

Either way, note what has been signed up for: **the on-disk format becomes a
frozen, multi-consumer contract** with a pre-kernel reader. It needs an explicit
version field and a compatibility policy from day one — a loader that cannot
read a newer slab must fail legibly, not wrongly.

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

1. **Do not adopt GRUB.** Introducing it to extend it trades a shared Rust
   format reader for a permanently-forked C one, at the moment the platform is
   trying to shed legacy.
2. **Write a Rust UEFI loader** sharing the extent-map reader crate with
   stormblock — one implementation, two targets.
3. **Ship the boot volume as a signed UKI**, so the loader needs no filesystem
   code and kernel + initramfs + cmdline are covered by one signature.
4. **Keep shim** for Secure Boot; that is a cost of Secure Boot, not of the
   loader choice.
5. **Version the on-disk format explicitly** before there are two readers of it.

Open: whether the diskless/network-boot floor is built now or later, and
whether verity on the root volume lands with this work or after it.
