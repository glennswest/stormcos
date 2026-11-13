# Ten seconds, and where they go

This page is the rules and the bare VM's first 10 s. The whole node on every machine type, with ranked fixes and targets, is [SPEED.md](SPEED.md) (#804).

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

Everything else is in the `modules` image of the kernel pallet, mounted at
`/usr/lib/kernel` the moment the root is up (`/lib/modules` is a link to it).
That was 310 MB of firmware, of which 215 MB was GPU, WiFi and phone-SoC blobs
on a storage node. The firmware comes from the kernel's Fedora release's signed
linux-firmware packages, never the build host's (#465).

Modules and firmware are split three ways because a machine is one kind of
machine (#254): `modules` (everything but the two sets below), `gpu` (GPU and
compute drivers with their firmware) and `misc` (wireless, Bluetooth, sound,
media). A server release carries `modules` only. `gpu` and `misc` are optional
images, mounted at `/usr/lib/kernel-gpu` and `/usr/lib/kernel-wireless`, where
the `modules` image's links already point; a node taking one when it needs it
is #276.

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

## The whole node, to all pods Running (#300, 2026-10-06)

Everything above stops where the engine serves. A node's boot ends when every
pod is Running, and on the Dell (C2NR0Q2, R230, a 2 TB HDD) that was 203 s
for an install and 166 s for a reboot from its own disk (stormcentral's
phase breakdown, Releases → Performance). Where those seconds went, read from
the Dell's SOL capture (`/var/lib/stormcentral/console/C2NR0Q2-20261005-210407.log`
and its `.times`: one install boot, then the reboot) and from both nodes' own
logs on 11.88 (the console's logs plugin on :9094 holds every node's syslog;
split by `host`):

