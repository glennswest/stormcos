# Ten seconds, and where they go

Measured on VM 199 (2 vCPU, 4 GB, virtio-scsi on NVMe-backed LVM-thin), power
to the storage engine answering `/serve/v1/ready`. Reproducible to ±0.1 s
across runs.

```
 0.0 – 4.5s  OVMF firmware               platform — silent until BdsDxe
 4.5 – 4.9s  stormuefi: scan, verify, hand over
 4.9 – 6.2s  kernel init
 6.2 – 8.8s  initramfs
              ├─ 1.2s  device discovery
              ├─ 0.3s  network (DHCP)
              └─ 1.1s  slab open, volume restore, ublk export
 8.8 – 9.2s  ublk handover + serving
```

**Ours is 4.6 s of the 10.** The other 4.5 s is OVMF's silent platform
initialisation, which prints nothing before `BdsDxe` and is the platform's, not
this image's. On real hardware that phase is the vendor's firmware and is
usually longer.

## Where it started

| | before | now |
|---|---|---|
| power → serving | ~150 s | **10 s** |
| initramfs | 373 MB / 57.9 s | 49 MB / 2.6 s |
| pallet verify | 10.6 s | 0.4 s |
| ublk handover | 17 s | 0.24 s |
| firmware in RAM at boot | 310 MB | 7.7 MB |

## The rules this arrived at

Each of these was a bug first and a rule second.

### The initramfs carries what reaches the root, and nothing else

It is loaded into RAM in full on every boot, so everything in it is paid for by
every node every time. What is genuinely required is narrow: the drivers that
reach this machine's disk, the drivers for the NIC it may DHCP on, and the
firmware for storage adapters that load it at probe — because an HBA that
cannot initialise cannot reach the disk where all the other firmware lives.

Everything else is a golden in the kernel pallet, mounted over `/lib/modules`
and `/lib/firmware` the moment the root is up. That was 310 MB of firmware, of
which 215 MB was GPU, WiFi and phone-SoC blobs on a storage node.

Firmware is split three ways because a machine is one kind of machine:
`modules` (every module plus storage/network/microcode firmware, always
mounted), `gpu` (175 MB, cloned but not mounted), `misc` (WiFi, Bluetooth,
media). An image for nodes that have no GPU can omit the last two entirely.

### Drivers are chosen by purpose and closed over the *source* tree

Whole subtrees — every storage driver, every network driver — never a list of
models. And the dependency closure must be computed from the **full** tree's
`modules.dep`, not the subset's.

That distinction cost two boots. `depmod` records dependencies only between
modules it can *see*: run it against a subset missing `failover.ko` and it does
not report that `net_failover` needs it, because it cannot name a file that is
not there. The resulting `modules.dep` is self-consistent, complete-looking and
wrong, and the node boots with no network because `virtio_net`'s dependency
never loaded.

### Verify what you are about to run, in the buffer you will run it from

The loader hashed every member of the boot pallet before selecting it. That was
cheap when a pallet held a kernel, an initramfs and a command line; it stopped
being cheap when the kernel's drivers moved in beside it, because that is
660 MB read through firmware block I/O to prove something about goldens the
boot never touches — 10.6 s, and every golden added made every boot slower.

Worse, it hashed one read and then loaded a *second* read, so the bytes
verified were never the bytes that ran. Two reads separated in time on a device
that can change underneath prove nothing.

Now: the manifest digest is verified up front, which authenticates the member
table — every name, role and content digest. Each member's content is checked
against the buffer the loader is about to use. Anything the boot does not load
is checked by whoever does load it.

### Wait on the thing you actually need

A handover took 17 s, of which 15 were spent waiting for the old server's
*process* to exit. What adoption needs is the *devices* quiesced, which the
kernel reports directly. The incumbent had released all seven in under seven
seconds and was holding nothing; the successor burned its whole grace on a
formality and then killed it. Recovery itself took 0.6 s.

### A worker that is idle must still notice a shutdown

`submit_and_wait(1)` sleeps until the kernel has something to say. On a busy
device that is correct. On an idle one the worker never looks at its shutdown
flag again — so six devices with traffic stood down in seconds and the seventh,
freshly mounted and idle, never did. A bounded wait is the difference between
releasing a device and hanging.

### Nothing in the boot path waits on the network

Setting the clock cost 50 s when the name it was given had no resolver yet, and
5 s once bounded — on a machine whose RTC was already close enough. Time sync
is a supervised service now, started when the root is up: it keeps the clock
rather than setting it once, and nothing waits on it.

## Keeping it

Every stage of `/init` prints what it cost, from `/proc/uptime`:

```
  [+1.0s | 1.04s] kernel handed over (firmware + kernel init before this)
  [+1.2s | 2.27s] drivers discovered
  [+0.3s | 2.59s] network up
  [+1.1s | 3.66s] root ready
```

A number nobody can break down is a number nobody can improve, and the cost of
a boot changes whenever a driver is added or a golden grows. Every one of the
findings above came from reading those two columns side by side.

## What is left

- **OVMF, 4.5 s.** Silent, reproducible, and not ours. Chasing it means an OVMF
  debug build to see which phase owns it, and switching the test VM off the
  Secure Boot firmware build.
- **Device discovery, 1.2 s** and **kernel init, 1.3 s.** Both are probing
  hardware a known platform does not have. Reducing them means the image
  knowing where it runs, which trades away the "boots on anything" property the
  rest of this design protects. Worth doing per-platform, not by default.
- **SHA-NI.** ~66 MB is hashed per boot. At 0.4 s for verify *including* the
  reads, hardware SHA would save a fraction of that. Real, small, and no longer
  where the time is.
