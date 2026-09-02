# The boot chain

**Status: built and proven, 2026-08-20.** Linux boots out of a stormblock
pallet, falls back when an upgrade fails verification, and fails over to a
cloned pallet on another drive. All three verified under OVMF against images
`stormblock image build` produced — see
[stormuefi](https://github.com/glennswest/stormuefi)'s `scripts/`.

Companion to [pallets.md in stormblock](https://github.com/glennswest/stormblock/blob/main/docs/pallets.md),
which specifies what a pallet is.

## What actually boots

```
firmware
  └── ESP (FAT)          shim + stormuefi.efi — the floor, and all of it
       └── stormuefi     finds pallets, verifies, picks one by its ladder
            ├── kernel   -> LoadImage from a memory buffer (the EFI stub is a PE)
            ├── cmdline  -> LoadedImage->LoadOptions, as UTF-16
            └── initfs   -> EFI_LOAD_FILE2_PROTOCOL, LINUX_EFI_INITRD_MEDIA_GUID
                 ExitBootServices      ← published protocols end here
kernel + initial userspace
  └── stormblock → sbregistry → stormpump
```

**There is no second boot loader.** stormuefi *is* what firmware loads, and it
hands the machine to Linux directly. No systemd-boot, no GRUB, no chainload.

**No filesystem is touched before the kernel** — every member is read through
the pallet's extent map, and the ext4 inside a member is read by stormuefi's own
linked copy of `mkfs-ext4`'s reader. FAT exists only so firmware can open
`stormuefi.efi`, which is a UEFI requirement rather than a choice.

## Updates and fallback

Both proven, not designed-and-hoped:

**An update is a new pallet beside the running one.** Publishing never
overwrites what is in use, so the previous pallet is intact by construction
rather than by policy. `priority`, `tries_left` and `successful` in each
pallet's GPT attribute bits are the ladder; stormuefi walks it highest-first.

```
    trying stormcos-boot v2 (pri 15)
      REJECTED (DigestMismatch) — FALLING BACK
    trying stormcos-boot v1 (pri 14)
      VERIFIED — manifest and every member
      SELECTED stormcos-boot v1
>>> STORMUEFI-BOOT-COMPLETE <<<
```

The command line carries the pallet name, so *which* pallet booted is confirmed
by the running kernel rather than inferred from the loader's own log.

**A drive failure costs a boot attempt, not the machine.** Clone the boot pallet
and the ESP to a second drive and each drive carries a complete bootable stack.
With the first drive's kernel corrupted, stormuefi falls through to the clone and
boots it. No mirrored boot device, no BIOS RAID, no loader that has to understand
RAID to find its own kernel.

## The benched facts

These came from OVMF runs against systemd-boot 262~devel and remain true whoever
the loader is. They are why the chain looks as it does.

| | Result |
|---|---|
| A partition firmware must see has to be **real and non-overlapping** | Aliasing a range another partition claims gets **no handle** — and the refusal is the *firmware's*, so it would not be portable even where it appeared to work |
| Anything **firmware opens directly** needs a filesystem | A raw image at partition offset 0 yields nothing: `partition_open()` ends in `open_volume()`, which requires `EFI_SIMPLE_FILE_SYSTEM_PROTOCOL` |
| Only the **first** type-GUID match is visible | `try_gpt()` returns the first match, so A/B can never be two partitions of the same type |
| A/B by type-GUID flip **works** | Verified both directions — though it is not what we ended up needing |
| **Sparse costs nothing** | Firmware issues block reads and is indifferent to whether the backing store densely allocated them |

## What was superseded, and why

Recording this because the reasoning was sound given what was known, and because
someone will otherwise re-derive it.

**"Keep systemd-boot, put UKIs on an XBOOTLDR partition."** Reasonable while
stormuefi was only a *reader*. Once it could load a kernel from a memory buffer,
systemd-boot had nothing left to do — it would have been a second loader parsing
a second on-disk convention to reach the same bytes.

**"A/B by flipping the XBOOTLDR type GUID between two partitions."** Benched and
working, but it duplicates a ladder the pallet format already has in its
attribute bits, and that one filters by kind and survives being read from
firmware *and* from the running system. Two mechanisms for one job.

**"Bench whether `Driver####`/`Boot####` lets firmware boot systemd-boot from a
driver-published volume."** Moot. It existed to get a CoW-backed volume in front
of systemd-boot; with systemd-boot gone there is nothing to put in front of.

**"Signed UKI so kernel, initramfs and cmdline are one signed artifact."** The
goal was right and the mechanism was not needed: a **pallet** names its members
by digest, so signing the pallet covers the combination without fusing anything.
That keeps the members separately addressable — which is what lets stormuefi
publish each as its own block device.

## Booting the same image over NVMe/TCP

**Status: served and verified, 2026-09-02. Moved off the build box the same
day.** The image a node would boot from its own disk is served whole from
**`forge.g16.lo`**, and boot media exists that attaches it. No node has been
booted from it yet.

> **The existing media points at a portal that is gone.** It was built with
> `rd.stormblock.portal=192.168.8.150` (`dev.g8.lo`) baked into the command
> line, and `dev` no longer serves — its `stormblock-serve` and `sbregistry`
> were removed on 2026-09-02, because a box that compiles should not also be
> the thing nodes fetch from. **That media must be rebuilt** against the portal
> below before it will boot. See [FORGE.md](FORGE.md).

Nothing about the image changes. `stormcos-sno-10.20.img` is the ordinary
whole-disk golden — GPT, an ESP, `kernel1`/`system1`/`kube1`/`data1`, and the
two slabs — and the serving engine simply opens it as **its drive**, so the
namespace a node attaches is that disk, byte for byte. It is not copied into a
volume and there is no slab inside a volume inside a slab: a netbooting node
opens the namespace exactly the way a local node opens `/dev/sda`.

```
forge.g16.lo    192.168.8.151 (mgmt)  ·  192.168.31.202 (g16, jumbo, 9000)
  stormblock-serve.service        the image IS the drive it serves
    drive   /srv/goldens/stormcos-sno-10.20.img   (a copy of the build output, on NVMe)
    nvme    0.0.0.0:4420  nqn.2026-09.lo.g8:stormcos  nsid 1  = the whole 32 GB disk
    api     :9090
  sbregistry.service              the pallet/stack view of it, :5100 — owns no storage
```

Nodes attach over the **g16 leg**, `192.168.31.202` — the fabric they live on,
reached over a ConnectX-5 on `dsw1 ethernet1/1/51` at MTU 9000. The `192.168.8`
leg is management only.

The node's side is one UKI on one ESP: EFI stub + kernel + initramfs + a
command line with the portal baked in, at the removable-media path
`/EFI/BOOT/BOOTX64.EFI`, so firmware boots it with no NVRAM entry.

```
rd.stormblock.portal=192.168.31.202 rd.stormblock.port=4420
rd.stormblock.nqn=nqn.2026-09.lo.g8:stormcos rd.stormblock.nsid=1
stormblock.volume=stormpump rd.stormblock.mount=<the same list the local cmdline carries>
```

`stormnetboot-init` hands that to `stormblock boot-local --slab
nvme-tcp://…?nsid=1 --volume stormpump`, which finds the system slab in the
namespace and exports the erofs root as `/dev/ublkb0`. The only difference from
a local boot is which device the slab arrived on.

**Verified:** the 32 GB namespace reads back byte-identical to the build output
over NVMe/TCP (`sha256 d906c0e4…`), and all four pallets enumerate through it.
That verification was done against `dev.g8.lo`; the golden now on forge is the
same bytes (`d906c0e4…`, checked on both hosts before dev was retired), but
**the namespace has not been re-read over the wire from forge.**

**Not verified:** no machine has booted from the media, and
`stormnetboot-init` does not yet act on `rd.stormblock.mount`
([stormnetboot#1](https://github.com/glennswest/stormnetboot/issues/1)) — it
exports and mounts the root and nothing else, so a node that boots this way
comes up on `stormpump` with all 43 service volumes unmounted. The command line carries the list
regardless, so the media needs no rebuild when the initramfs learns to read it.

## Still open

- **Signature verification.** Members are digest-checked against a manifest;
  nothing yet verifies a *signature* over that manifest. The format reserves
  `manifest_digest` as the signed quantity, so adding it changes no layout —
  what is missing is an algorithm and key handling.
- **A mounted initfs.** The initfs is still a cpio inside an ext4 member, so the
  kernel unpacks it — the pattern this design exists to avoid, arriving at the
  last moment before userspace. Fixing it means the kernel mounting a member
  directly, which needs
  [stormblock#58](https://github.com/glennswest/stormblock/issues/58).
- **Secure Boot.** `LoadImage` from a buffer goes through the same image
  verification policy as from a file, so a signed kernel is verified by firmware
  and an unsigned one is refused — correct, and it means the kernel member needs
  signing independently of the pallet's digest. shim stays a cost of Secure Boot
  rather than of the loader choice.
- **Diskless boot without media of any kind.** The NVMe/TCP path below still
  needs an ESP to hold the UKI — a USB stick or an SSD, one partition. Removing
  even that means UEFI HTTP Boot or a BMC's virtual media handing the machine
  the same UKI, which is `stormnetboot-server`'s job and is not wired up here.