| phase | install | reboot | on what |
|---|---|---|---|
| firmware | 97.9 s | 60.5 s | Dell POST: Lifecycle Controller inventory 23.4 s (4 s on the reboot), firmware interfaces → boot options 16.3 s, the Virtual Floppy tried first |
| stormbootx | 14.1 s | 12.6 s | ConnectX-4 Lx cap9 wait 2 s × 2 (stormbootx#99), platform drivers 2 s, claim 3–4 s |
| bootloader | 7.5 s | 7.0 s | stormuefi lists 4 pallets in 3–3.5 s (stormuefi#25); 90 MiB read at 46 MiB/s (stormbootx#100) |
| kernel | 6.3 s | | |
| initramfs | 32.7 s | 34.0 s (with kernel) | drivers 6.5 s (iDRAC virtual USB ~2.5 s), boot claim 5–7 s, **63 volume mounts one at a time 8.6–10.5 s** (stormblock#302) |
| stormpump | 6.5 s | 15.4 s | modules + coldplug before any unit 4.5–5.5 s, 2 s of it acpi_power_meter's IPMI timeout (stormpump#96); on the reboot the units sit in D state |
| apiserver | 13.1 s | 32.7 s | **stormcert-init 5.4 s, waiting out the engine handover** (stormblock#303); fastetcd crash-loops until its cert exists, 2–4 s of back-off (stormd#38); on the reboot **liveness SIGKILLed fastetcd 15 s in, then the apiserver** (~20 s; fixed here) |
| kubelet → network → pods | 25.5 s | | Node Ready 6 s after the apiserver; cilium init 5 s, agent 7 s; **coredns 7 s after the network was ready** (rustkube-node#160) |

**The same on metal and on a VM**, so software, and first: the serial mounts,
stormcert-init (5449 ms on the Dell, 5730 ms on pvetest1 on 11.88), and the
fastetcd cert back-off (on both). Since #270 the stormcert one-shots (`stormcert-sa`'s
RSA key and every client and serving pair) start beside stormcert-init instead of
after it, so the apiserver waits only for the longer of init and `stormcert-sa`
(about 3–4 s off an install boot, stormcert#64). pvetest1's other phases cannot be put beside the Dell's yet. The
pve installs have no serial capture (stormcentral#456, the first step).

**Services wait for their tier-0 files instead of crash-looping (#548).** On a
first boot the stormcert mints run while the services start, so a service that
reads the node CA, its own ServiceAccount token or its serving pair from
`/data/stormcert` used to exit on "No such file" and come back on stormd's
restart, printing error lines on every install. Each now waits with stormd's
`wait_for_files` (stormd#38), which holds only the first start, counts no
restart and prints one line naming what it waits for. A service golden's
comes from its registry entry (stormcentral#798, `component edit <c> --set
wait_for_files=[…]`); stormraid, a host task, waits in its own wrapper:

| service | waits for (in `/data/stormcert`) |
|---|---|
| stormcluster | `stormcluster.token` |
| stormdrive | `ca.crt`, `stormdrive.token`, `stormdrive.crt` |
| stormstorage | `ca.crt`, `stormstorage.token` |
| stormupdate | `ca.crt`, `stormupdate.token` |
| vmimages | `ca.crt`, `vmimages.crt` |
| stormlb | `ca.crt` |

A serving pair is waited for by its `.crt`: stormcert writes the `.key` first.
stormd waits for ever, so a service waits only on files the apiserver golden
mints on every node. stormconsole waits on nothing: it is how a node's logs are
read, so it has to start even when stormcert does not.

**Only on the Dell's reboot:** the flow-over was still moving 7068 extents
onto the same HDD the boot read from (stormblock#278). Every unit waited on
I/O, and fastetcd was not listening when its first liveness probe ran. stormd's
default `failure_threshold` is 1, so one miss killed it, and the apiserver's
probe then failed against the missing datastore. Every liveness probe in the
goldens then allowed three misses. **Since #523 there is none** (owner,
2026-10-10: "liveness should be done by kubernetes; liveness from stormd is
obsolete"): stormd ignores the old table (stormd#48), the control plane runs as
stormd processes in PID 1's containers rather than kubelet pods, and nothing
kills fastetcd while it opens its store, however long that takes. stage-build
checks that no control-plane golden has one.

**`apiserver-listening` (#904):** the gate that holds the stormd processes
needing the apiserver is a `sleep` loop on :6443. stormd caps a restart's sleep
at 60 s (stormd#67), so it was restarted a minute apart and stopped after ten,
which read as an apiserver that never listened. Its `restart_window_secs` is
30 s now, and the stage checks it. (The 12.74.6-flowsdn install that showed it
failed on something else: stormblock#574, a short NVMe/TCP read in the flow-over.)

**Reading SOL arrival times:** the engine and every unit log to ttyS0 at
115200 baud, and the console fell up to 8 s behind the node on the reboot.
A phase timed by arrival is late by the backlog. Prefer a line's own stamp
(stormcentral#456).

### The kernel's struct pages: single-threaded, ~7 ms per GiB (#661)

Fedora's x86_64 kernel builds with `# CONFIG_DEFERRED_STRUCT_PAGE_INIT is not
set` (RHEL's sets it), so every `struct page` is initialised and every free page
handed to the buddy allocator on the boot CPU, before anything else runs.
Measured from the serial-console captures stormcentral keeps
(`/var/lib/stormcentral/bootlog/<machine>-*/console.log`, kernel 7.2.x fc44):
`Initmem setup node 0` → the last `On node 0, zone …` line (building the
pages) plus `mem auto-init` → `SLUB: HWalign` (freeing them):

| machine | RAM | build | free to buddy | total, per boot |
|---|---|---|---|---|
| server1 (X9), 3 boots | 64 GiB | 182 ms | 290 ms | 472 ms |
| server2 (X9) | 64 GiB | 182 ms | 299 ms | 481 ms |
| server8 | 128 GiB | 327 ms | 543 ms | 871 ms |

About 6.8 ms per GiB on one CPU: ~1.7 s on the 256 GiB R6415. With
`CONFIG_DEFERRED_STRUCT_PAGE_INIT=y` the kernel initialises only what early boot
needs and the rest in parallel kthreads (padata) after SMP is up. Upstream's
numbers (e44431498f5f, a 192 GiB, 32-CPU guest): deferred init 1096 ms on one
thread, 126 ms on 32. Nobody has measured our machines with it on. It is a build
option, not a command-line one, so it is Fedora's to enable: Fedora's f44 config
still has it off, and the owner sends a kernel-ark MR (the text is on #661). The Dell's and the pve VMs' captures carry no kernel timestamps,
and the R6415 doesn't run stormcos yet.

### The Dell's firmware: the owner's BIOS/iDRAC list

60–98 s of each boot is POST, and none of it is the image's. To try, in the
R230's System Setup / iDRAC:

- **Collect System Inventory on Restart (CSIOR): off.** The "Lifecycle
  Controller: Collecting System Inventory" step is 23.4 s on a cold boot.
- **Boot order:** take the Virtual Floppy (and anything else that fails) out,
  so the first entry is what boots (1.3–2.5 s per boot).
- **Memory test / Fast Boot:** skip the memory test.
- **Option ROMs:** disable the PXE/legacy ROMs of NICs that do not boot (the
  tg3 ports), and the SAS HBA's if the node never boots from it.
