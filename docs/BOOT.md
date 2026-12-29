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
  └── ESP (FAT16)        BOOTX64.EFI = stormuefi — the floor, and all of it (no shim)
       └── stormuefi     finds pallets, verifies, picks one by its ladder
            ├── kernel   -> LoadImage from a memory buffer (the EFI stub is a PE)
            ├── cmdline  -> LoadedImage->LoadOptions, as UTF-16
            └── initfs   -> EFI_LOAD_FILE2_PROTOCOL, LINUX_EFI_INITRD_MEDIA_GUID
                 ExitBootServices      ← published protocols end here
kernel + initial userspace
  └── initramfs (stormblock) → switch_root → stormpump (PID 1)
        → boot.d: 00-stormblock (adopt-ublk), 10-registry (sbregistry), then the rest
```

**A kernel pallet is labelled with its kernel** (#57). stormuefi prints each
pallet's `version_label` in its boot ladder, for a person reading it. (The updater, stormupdate, reads
`/etc/stormcos/release/version` and rolls back by kind, never by a label.) A
pallet carrying a kernel takes its label from the kernel the build packed, the
`kernel <uname -r>` row of `build/manifest.tsv`, less the arch (`7.2.5-100.fc43`).
`compose-release.py` refuses a spec label that disagrees, and `image.toml`
gives the boot pallet none. Tested by `deploy/test/pallet-label.sh`.
stormcentral's compose, which makes every release, applies the same rule
(stormcentral#219, golden-stormcentral-96cb0c0e186e): the label comes from the
kernel blob's own record (`kernel:nvr`), a disagreeing spec label refuses the
compose, and its log says `pallet kernel1 label <nvr>`.

**The ESP's FAT type follows its cluster count** (#188). The engine's volumes
have 4096-byte sectors, so the 64 MiB ESP has about 16,350 clusters, and the
FAT spec makes that FAT16 whatever the boot sector declares. `compose-release.py`
formats it `mkfs.vfat -F 16 -S 4096 -s 1` (FAT32 only from 512 MiB) and reads
the boot sector back to check. Until 11.53 it was `-F 32`: Linux mounted it, but
OVMF and stormbootx read a FAT16 with no root directory and found no
`BOOTX64.EFI`. Tested by `deploy/test/esp-fat.sh`.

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

**Counting attempts, and marking success (#130).** From stormuefi 0.7.0, a boot
decrements the selected pallet's `tries_left` in the GPT unless the pallet is
marked `successful`, and a pallet at 0 tries is no longer a candidate. So a disk
booted again and again without being re-cloned (an installed node's local
pallets, stormblock#123) needs the running node to say "this one works", or its
fourth boot has nothing to start. From stormuefi 0.8.0 the loader ends every
command line with `stormuefi.pallet=<partition GUID> stormuefi.disk=<disk GUID>`.
The stormpump golden's `boot-ok` unit (`boot.d/90-boot-ok`, script
`deploy/node/boot-ok.sh`) reads that GUID, waits until the engine answers
`/api/v1/health` **and the apiserver answers**, and then calls
`POST /api/v1/pallets/<GUID>/successful` with the engine's token. A pallet
marked successful stays a candidate whatever its tries. "The apiserver
answers" is read from stormd's API-health states in `/run/stormpump/health.d`
(#458): a healthy or slow `namespace-default` read, or the kubelet's `pods`.
It used to wait for 5 minutes of engine health, and three power cuts inside
those minutes left a node with `tries=0 ok=0`, "nothing eligible to boot"
(#584, 12.27 on pve). A node whose apiserver never answers is still marked
after 5 minutes of unbroken engine health. The loader's half, booting the best
pallet anyway when nothing is eligible, is stormuefi#65.

- An older loader puts no GUID on the command line, and doesn't count either:
  nothing to mark.
- stormuefi ≥ 0.8.1 also leaves its own words off a line they would overflow,
  **and still counts** (stormuefi#22): no GUID with another `stormuefi.*` word
  present, or on a line of 1,990 bytes or more, is logged as an **ERROR**,
  because that pallet will run out of tries (#381). The line is 169 bytes since
  #259, and `cmdline-fits.sh` keeps 140 bytes free for all of stormuefi's words.
- A 404 for a pallet the engine does not list means it is on no drive this
  node's engine holds. That is a network boot from a fresh clone, whose tries
  start again at every claim: nothing to mark.
- A 404 for a pallet the engine lists, on a boot whose slabs are remote
  (`nvme-tcp://` in `/run/stormblock/handover.json`), is the same network boot:
  the engine reads the clone through its slab. Nothing to mark.
