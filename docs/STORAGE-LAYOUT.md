# Install-time storage layout (#902)

**Owner, 2026-11-10:** format the drives at install; make the boot redundant
across the drives; the same region on every drive; stormraid across all of
them. "Mirror system on all drives, and parity p=1. Note this should be
selectable options."

Until now an install lays **one drive**: stormblock's flow-over writes the
system slab first at a fixed size and the data slab after it, growing into the
rest of that drive (docs/STORAGE.md, *Disk layout today*). Any other drive
stays empty until someone enrols it. This page is the contract for the
layout that replaces it: what install-config says, the order of the steps, and
who does each.

## The layout, per node

Every selected drive gets the same three regions, **at the same offsets and of
the same sizes** (the smallest drive sets the data region's size):

```text
drive k:  | ESP | boot pallets | system region      | data region .................... |
          |  same on every drive, a full copy      | one member of the stormraid set |
```

| region | on each drive | across the drives |
|---|---|---|
| ESP + boot pallets | stormuefi, the loader's pallets (kernel, initramfs, command line) | a full copy on every drive. Firmware has a boot entry for each ESP, and the loader takes the next copy when one fails to verify |
| system region | the system slab | **mirrored N ways** (`system_mirror`, default every drive): each system volume has a leg on each drive (stormblock's per-volume `mirror:N`, failure domain the drive), so any one drive holds a whole system |
| data region | the rest of the drive, one stormraid member | **one stormraid set** (`data_raid`, default parity 1) holding the data slab, which grows into the set |

So any drive can boot the node, and the node keeps its data through the loss
of `parity` drives.

**Degenerate cases.** With one drive: no mirror, and no set; the data slab is
the data region itself, as today. With two drives and parity 1: the set is two
members, a mirror in effect. A data region on a drive smaller than the others
is cut to the smallest; the difference is left unused and said.

## An SSD beside a spinning system drive: the fast tier (#1039)

The X9 blades have one SATA SSD and one SATA SMR HDD. SATA takes no PI, and
mirroring the OS onto an SMR drive makes the OS wait on it, so the defaults
above don't fit them. Owner's rule (stormblock#672):
- **Both halves on the HDD.** stormblock's `/init` (v24.30.0) does this by
  itself when the node has a rotating drive, and says the SSD is `left for
  the fast tier`. A blade's install-config has **no `storage:` section**.
- **The SSD becomes an empty `fast` data slab,** enrolled by stormdrive's
  DrivePolicy (`drives.systemDrive: rotating`, `enroll: {role: data, tier:
  fast}`, stormdrive#157). It ships as
  `84-drivepolicy-ssd-fast.yaml` and names no node: stormdrive takes a policy
  scoped by `drives.systemDrive` and `drives.kinds` alone (stormdrive#162). A
  node whose system is on an SSD selects nothing. `EnsureExists`, so a site may
  set `dryRun` or delete it.
- **Only what asks for it lands there.** `fast` is not in the engine's shared
  tier chain, so a default claim stays on the system drive's data slab. A
  claim of class **`stormblock-fast`** (`tier: fast`, `45-storageclass.yaml`)
  goes to the SSD (the kubelet sends the tier on the clone from
  rustkube-node#400). On a node with no fast slab it falls back to the shared
  tiers like any claim.

## install-config: `storage:`

Read by the initramfs on an install claim (it already writes install-config to
`/state/config/install-config.yaml`, #604). Every key is optional; an absent
section is the defaults below. storminstall writes it, and the console offers
the same choices.

```yaml
storage:
  drives: all                 # all (default) | [<serial or bay>, ...]
  format:
    block_size: 4096          # bytes per logical block
    protection: type1         # none | type1 | type2 (T10 PI)
    method: auto              # auto (default) | fast | full | none
  system_mirror: all          # all (default) | <N> | 1
  system_size: release        # release (default: sized by the release) | <bytes, e.g. 128Gi>
  data_raid:                  # or `none`: a data slab per drive, no set
    parity: 1                 # 1 (default) | 0 | 2
    spares: 0
```

- `drives: all` means every drive the survey finds, except a drive that holds
  a stormcos install of another node or a foreign partition table. Those are
  refused by name, not taken; a list names them to take them anyway.
- `format.method: auto` tries the drive's fast format first: a sector-size or
  PI change with no media write (SBC FFMT). It falls back to a full FORMAT UNIT,
  which takes hours on a 10 TB HDD. It says which it used, with an ETA. `none`
  skips the step for drives already at the wanted format.
- `system_mirror: <N>` takes the first N selected drives (by bay, then
  serial). The rest carry the ESP and boot pallets but no system leg.
- `data_raid.parity: 0` is a set with no parity (striped), which loses
  everything with one drive. It is never the default.

## The order of the steps

| # | step | where | who |
|---|---|---|---|
| 1 | read `storage:` from the install claim's install-config; select the drives; refuse what must not be taken, by name | initramfs `/init` | stormblock |
| 2 | **format** every selected drive to `block_size` + `protection`: fast format, else full; say which, with an ETA | initramfs, a static tool the initramfs carries | stormdrive (the SCSI/NVMe format code, as a CLI without Kubernetes), called by stormblock |
| 3 | partition each drive identically: ESP, boot pallets, system region, data region | initramfs | stormblock |
| 4 | write the ESP and boot pallets on **every** drive; firmware boot entries for each ESP | initramfs; the loader | stormblock, stormuefi |
| 5 | create the system slab with `system_mirror` legs and lay the release's code goldens into it (the flow-over) | initramfs engine | stormblock |
| 6 | create the stormraid set over the data regions (`parity`, `spares`, PI as formatted); the data slab on the set | initramfs | stormraid (create and assemble without Kubernetes), stormblock |
| 7 | every boot: assemble the set before the engine opens the data slab; a missing member boots degraded and says so; the stormraid daemon then owns rebuilds | initramfs, then the node | stormraid, stormblock |
| 8 | report the layout: drives, format used, mirror legs, set state | the install result and the node's API | stormblock, stormdrive (Drive objects), stormcentral (test installs) |

A **keep-data reinstall** never relays a drive: it lays a new system and keeps
the set. A layout change needs a fresh install. Changing the layout is a
destructive verb (#250), never automatic.

## The pieces

| piece | issue |
|---|---|
| `storage:` in the install-config schema, the TUI's choices | storminstall#30 |
| steps 1, 3–5, 7–8: select, partition, every-drive ESP, mirrored system slab, data slab on the set | stormblock#573 |
| step 2: a format CLI the initramfs can run (fast, then full; block size, PI; ETA) | stormdrive#136 |
| steps 6–7: a set over partitions (the data regions), created and assembled in the initramfs | stormraid#72 |
| step 4: boot entries for every ESP, the next copy on failure | stormuefi#74 |
| the console's install and node pages offer the choices and show the layout | stormconsole#328 |
| test installs pass `storage:` (forge1: 4 × 10 TB SAS, the defaults) and check step 8 | stormcentral#1318 |

**Done when** forge1 is installed with the defaults. All four drives get:
- the ESP;
- a system leg;
- a set member at parity 1.

The node boots from each drive in turn, and boots degraded with one drive pulled.

## Where it stands (2026-11-19)

| piece | state |
|---|---|
| storminstall#30 | done (v0.11.0) |
| stormblock#573 | done (v24.13.0), seen on pvetest3 and forge1 |
| stormdrive#136 | done (v0.45.0), seen on pvetest1 |
| stormraid#72 | done, seen on pvetest3 |
| stormuefi#74 | done (0.13.0) |
| stormcentral#1318 | done: pvetest3's install checks the layout report |
| stormconsole#328 | open (P2) |

- **pvetest3** (12.93, 4 virtual drives): laid by `storage:`. Every drive has a system leg (4 of 4, none missing), and the set is parity 1 over 4 slots, `optimal`, `state: ok`.
- **forge1** (4 × SAS at 4096, PI type 1): laid on three drives, a 2+1 set with system legs on sda, sdc and sdd. The fourth drive, sdb, refuses its first write at LBA 0 after its format (stormblock#626). Adding it to the layout afterwards is stormblock#599. So forge1 runs 2+1, not the owner's 3+1, because of that drive, not because of the layout.
- **Not yet shown:** the node booting from each drive in turn, and booting degraded with one drive gone. On pvetest3, stormcentral#1479 does both through pve: the boot order set to one disk at a time, then one disk detached, then put back. On forge1 it is a person's run once sdb is in.

