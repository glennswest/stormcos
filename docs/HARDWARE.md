# Hardware guide

What to choose when a node must do something only some hardware can. Each
section says the class of part, why, and how to tell on a running node.

## Storage controllers for end-to-end protection information (#1016)

**End-to-end PI** means the host makes each sector's T10 tag (guard CRC,
reference tag) when it writes, and the controller and the drive both check it.
stormraid's set-level `type1` (stormraid#54, #80) and stormblock's lay with
`--pi auto` (stormblock#647) need it. That takes three things:

1. **Drives formatted with PI**, type 1 (a `DriveOperation` format step with
   `protection: type1`; a drive must offer it, Drive `status.supports`).
2. **A controller whose driver offers DIX**, so the kernel can hand the tags to
   the card. Without DIX the kernel registers no integrity profile for the disk.
3. **The driver asked to use it.** The image does that (below).

| Controller class | Driver | PI | Use for end-to-end PI |
|---|---|---|---|
| Broadcom SAS4 tri-mode HBA: HBA 9500, 9600 series | `mpi3mr` | DIF and DIX | **yes** |
| SAS3 IT-mode HBA: Dell HBA330, LSI/Broadcom 9300 (SAS3008), 9400 | `mpt3sas` | DIF only | no |
| NVMe drive on its own PCIe link | `nvme` | the drive's own PI; the kernel generates and checks | yes, when the namespace is formatted with PI |
| virtio, SCSI emulation (a pve VM) | `virtio_scsi`, … | none | no |

**SAS3 IT HBAs are DIF-only by driver design.** `mpt3sas` masks its
`prot_mask` to the three DIF bits, so the card inserts and strips the tags
itself and the drive checks them. The data is protected from the card to the
platter, but the host never sees a tag, and stormraid's `type1` is out of
reach. forge1's HBA330 is this class.

**mpi3mr offers DIX only when asked.** Its `prot_mask` defaults to `0x07`
(DIF). The image sets, in `/etc/modprobe.d/stormcos.conf`:

```
options mpi3mr prot_mask=0x77 prot_guard_mask=1
```

- `0x77` adds DIX types 0–3. The driver drops DIX type 0 itself for NVMe
  behind the card.
- `prot_guard_mask=1` offers the T10 CRC guard only. With the IP checksum also
  offered (the default, `3`), the kernel would make IP checksums and the card
  would convert them, so the tag the host made would not be the one the drive
  checks.

stormpump's module loader applies it when the HBA's driver loads.

### How to tell, on a node

From the control container (`ssh root@<node>`), for each SCSI host and disk:

```sh
cat /sys/class/scsi_host/host*/prot_capabilities   # 7 = DIF 1-3 only; 0x77 (119) = DIF and DIX
cat /sys/class/scsi_host/host*/prot_guard_type     # 1 = CRC
cat /sys/block/sd*/integrity/format                # T10-DIF-TYPE1-CRC, or "none"
cat /sys/block/sd*/device/scsi_disk/*/protection_type  # 1 when formatted type 1
```

A disk is ready for end-to-end PI when its `integrity/format` reads
`T10-DIF-TYPE1-CRC`. `none` on a type-1 drive means the controller has no DIX:
the card is doing DIF alone.

### Choosing

- **New machines that need PI** (the EPYC nodes, #187): specify a Broadcom
  95xx/96xx tri-mode HBA, and drives that offer type 1.
- **A machine with a SAS3 HBA** still gets the drive-and-card check. Lay its set
  without PI, or swap the HBA.
- **A pve VM** cannot show any of this. A PI change is proved on a node with a
  tri-mode HBA.