- A 404 for a pallet the engine lists on any other boot is an **ERROR**: the
  engine can read that local disk and can't mark it, so the pallet spends a try
  at every boot (#828, stormblock#552).
- **A kernel with no modules is never marked** (#828). If
  `/lib/modules/$(uname -r)/modules.dep` is missing, the loader took a pallet
  from another release: the kernel isn't the one the release's modules volume
  was built for, so no driver loads, and Cilium fails with `failed to add veth
  pair: operation not supported`. boot-ok says so as an **ERROR** at the start
  of the boot, naming the kernel and what the volume has. The engine and the
  apiserver do answer on such a boot, so without this check the wrong kernel
  would be proven good.
- Any other refusal is logged, and the unit retries a minute later.
- A kernel that never gets the engine healthy is never marked, so its pallet
  counts down to the one below it.

Tested by `sc-build deploy/test/boot-ok.sh` against a stand-in engine.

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

> **2026-12-29:** the serving forge is now forge1, a stormcos node
> (`192.168.31.203`; `forge.g16.lo` resolves to it). The addresses, drives and
> subsystem name below are the old forge VM's, deleted 2026-12-22
> ([FORGE.md](FORGE.md)). How a boot works is unchanged.

**Status: built and served, 2026-09-02.** `stormcos-sno-10.21` is served from
`forge.g16.lo`, the asset host for g16. Machines boot from it: stormbootx
claims their `boothost/<name>` and attaches the clone (2026-09-30: `C2NR0Q2`,
`pvetest1`).

Nothing about the image changes. It is the ordinary whole-disk golden — GPT,
an ESP, `kernel1`/`system1`/`kube1`/`data1`, and the two slabs — and the
serving engine opens it as **its drive**, so the namespace a machine attaches
is that disk byte for byte. stormbootx (a UEFI application, from USB or a
BMC's virtual-media ISO) attaches it and boots its ESP exactly as firmware
would a local disk; a node's own engine
opens the slab in it exactly as it opens `/dev/sda`.

```
forge.g16.lo  192.168.31.202
  sda  80 GB              system disk — replaced by a stormcos install
  sdb  800 GB   SSD       tier hot   role data
  sdd  2 TB     spinning  tier cool  role data
  sdc  1.2 TB             the g16 control plane (fastetcd, rustkube-apiserver)

  nqn.2026-09.lo.g16:stormcos  on :4420, advertising 192.168.31.202
    volume stormcos-sno-10.21   ← current
    volume stormcos-sno-10.20
  :9090  engine API      :5100  sbregistry
  :9089  engine boot port (plain, boot verbs only)
```

Images are **volumes in a data slab**, not files on a filesystem, and both data
drives carry `role = data` — identity and state that no install may reformat
(#88). Rebuilding forge itself into a stormcos node therefore leaves every
image where it is; only sda is replaced.

**`management.advertised_addr` is not optional here.** The targets listen on a
wildcard, which tells a caller nothing, and the fallback is loopback. Firmware
booting over NVMe/TCP reads the address out of the discovery log, so a node
pointed at an engine without it is told to attach to `0.0.0.0` — which is what
this one reported until it was set.

```
$ nvme discover -t tcp -a 192.168.31.202 -s 4420
subnqn:  nqn.2026-09.lo.g16:stormcos
traddr:  192.168.31.202          ← was 0.0.0.0
trsvcid: 4420
```

The drives themselves are deliberately *not* published as namespaces
(`nvmeof.export_drives = false`): they are the pool the engine allocates from,
and publishing them raw beside the volume exports would hand every initiator an
unmanaged second writer into it.

### Tiers, and what moves between them

`sdb` is where builds land; `sdd` is where older images go.
`POST /api/v1/volumes/{id}/tier` migrates a volume's extents to another tier
online, one extent per lock cycle, so it keeps serving while it moves. Measured
here: 5328 extents of a 32 GB image moved SSD → spinning, zero failures, and the
image read back byte-identical.

### The image is built onto the machine that serves it

There is no copy step, and deliberately so: a 32 GB image moved after the fact
is the whole cost of the operation, and the copy is a second chance to ship
something other than what was built.

```
forge   POST /api/v1/drives {"path": "/srv/goldens/<name>.img",
                             "size_bytes": 34359738368}   sparse; costs nothing
        → the drive becomes namespace n, in config order
dev     nvme connect -t tcp -a 192.168.31.202 -s 4420 -n nqn.2026-09.lo.g16:stormcos
        <image build> /dev/nvmeXnY             ← builds straight into it
        nvme disconnect
forge   the image is simply there
```

(This was `deploy/build-image.sh`, which no longer exists: today a release is
composed by stormcentral from goldens already on forge's engine, see
[goldens.md](goldens.md).) The build still runs on the build box — the cross-project rule has not moved —
but its output device belongs to the appliance, so the bytes are written once,
on the machine that keeps them. `stormblock image build` writes a block device
in place rather than unlinking and recreating it (stormblock v13.0.1+), and the
engine publishes every configured drive as its own namespace rather than only
the first.

**Check the NSID, not the device name.** The kernel names attached namespaces
`/dev/nvmeXn1`, `n2`, … in discovery order, which need not match the NSID:
here `/dev/nvme0n1` was NSID 2. `cat /sys/block/<dev>/nsid` is the answer, and
writing 32 GB to the wrong one overwrites the previous golden.

**Verified:** the image reads back identical from both ends — `sha256
80af4006…` over NVMe/TCP from the build box and from the file on forge — and
all four pallets enumerate. It carries stormblock `54eed04`, so a node built
from it runs an engine with the extent-size corruption fix in it.

**Since verified:** machines boot from it through stormbootx, and the
initramfs is stormblock's, which acts on `rd.stormblock.mount`. (This section
was written when stormnetboot was the planned initramfs; it is not a
component.)

**The command line has to fit in 2047 bytes.** That is x86's
`COMMAND_LINE_SIZE`, and past it the EFI stub prints `Command line is too
long: truncated to N bytes` and boots anyway, minus every word that did not
fit. `rd.stormblock.mount=` is one word of about 1,850 bytes, so it goes whole: 11.68
(2208 bytes) mounted no pallet, data, logs or modules volume and started no
workload (#236). The mount paths are short for that reason (`/p/<name>`,
`/d/<name>`, `/l/<name>`; the stormpump root links `pallets`, `data` and
`logs` to them), compose refuses a longer line, and
`deploy/test/cmdline-fits.sh` checks each edition. stormuefi 0.8+ appends
`stormuefi.pallet=… stormuefi.disk=…` (106 bytes) to whatever the pallet
carries.

**The list is off the command line (#259).** The line carries no
`rd.stormblock.mount=` (169 bytes in both editions, 1,878 to spare), and the
initramfs reads `/etc/stormblock/mounts` from the root volume instead
(stormblock#262): one `<vol>:<path>` per line, and `?vol:path` for a volume the
release may not have (stormblock#288). The list is image.toml's `[mounts]`;
build-goldens.sh writes it into the stormpump image (its key includes the
list, so a new volume is a new stormpump). Volumes only one edition has are
optional, and the release manifest's volume is listed too. The stage check
proves the file gives each edition exactly its mounts. compose refuses a
release whose initramfs is older than stormblock ef4c376 (stormcentral#496),
because that pairing would mount nothing, which is #236 again. So there is no
limit on the number of mounts any more (#456).

## Which serial port the kernel writes to (#220)

The BMC's serial-over-LAN is **COM2 (ttyS1)** on the X9 blades and **COM1
(ttyS0)** on the R230's iDRAC and on pve VMs. The release's command line names
both, `console=tty0 console=ttyS1,115200 console=ttyS0,115200n8`. The kernel
writes its messages to every `console=` named, so a blade's SOL shows the kernel
and initramfs too, and the **last** one is `/dev/console`. That stays ttyS0, as
before, so the initramfs's and stormpump's own output still go to COM1 only.

stormuefi ≥ 0.9.0 reads ACPI SPCR, which names the port the firmware redirects,
and appends its `console=` last, so `/dev/console` follows the BMC on every
model (stormuefi#23). It ships when the ESP is built from that tag
(stormcentral#215).

## The clock

The X9 blades have no RTC battery, so after a power cut the hardware clock is
wrong and the kernel starts from it (#213). On the running node,
`boot.d/00-timesync` runs `deploy/node/timesync.sh`:

- **a floor:** a clock earlier than the release's build time is set to the
  build time, with a `CLOCK IS WRONG` line, rather than leaving a node in 2000
  while NTP is still answering;
- **busybox ntpd, kept running,** asking the servers DHCP offered (option 42,
  which the initramfs writes to `/run/ntp-servers`) and then fixed ones;
- **the hardware clock written back** (UTC) from ntpd's `-S` hook: after a
  step (logged as `clock stepped by N s from NTP`), on a stratum change, and
  every 11 minutes, so the next boot starts close even before NTP.

Nothing waits on that unit, because PID 1 has no ordering between units, so
the clock is set twice before it runs:

- **in firmware**, by stormbootx before Linux starts: SNTP over its own
  network stack, then UEFI `SetTime` on the hardware clock (stormbootx#77);
- **in the initramfs**, before the engine and `switch_root`: one
  `busybox ntpd -n -q` under `timeout 3` to the DHCP option-42 servers, then
  fixed addresses (no DNS), then `hwclock -w -u` and the console line
  `clock stepped by +N s from <server>`. With no answer, a clock before the
  image's build date is set to it (stormblock#251, in stormblock 0e94c0d;
  `rd.stormblock.ntp=off` skips it).

So stormcert and fastetcd start on a stepped clock. Tested by
`deploy/test/timesync.sh` (this half) and in stormblock and stormbootx.

## What stormpump starts: boot.d

The stormpump golden's `/etc/stormpump/boot.d` (written by
`deploy/build-goldens.sh`). Their steps are one list in file-name order (a
volume is declared before the first spec that names it), but nothing waits for
an earlier unit to be up, so each waits for what it needs with its own probe:

| file | units |
|---|---|
| `00-stormblock` | the storage engine, :9090 |
| `00-timesync` | the clock (above) |
| `10-registry` | sbregistry, :5100 |
| `15-stormcert` | the tier-0 volume declaration only; stormcert runs in the apiserver golden |
| `20-fedora` | the control container's units (#968; the golden is still `fedora`): `console-login`, the VGA console screens `console-tty1`–`4` (#218), and the `sshd` unit, where an ssh login lands. That is PID 1's own sshd, `-D -e`, restarted if it exits and waiting while another process holds :22 (`deploy/node/sshd-unit.sh`, #521, #547). It has the host's `/dev` (with a devpts of its own), PIDs and network, the module tree at `/usr/lib/modules`, logs and tier-0 read-only, and `/root` and `/maint` kept on `control-data` ([CONTROL.md](CONTROL.md)). `ssh-keys` publishes the keys the node lets in as ConfigMap `kube-system/ssh-keys-<node>` (`deploy/node/ssh-keys-report.sh`) |
| `30-kube` | fastetcd, apiserver, controller-manager, scheduler with `roles=sno,master` (each a task that places its kubelet static-pod manifest, `deploy/node/static-pod.sh`, docs/STATIC-PODS.md, #559; stormcert stays a stormd unit), and the kubelet, on every profile: stormpump reads `[cluster] role` from `/state/config/stormcos.toml` (absent means sno) and starts only the lines whose `roles=` hold (#38, #282, stormpump#88) |
| `40-services` | stormimds, stormdrive, stormcluster everywhere; on `sno` also stormstorage, stormconsole, cadvisor, stormlb, vmimages, stormvm, stormrdp and stormipmi (`roles=sno`, #269, docs/BASTION.md); stormupdate on every node (#208) |
| `60-stormraid` | stormraid's RaidSet controller on every node (`deploy/node/stormraid.sh`, #293) |
| `64-cni-dhcp` | the CNI `dhcp` IPAM daemon on every node, a host task running the cni-bin volume's `/opt/cni/bin/dhcp daemon` on `/run/cni/dhcp.sock`, so a NetworkAttachmentDefinition with `"ipam": {"type": "dhcp"}` (network-operator's `dhcp` VLANs) gets a lease. It runs on the host because it needs the host's `/run` (the kubelet's plugins dial the socket there), its PIDs (a pod's netns is `/proc/<pid>/ns/net`) and root. It waits for cni-bin's `dhcp` if that is late, and removes a stale socket on restart (`deploy/node/cni-dhcp.sh`, #913). The daemon keeps its leases in memory only, so pods from before a restart are not renewed (upstream's design, not tested here); new pods are served |
| `65-stormbootx-stick` | keeps the node's stormbootx boot stick current: once the network is up, then daily (`deploy/node/stormbootx-stick.sh`, #589) |
| `50-stormpanel` | the node status panel on tty8 (Alt-F8), a host task from the stormpanel image at `/pallets/stormpanel` (#229) |
| `90-boot-ok` | marks the booted pallet successful once the engine and the apiserver answer (#130, #584) |

## Kernel modules loaded by name

Device discovery loads a driver from its modalias. What has none is named in
the stormpump golden's `/etc/modules-load.d/stormcos.conf`, which stormpump
loads at boot (`deploy/build-goldens.sh`, "Kernel modules to load at boot"):
`veth` and `vxlan` for pods and Cilium's overlay, `cls_bpf`/`sch_ingress`,
`bonding`, `8021q`, the netfilter, iptables/NAT and TPROXY modules Cilium and
its L7 proxy need, the VM modules (`vhost`, `vhost_net`, `vhost_vsock`, `tun`,
`macvtap`, `bridge`, `vfio_pci`, `vfio_iommu_type1`), `efi_pstore` (#461:
a kernel panic leaves its last dmesg in UEFI variables for the next boot to
read from `/sys/fs/pstore`; collecting it is stormpump#128), and **`mlx4_en`** (#211): a Mellanox ConnectX-3 binds `mlx4_core` from its
modalias, but the Ethernet half has none, so on the X9 blades the card was in
`lspci` and its port never appeared. **RoCE** (#914): `mlx4_core`'s `softdep ... post:` in modprobe.d also loads `mlx4_ib`,
`ib_uverbs` and `rdma_ucm`, so the card's verbs and the RDMA connection manager
come up with it (only where the card is); kernel-requirements name
`INFINIBAND`, `INFINIBAND_USER_ACCESS`, `INFINIBAND_ADDR_TRANS` and
`MLX4_INFINIBAND`, and the stage checks the verbs modules are in the core image.
`CIFS_SMB_DIRECT` is not required: Fedora 44's kernel leaves it unset. Giving a
pod `/dev/infiniband` is rustkube-node#348. A module whose hardware is absent loads
and binds nothing. `stage-build.sh` checks `mlx4_en` is listed. The initramfs
half was stormblock#250 (closed). stormpump brings every undeclared, idle NIC
link-up as well as the ones the node manifest names (stormpump#73, `wake_undeclared`
in its `network.rs`), so an unconfigured port still reports link.

## Each host port's FEC (#958)

A 25G port whose FEC differs from the switch's never links, so it has no
negotiated speed to go by. The rule (owner, 2026-11-13: "RS is the 25gig
standard") is **25G → RS** (IEEE 802.3by Clause 108), pinned by our end and
never left to the switch, which is not changed. It is one node setting, in the
stormpump golden at `/etc/stormcos/port-fec.toml`:

```toml
fec_by_speed = { 25000 = "rs" }   # Mb/s -> rs | baser | off | auto
[port]                            # exceptions by MAC or interface name
```

Two writers, each for its own time, both following this rule:
- **At boot,** stormbootx pins every ConnectX port that has a cable (`fec_pin`,
  stormbootx#186/#203; under `auto` its own default is the same standard).
- **While the node runs,** stormpump (PID 1, which owns the host ports in every
  network flavour) pins a port when a module is present or plugged in, or its
  link drops. It keys on the port's highest *supported* speed, writes the FEC
  over ethtool-netlink, brings the link up and says each step on the console.
  There is no reboot. This is stormpump#235, the first slice of #959 (NIC
  settings and counters as CRDs). flowsdn reports the ports and re-joins them
  (flowsdn#408/#409) and never writes the FEC.

A speed not in the table is left alone. kernel-requirements name
`ETHTOOL_NETLINK`, `MLX5_CORE` and `MLX5_CORE_EN`. The stage checks that the file
parses to 25000 → rs with no exceptions, and that `mlx5_core` is in the core
modules.

## Which image a machine boots

A machine has to be told, and the honest question is where that decision lives.
It is a fleet decision — *this box runs 10.22* — so it belongs next to the
images, not in the network.

It is keyed on the machine's **name**. stormbootx works it out before anything
boots and claims `boothost/<name>`, in this order (stormbootx `src/dnsname.rs`,
`src/universal.rs`, `src/registry.rs`; stormblock#199, #200):

| | the name | where it comes from |
|---|---|---|
| 1 | a **tag stated on the boot media** (`tag =`) | a person wrote it there |
| 2 | its **DNS name**, first label (`stormblock1.g16.lo` → `boothost/stormblock1`) | DHCP option 12 from the lease; else the PTR of its address, asked over TCP of the lease's DNS server |
| 3 | **`boothost/default`, claimed with its MAC** (`{"mac", "serial"}`) | no name from 1 or 2: the engine gives it its own clone of the default release, recorded as host `mac-<hex>` until someone names it; the same MAC gets the same host back |
| 4 | its **SMBIOS serial** (type 1/2/3 records from the EFI configuration table, stormbootx `src/smbios.rs`) | only against an engine too old for 3 (stormblock ≤ 19.3.0) |

A claim under a name also carries the MAC and serial, so the engine can tie a
name it hasn't seen to a host it already knows by either. stormcentral names
its machines by DNS and keeps service tags and serials as their aliases
(stormcentral#92). On forge, a machine first claimed under its tag keeps that
synonym until it's renamed: on 2026-09-30 the Dell is still `boothost/C2NR0Q2`,
and the pve VM is `boothost/pvetest1`.

**Why a name and a MAC, not the serial.** Serials are not unique: seven of the
eight Supermicro MicroCloud nodes report the chassis serial, and a
serial-keyed claim would boot all seven as one machine. A DNS name is the
site's own decision about which machine is which, and the MAC (the lowest
valid unicast MAC across every NIC, so it's the same on every boot of the same
hardware) is the one identifier a machine has before anyone has named it.

**The name source today** (2026-09-30): microdns does not send option 12 yet
(microdns#14), so on g16 a machine is named by its PTR (`192.168.30.2 →
stormblock1.g16.lo`).

**The initramfs takes stormbootx's name first** (stormblock#249): stormbootx
hands down the name it claimed under, and its host NQN, as EFI variables
(`StormBootTag`, `StormBootHostNqn`), and `/init` uses that name before working
one out again (stormblock `docs/boot-hooks.md`).

**The running node's name** (its hostname, so its Node name, `${NODE_NAME}`
and its certificate CN) comes from the same chain, in stormblock's initramfs
(stormblock#238, at stormblock 1566f6c and later; stormcos#191):
1. DHCP option 12, else a forward-confirmed PTR of its address, else
   `storm-<mac>`. The console says why each step gave no name (`the lease
   names no host`, `no DNS server in the lease`, `DNS has no name for <ip>`).
2. The domain comes from option 15, else 119, else the FQDN's own domain. It
   is written to the kernel's domainname, and the console prints `fqdn:`.
3. Every DHCP request the initramfs makes sends a name (option 12). The name
   is the node's declared `[node] hostname` from its `stormcos.toml`, else
   the name stormbootx booted it as. The running node's stormpump sends the
   kernel hostname on every renew.
4. A `[node] hostname` in `/state/config/stormcos.toml` overrides all of
   this. A changed reservation renames the node at its next boot.

**A VM** is named the same way, by its DHCP reservation and DNS, and needs
nothing special: `pvetest1` is `boothost/pvetest1`. stormcentral also gives
each pve test VM an SMBIOS serial (`serial=PVETEST1`), as an alias. To give a
VM a serial by hand, put it where a service tag lives on hardware:

```
qm set <id> --smbios1 uuid=<its existing uuid>,serial=$(printf %s <name> | base64),base64=1
```

Carry the existing `uuid=` forward rather than replacing `smbios1` wholesale: a
machine that is given a new UUID when you name it is not one you can point a
release at. stormcentral does this for the pve test machines it makes (docs/TESTBED.md).

A synonym in a `boothost` namespace is the decision written down:

```
POST /api/v1/synonyms                  boothost/C2NR0Q2 -> stormcos-sno-10.22
POST /api/v1/synonyms/boothost/C2NR0Q2/claim
  -> clone   boothost-C2NR0Q2   copy-on-write of the sealed golden, costing
                                nothing until the machine writes
  -> attach  nvme-tcp://192.168.31.202:4420/nqn.2026-09.lo.g16:stormcos?nsid=3
```

**One request, and the answer is bootable.** A claim that returned only a volume
id would leave firmware knowing a volume exists and still having to ask where —
a second request from a client whose whole state machine is *get an address,
attach it, boot*, with a window in between where the claim is held and nothing
is served. The claim carries the tuple instead. An export that already exists is
reused rather than a second one minted, because the nsid is part of the address
and a fresh one would change it under whoever holds the old one.

Moving a machine to a new image is one `PUT` on its name; putting it back is
`rollback`, which goes *forward* in version — a client that saw the bad publish
has to see a change when it is undone.

### Why not DHCP

DHCP can carry a pointer: microdns already has `next_server`, `boot_file_efi`,
`ipxe_boot_url` and `root_path` per reservation. It is still the wrong home.

- **A lease is not a source of truth.** The mapping would live in the network
  layer while the thing it names lives on the appliance — two places to change,
  and a way for them to disagree.
- **It does not survive the boot method.** Firmware with an NVMe/TCP boot
  extension takes its target from its own configuration, not from a DHCP option.
  A mapping that exists only in DHCP stops working the moment the boot path
  changes.
- **One static string cannot be balanced.** A synonym can answer the same name
  with a different location per asker; a DHCP option cannot.

DHCP keeps the job it is good at: giving the machine an IP.

### A static boot-NIC address

The release's command line says `ip=dhcp`, for every node: it is one string
for every machine that boots the release, so it cannot carry one node's
address, and a command line with no `ip=` would leave a local boot with
loopback only (#182). A node's own declaration wins in the initramfs instead
(stormblock#229, golden-stormblock-dadd0d33666d on): before the network,
`/init` reads the node's `stormcos-state` from its local drive
(`/config/stormcos.toml`, else install-config's `/config/install-node.toml`,
chosen as stormpump chooses them). A `static` `[network]` on a named port that
is present and has carrier puts its addresses, gateway, MTU and DNS on
`stormbr0` with that port enslaved, and sends no DHCP; stormpump then leaves
the address alone (stormpump#33). A `dhcp` declaration on a named port tries
that port first. Anything it cannot apply falls back to DHCP and says why on
the console. `rd.stormblock.declared-net=off` turns the override off for one
boot.

### What is still missing

NVMe already carries the identity — every connect presents a **host NQN**, and
the engine parses it (`fabric.rs`, `hostnqn` at offset 512 of the connect data)
and logs it. Set a machine's host NQN from its service tag and the appliance
knows who is asking before anything else happens.

What it cannot yet do is *answer differently*: `build_discovery_log_page` takes
a flat list, so the discovery log is the same for every initiator. Make it
resolve `boothost/<tag>` for the asking host and the last manual step goes away
— a machine connects to the discovery subsystem and is told exactly its own
image, with no claim call in the firmware at all.

## The VGA console's screens (#218)

stormpump's layout (stormpump#81, #87): **tty1–tty4** screens, **tty7** the
kernel and service log, **tty8** stormpanel; tty5 and tty6 are for desktops
later (#228). On tty1–tty4 the fedora container runs `console-vt` (owner,
2026-10-09: (A)):
- each shows the node's banner, which PID 1 keeps in `/run/stormpump/issue`
  (hostname, release, links and addresses, the console URL), redrawn when it
  changes, and "No console login on this screen: use the console at :9094, or
  sc." Nobody logs in here; no new secret.
- **banner only** by default. The fedora unit's `console-login` runs a shell
  (through agetty, one per screen) only with `stormcos.console=shell`; the
  unit claims no terminal of its own, so it can't take tty1 from `console-tty1`
  (#543). A shell on a VGA console is an engineering/debug capability, for
  the tainted debug mode (stormcluster#44) and to be read from the node's kept
  config, never from the kernel command line (#456): #513 (open).

## The root: read-only (#470)

12.08 booted `ro` first and found two problems (#500), so it went back to `rw`
for a while. Both are fixed:
- **The network agents** wrote host paths on the root: Cilium and flowsdn's
  `install-cni` write `/etc/cni/net.d`, and flowsdn's DaemonSet makes
  `/var/lib/flowsdn`. Each is now a volume of its own, mounted there by the
  initramfs: `cni-netd` in every edition, and `flowsdn-state` in the flowsdn
  edition. Both are on the system slab, so an install replaces them with the
  network it brings. `/opt/cni/bin` is the `cni-bin` volume, as before.
- **An empty `/p/cilium`** on a flowsdn node resolved the apiserver's links to
  Cilium's manifests. The links now go through a directory *inside* the
  network's golden (`/pallets/cilium/usr/..`, `/pallets/flowsdn/manifests/..`),
  so an empty mount point resolves nothing, and the golden can carry every
  mount point again.

`deploy/test/root-writes.sh` (also run by the stage check) fails on any
hostPath a manifest asks for, in both flavors, or any writable boot.d volume,
that is not on `/run`, `/sys`, `/proc`, `/dev` or a volume of its own.

The node's root is `/dev/ublkb0`, a clone of the sealed stormpump golden
(ext4, no journal), and it is never written: the command line says `ro`
(owner, 2026-10-09). A clone that is never written equals its golden, so a
running node can be checked against its supply chain (#447, #45). What the
boot learns about the machine goes to `/run` instead:

- every mount point `/init` mounts over (`/etc/stormblock/mounts`), optional
  ones included, is made in the golden: `/init` cannot make one on a
  read-only root;
- `/etc/resolv.conf` and `/etc/hostname` are links to `/run/resolv.conf` and
  `/run/hostname`, which `/init` writes (DHCP) and PID 1 fills from
  `/proc/net/pnp` when nothing did. Absolute links resolve to the same file in
  the initramfs (whose `/run` becomes the root's) and after `switch_root`.

`/init` honours `ro` (it mounts the root read-only and writes those two files to
`/run`) since stormblock#380 (9765d1e). **A stormpump golden with the links ships
with an initramfs from stormblock ≥ 9765d1e, and the reverse**: an older `/init`
cannot write through the links (no resolver), and the newer one leaves an older
golden's `/etc/resolv.conf` unwritable on a read-only root. stormcos_qa's `root` check expects "/ on
`/dev/ublkb*`, read-only" (stormcos_qa#60). A writer the static check misses
shows up on a node as EROFS, and stormcos_qa's checks fail on it.

## The boot stick keeps itself current (#589)

A machine that boots stormbootx from a USB stick (the X9 blades) has the stick
updated by the running node, with nobody touching it. A stick's own
self-update can't help when its updater is the broken part (stormbootx#148:
no stick at v0.26 or older ever updated), but such a stick still boots the
node into stormcos. So every node runs **stormbootx-stick** (stormbootx#151,
the image member at `/pallets/stormbootx-stick`), as the host task
`65-stormbootx-stick` (`deploy/node/stormbootx-stick.sh`): once the node has a
default route, then daily.

The tool shares the self-update's code and keys:
- it finds the stick: a removable or USB disk whose ESP holds stormbootx, never
  one that holds a slab, is mounted or is held, and neither of two sticks;
- it fetches stormcentral's signed release and verifies the Ed25519 signature
  before reading anything else;
- it applies the medium's own rules: never backwards, a serial that failed its
  trial is refused, `update = off` is left alone, `local.conf` is kept, and the
  new set boots on trial.

Its outcome is in `/run/stormbootx-stick/status.json` (`updated`, `current`,
`declined`, `off`, `no-stick`, `refused`, `error`). PID 1 loads `usb_storage`,
`uas`, `vfat` and its charsets at boot, so a stick is a disk and its ESP
mounts. A node with no stick finds none and checks again the next day.

## Still open

- **Signature verification.** Members are digest-checked against a manifest;
  nothing yet verifies a *signature* over that manifest. The format reserves
  `manifest_digest` as the signed quantity, so adding it changes no layout —
  what is missing is an algorithm and key handling.
- **A mounted initfs** is not planned (stormblock#58, closed not planned
  2026-09-28). The initramfs is still a cpio the kernel unpacks, but it is small,
  and the root it hands over to is a thin volume served over ublk (an ext4 clone
  of the sealed stormpump golden, mounted read-only, below), not an unpacked tree.
- **Secure Boot.** `LoadImage` from a buffer goes through the same image
  verification policy as from a file, so a signed kernel is verified by firmware
  and an unsigned one is refused — correct, and it means the kernel member needs
  signing independently of the pallet's digest. shim stays a cost of Secure Boot
  rather than of the loader choice.
- **Diskless boot without media of any kind.** The NVMe/TCP path needs
  stormbootx on something firmware can start: a USB stick, or a BMC's virtual
  media (the ISO). Removing even that means UEFI HTTP Boot handing the machine
  stormbootx, which is not wired up.
