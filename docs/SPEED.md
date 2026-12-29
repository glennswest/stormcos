# Where the time goes, and what to fix

Boot, install, container start and VM start, per machine type (#804, owner
2026-11-06). Measured on 12.58, 12.58.x and 12.61 from stormcentral's
`/api/v1/metrics` and the kept install logs (consoles, pods, installer steps),
read 2026-11-06. The tables come from `tools/speed/tables.py`.

**The short version.** On a pve VM, 10 of the 25 s of a reboot are two waits we wrote: a 5 s pause and a
5 s stand-down. Hardware is a different machine: a reboot is 190-250 s, and most of
it is firmware (60 s), stormbootx (12-37 s) and a spinning disk paging in binaries
while every service starts at once. Cilium then costs 20-120 s on a disk, because
it compiles its datapath on every boot; flowsdn compiles nothing and answers its
first ADD in about 1.2 s.

The machines: **pve VM** (pvetest1 cilium, pvetest2 flowsdn; virtual disk on LVM,
4 CPUs), **Dell R230** (C2NR0Q2, WD Red 2 TB HDD, WD20EFAX, itself drive-managed SMR; one 12.58
sample, so read it as one sample), **Dell R6415** (forge1, added because the R230
has so little: 48 threads, 10 TB SAS HDD, 25 GbE), **X9 blades** (server1,
server7; ST2000DM008, drive-managed SMR).

## How far to trust these numbers

- **Hardware phases are approximate.** They are stamped when a line arrives over
  SOL, and the capture ran 45-73 s behind real time (`boot_console_lag_ms`). The
  totals are right; a phase near the lag can be off by that much. Logging itself
  is not the throttle: stormpump's console writes are non-blocking and drop
  (`logsvc.rs`). The timelines below use the times inside the logs instead.
  stormcentral#1081, stormcentral#1231.
- **`reboot_to_all_pods_running` is too low on hardware** (stormcentral#1182): it
  can read the status from before the reboot. forge1 12.58.4 says 187.7 s; coredns
  really started 252 s after power. So the reboot tables stop at node Ready.
- **Node Ready on the R230 merges phases** (markers lost, stormcentral#1081), and
  its `boot_phase_firmware` of 650 s is the reboot's banner (stormcentral#1183).
  Earlier R230 releases: firmware 59-69 s, stormbootx 11-12 s.
- **pve runs beside build VMs** (stormcentral#1078): the 12.61 samples ran with the
  host's write latency at 3-10 ms against 0.2-0.7 ms for 12.58.x, so small
  12.58-to-12.61 differences in container and claim times are not regressions.
- **No flowsdn sample on hardware** since server1 12.55-flowsdn, which never
  finished its probes. The flavour comparison is pve only until one runs.

## Where the time goes

### Boot: power to node Ready

| machine | median s | n | phases (median, share of the total) |
|---|---:|---:|---|
| pve cilium 12.58.x | 20.6 | 6 | firmware 5.0 s (24 %); stormbootx 1.0 s (5 %); bootloader_kernel 1.5 s (7 %); initramfs 7.3 s (35 %); stormpump 2.0 s (10 %); apiserver 4.4 s (21 %); phases overlap by 0.6 s |
| pve cilium 12.61 | 25.5 | 4 | firmware 4.4 s (17 %); stormbootx 1.0 s (4 %); bootloader_kernel 1.7 s (7 %); initramfs 6.7 s (26 %); stormpump 2.0 s (8 %); apiserver 9.8 s (39 %) |
| pve flowsdn 12.58 | 19.9 | 1 | firmware 4.3 s (21 %); stormbootx 1.0 s (5 %); bootloader_kernel 1.7 s (9 %); initramfs 6.3 s (32 %); stormpump 3.0 s (15 %); apiserver 3.9 s (19 %) |
| pve flowsdn 12.61 | 26.2 | 3 | firmware 4.4 s (17 %); stormbootx 1.0 s (4 %); bootloader_kernel 1.4 s (5 %); initramfs 6.8 s (26 %); stormpump 2.0 s (8 %); apiserver 12.0 s (46 %); phases overlap by 1.5 s |
| Dell R230 12.58 | 243.9 | 1 | stormbootx 11.6 s (5 %); bootloader_kernel 8.8 s (4 %); initramfs 30.5 s (12 %); kubelet_node 8.4 s (3 %); not in a phase 184.6 s |
| Dell R6415 12.58-12.61 | 189.7 | 3 | firmware 63.0 s (33 %); stormbootx 24.3 s (13 %); bootloader_kernel 16.7 s (9 %); bootloader_kernel_initramfs 47.8 s (25 %); initramfs 101.4 s (53 %); apiserver 80.5 s (42 %); kubelet 3.3 s (2 %); phases overlap by 147.3 s |
| X9 12.58-12.61 | 252.5 | 5 | firmware 73.0 s (29 %); stormbootx 14.7 s (6 %); stormbootx_bootloader_kernel 70.2 s (28 %); bootloader 3.7 s (1 %); kernel 5.3 s (2 %); initramfs 89.3 s (35 %); stormpump 7.9 s (3 %); apiserver 32.8 s (13 %); stormpump_apiserver 44.4 s (18 %); kubelet 0.2 s (0 %); kubelet_node 7.0 s (3 %); node 0.6 s (0 %); phases overlap by 96.5 s |

### Reboot: power to node Ready

| machine | median s | n | phases (median, share of the total) |
|---|---:|---:|---|
| pve cilium 12.58.x | 19.6 | 4 | firmware 4.9 s (25 %); stormbootx_bootloader_kernel 6.9 s (35 %); initramfs 4.2 s (21 %); stormpump 1.6 s (8 %); apiserver 3.6 s (19 %); stormpump_apiserver 5.1 s (26 %); kubelet 0.5 s (3 %); kubelet_node 0.3 s (1 %); phases overlap by 7.5 s |
| pve cilium 12.61 | 24.7 | 4 | firmware 4.3 s (17 %); stormbootx_bootloader_kernel 7.0 s (28 %); initramfs 3.9 s (16 %); stormpump_apiserver 9.2 s (37 %) |
| pve flowsdn 12.58 | 20.0 | 1 | firmware 4.6 s (23 %); stormbootx_bootloader_kernel 7.1 s (35 %); initramfs 4.0 s (20 %); stormpump 2.1 s (11 %); apiserver 2.8 s (14 %); kubelet 1.1 s (5 %); phases overlap by 1.6 s |
| pve flowsdn 12.61 | 24.7 | 3 | firmware 4.7 s (19 %); stormbootx_bootloader_kernel 6.4 s (26 %); initramfs 4.1 s (17 %); stormpump_apiserver 9.1 s (37 %) |
| Dell R230 12.58 | 192.7 | 1 | kubelet_node 0.1 s (0 %); not in a phase 192.7 s |
| Dell R6415 12.58-12.61 | 187.6 | 3 | firmware 59.8 s (32 %); stormbootx_bootloader_kernel 58.9 s (31 %); initramfs 25.7 s (14 %); stormpump_apiserver 48.6 s (26 %); phases overlap by 5.5 s |
| X9 12.58-12.61 | 225.0 | 4 | firmware 52.0 s (23 %); stormbootx 12.4 s (6 %); bootloader 3.2 s (1 %); kernel 6.5 s (3 %); initramfs 57.2 s (25 %); stormpump 9.7 s (4 %); apiserver 61.9 s (28 %); kubelet 0.5 s (0 %); node 21.9 s (10 %) |

**Start tiers (#810, fix 4):** the node's units no longer all start at once.
stormblock goes first (every other line waits for its hand-over to say
`serving`). The control plane, and what a node needs whether or not its
apiserver comes up (ssh, the console, the NIC pin, RAID, stormupdate), start
right after it. The other 14 services (stormdrive, stormconsole, cadvisor,
ironprom, stormlb, stormvm, …) start `after=rustkube-apiserver`, once the
apiserver's `/healthz` answers. That's an `api` line on the task that places its
static pod, so the wait is for the apiserver itself. Target: R6415 root ready →
Ready 46 → < 25 s, X9 44–87 → < 45 s, all pods no later than before. Not
measured on a node yet.

### Install: power to reported laid, and the flow-over

| machine | installed s | n | flow-over MB/s (median) | validation MB/s (median) | validation s (median) |
|---|---:|---:|---:|---:|---:|
| pve cilium 12.58.x | 136 | 6 | 102 | 425 | 7 |
| pve cilium 12.61 | 93 | 4 | 58 | 418 | 7 |
| pve flowsdn 12.58 | 136 | 1 | 73 | 440 | 5 |
| pve flowsdn 12.61 | 91 | 3 | 48 | 285 | 7 |
| Dell R230 12.58 | 500 | 1 | 14 | 32 | 93 |
| Dell R6415 12.58-12.61 | 370 | 3 | 21 | 65 | 45 |
| X9 12.58-12.61 | 483 | 5 | 15 | 34 | 86 |

### Container start, cold

| machine | median ms | n | kubelet's steps, median ms (share of the kubelet's total) |
|---|---:|---:|---|
| pve cilium 12.58.x | 258 | 4 | scheduled 16 (7 %), volumes 7 (3 %), sandbox 79 (35 %), containers 136 (60 %), report 8 (4 %) |
| pve cilium 12.61 | 328 | 4 | scheduled 13 (6 %), volumes 7 (3 %), sandbox 66 (28 %), containers 160 (68 %) |
| pve flowsdn 12.58 | 228 | 1 | scheduled 14 (8 %), volumes 10 (6 %), sandbox 74 (41 %), containers 86 (48 %), report 10 (6 %) |
| pve flowsdn 12.61 | 290 | 3 | scheduled 13 (7 %), volumes 8 (4 %), sandbox 105 (56 %), containers 82 (44 %), report 5 (3 %) |
| Dell R230 12.58 | 837 | 1 | scheduled 100 (15 %), volumes 10 (2 %), sandbox 180 (27 %), containers 417 (63 %), report 49 (7 %) |
| Dell R6415 12.58-12.61 | 1542 | 3 | scheduled 67 (5 %), wait 6 (0 %), image 6 (0 %), volumes 31 (2 %), sandbox 373 (29 %), containers 665 (52 %), report 91 (7 %) |
| X9 12.58-12.61 | 5423 | 5 | scheduled 377 (8 %), wait 8 (0 %), volumes 28 (1 %), sandbox 424 (9 %), containers 3911 (79 %), report 324 (7 %) |

### Container start, warm

| machine | median ms | n | kubelet's steps, median ms (share of the kubelet's total) |
|---|---:|---:|---|
| pve cilium 12.58.x | 220 | 4 | scheduled 16 (9 %), volumes 7 (4 %), sandbox 78 (44 %), containers 78 (44 %), report 6 (3 %) |
| pve cilium 12.61 | 285 | 3 | scheduled 21 (9 %), volumes 11 (5 %), sandbox 79 (33 %), containers 150 (62 %), report 5 (2 %) |
| pve flowsdn 12.58 | 221 | 1 | scheduled 15 (8 %), volumes 9 (5 %), sandbox 85 (44 %), containers 92 (47 %), report 7 (4 %) |
| pve flowsdn 12.61 | 350 | 2 | scheduled 10 (3 %), volumes 6 (2 %), sandbox 208 (70 %), containers 78 (26 %) |
| Dell R230 12.58 | 652 | 1 | scheduled 72 (13 %), volumes 9 (2 %), sandbox 133 (24 %), containers 380 (70 %), report 20 (4 %) |
| Dell R6415 12.58-12.61 | 1322 | 3 | scheduled 86 (8 %), wait 6 (1 %), volumes 23 (2 %), sandbox 370 (34 %), containers 571 (52 %), report 91 (8 %) |
| X9 12.58-12.61 | 5310 | 4 | scheduled 111 (2 %), wait 8 (0 %), volumes 26 (1 %), sandbox 314 (6 %), containers 4006 (82 %), report 528 (11 %) |

### Claim, cold

| machine | median ms | n | kubelet's steps, median ms (share of the kubelet's total) |
|---|---:|---:|---|
| pve cilium 12.58.x | 462 | 4 | scheduled 50 (18 %), wait 5 (2 %), volumes 70 (25 %), sandbox 74 (27 %), containers 126 (46 %), report 7 (3 %) |
| pve cilium 12.61 | 656 | 4 | scheduled 36 (11 %), volumes 61 (19 %), sandbox 67 (21 %), containers 168 (53 %) |
| pve flowsdn 12.58 | 451 | 1 | scheduled 45 (18 %), volumes 59 (23 %), sandbox 89 (35 %), containers 87 (34 %), report 15 (6 %) |
| pve flowsdn 12.61 | 548 | 3 | scheduled 26 (8 %), volumes 62 (19 %), sandbox 143 (43 %), containers 94 (28 %), report 6 (2 %) |
| Dell R230 12.58 | 1379 | 1 | scheduled 117 (12 %), volumes 292 (29 %), sandbox 160 (16 %), containers 493 (50 %), report 42 (4 %) |
| Dell R6415 12.58-12.61 | 2791 | 3 | scheduled 184 (9 %), wait 7 (0 %), volumes 549 (28 %), sandbox 343 (17 %), containers 1012 (51 %), report 64 (3 %) |
| X9 12.58-12.61 | 9628 | 5 | scheduled 117 (1 %), wait 16 (0 %), volumes 751 (9 %), sandbox 266 (3 %), containers 5928 (67 %), report 52 (1 %) |

### Claim, warm

| machine | median ms | n | kubelet's steps, median ms (share of the kubelet's total) |
|---|---:|---:|---|
| pve cilium 12.58.x | 702 | 4 | scheduled 66 (12 %), wait 6 (1 %), volumes 62 (12 %), sandbox 382 (71 %), containers 84 (16 %), report 7 (1 %) |
| pve cilium 12.61 | 777 | 3 | scheduled 77 (15 %), wait 14 (3 %), volumes 198 (38 %), sandbox 77 (15 %), containers 199 (38 %) |
| pve flowsdn 12.58 | 463 | 1 | scheduled 37 (14 %), volumes 69 (26 %), sandbox 87 (33 %), containers 94 (36 %), report 10 (4 %) |
| pve flowsdn 12.61 | 652 | 2 | scheduled 40 (10 %), volumes 60 (16 %), sandbox 152 (39 %), containers 170 (44 %) |
| Dell R230 12.58 | 8453 | 1 | scheduled 114 (1 %), wait 5 (0 %), volumes 270 (3 %), sandbox 6730 (85 %), containers 917 (12 %), report 20 (0 %) |
| Dell R6415 12.58-12.61 | 7147 | 3 | scheduled 200 (3 %), wait 30 (0 %), volumes 485 (7 %), sandbox 5083 (78 %), containers 720 (11 %), report 58 (1 %) |
| X9 12.58-12.61 | 17002 | 4 | scheduled 310 (2 %), wait 23 (0 %), volumes 1492 (11 %), sandbox 281 (2 %), containers 9270 (70 %), report 516 (4 %) |

### VM start

| machine | Running cold ms | Running warm ms | guest has an address, cold s | guest has an address, warm s |
|---|---:|---:|---:|---:|
| pve cilium 12.58.x | 144 | 132 | 10.4 | 10.6 |
| pve cilium 12.61 | 418 | 382 | 10.9 | 11.2 |
| pve flowsdn 12.58 | 215 | 139 | 10.3 | 10.1 |
| pve flowsdn 12.61 | 513 | 418 | 11.9 | 11.2 |
| Dell R230 12.58 | 1060 | 1209 | 36.8 | 31.0 |
| Dell R6415 12.58-12.61 | 831 | 1438 | 32.1 | 30.3 |
| X9 12.58-12.61 | 4660 | 6309 | 78.9 | 128.7 |

### One hardware reboot, with the times from the logs (R6415, 12.58.4)

| at (s from power) | what | cost |
|---:|---|---:|
| 0-60 | firmware POST | 60 s |
| 60-97 | stormbootx: drivers 25.7 s (6.8 s on the first boot of the same install), NICs 6.0 s (5 s of it asking a port with no link), `press c … wait 5s` 5.15 s | 37 s |
| 97-106 | stormuefi, kernel load | 9 s |
| 106-112 | kernel to initramfs (serial: #660) | 6.2 s |
| 112-120 | initramfs: drivers, in order | 7.5 s |
| 120-126 | initramfs: inventory, state volume, DHCP | 6.8 s |
| 126-141 | initramfs: 4.7 s before asking the forge, claim, slabs 1.4 s, 83 mounts 3.9 s | 14.9 s |
| 141-148 | stormpump: coldplug, re-exec, starts 34 units within 1.2 s | 7 s |
| 148-165 | the engine pages itself in, on a disk 33 other units are reading | 16 s |
| 165-180 | engine handover: 3.2 s checks, stand-down, restore 3.1 s, devices live 8.6 s; I/O on all 85 volumes waits for about 11 s of it | 14.9 s |
| 170-175 | kubelet start: 7.9 s, at about 124 ms per major fault (`logging=1240ms, 10 faults`; 985 ms all told on the first boot's start) | inside the above |
| 182-188 | static pods start once the engine answers; fastetcd 2.9 s, apiserver | 6 s |
| **188** | **node Ready** | |
| 190-221 | cilium's pod: 6 init containers, each with its own root clone, 31 s `wait` (a keep-data install kept the pod from before #664) | 31 s |
| 221-232 | the agent's container starts | 11 s |
| 232-251 | the agent compiles its first datapath template; coredns's ADD waits for it (the last of 4 is done at 263) | 18 s |
| **252** | **coredns running** | |

### What is network and what is not

| | cilium | flowsdn |
|---|---:|---:|
| First boot, node Ready to all pods, pve 12.58 | 15-25 s | 2.2 s |
| First boot, node Ready to all pods, pve 12.61 | 14-15 s | 3.2-5.7 s |
| First ADD after a boot (coredns's), pve | 3.0-3.9 s | 0.6-1.3 s |
| Agent start to its first (last) datapath template | pve 3 (5) s, R230 24 (31) s, R6415 18-22 (31-32) s, X9 46-103 (63-120) s | nothing to compile (objects embedded) |
| Warm ADD, plain pod, pve 12.61 (`sandbox/cni`) | 76 ms | **130 ms** |
| Warm ADD, claim pod | pve 584-1358 ms, R6415 4.7-5.1 s, R230 6.7 s (limiter, #626) | pve 214 ms |

flowsdn is ahead on everything that happens once, and behind cilium on the
ordinary ADD: that is the one flowsdn number to work on. The claim pods' limiter
is cilium's alone.

## The fixes, biggest saving first

Savings are per occurrence and estimated from the measured cost; the fix is what
proves them. Each fix's issue is linked; those already open have this analysis's
numbers and target on them.

| # | fix | phase | measured | cause | expected saving | owner |
|---:|---|---|---|---|---|---|
| 1 | Reboot through kexec | firmware + stormbootx, reboots | 60 s POST + 12-37 s on hardware | a reboot takes the whole firmware path to reach the kernel it already has | **70-95 s per hardware reboot**; cold boots unchanged | stormpump#186, needs stormblock#506 |
| 2 | Keep Cilium's compiled datapath across reboots | CNI, reboot | to the last template: R230, R6415 31-32 s, X9 63-120 s, pve 5 s | templates are in `/var/run/cilium/state/templates`, a host path that does not outlive the boot, so every boot recompiles with clang off the disk | **15-100 s to all pods, reboots on hardware** (needs the cache to reuse them across boots; to be shown) | stormcos-cilium#46 |
| 3 | Validate after flow-over in disk order, or against per-extent hashes | install | 45-96 s of a hardware install at 30-65 MB/s; 7 s on pve | reads go extent by extent on a disk that typically does 150+ MB/s in order, and read forge's copy a second time | **30-70 s per hardware install** | stormblock#544, stormblock#444 |
| 4 | Start the engine first, the control plane next, the rest after the apiserver | stormpump to apiserver | R6415 47 s, X9 44-87 s, pve 9 s | 34 units start within 1.2 s; most are not needed for Ready and compete for an HDD at ~120 ms per major fault, and I/O stalls in the handover | **15-40 s per hardware boot** | stormpump#212, stormpump#109, stormblock#484, #810 |
| 5 | Lay and copy for spinning disks | install | flow-over 14-21 MB/s overall, 42-75 MB/s while moving; first root ready 52-98 s | moves are small and out of order, and drive-managed SMR collapses under them | **up to 100 s per X9 install**, 30-50 s on the Dells | stormblock#490 |
| 6 | Create endpoints without Cilium's limiter | warm claim, CNI | R230 6.7 s, R6415 5 s, pve 0.6-1.4 s of each new claim pod | Cilium's endpoint-create limiter (#626) | **5-7 s per claim pod on hardware**, 0.5-1 s on pve; flowsdn has no limiter | stormcos-cilium#38, rustkube-node#310 |
| 7 | Container start on the X9s | containers step | 3.6-5.9 s (R230 0.38 s, pve 0.08 s) | runtime and engine answers in seconds on SMR: clones, `VolumeRegister`, `Query` | **3-5 s per container, X9** | rustkube-node#311, stormpump#199, stormblock#521 |
| 8 | Break down and shorten the guest's own boot | VM guest-up | pve 10-11 s, Dells 22-37 s, X9 76-156 s | not known yet: a VM is Running in 0.1-0.4 s on pve, the rest is inside the guest and no step is recorded | **3-6 s on pve, 10-20 s on a Dell, if a direct kernel boot or a smaller image proves out** | stormvm#111, rustkube-node#281, rustkube-node#190 |
| 9 | Parallel initramfs on hardware | initramfs | drivers 7.5-11.5 s, network 7-11 s, clock 5-8.4 s (X9), 4.7 s before the forge question | steps run one after another, and the clock and forge waits are in line | **8-15 s per hardware boot** | stormblock#545 |
| 10 | Handover stand-down | apiserver | 5.1 s on every boot since v23.16.0 (0.15 s before) | stormblock#538 | **5 s on every machine, every boot**; a fifth of a pve reboot | stormblock#538 |
| 11 | No 5 s pause on a `local` intent | stormbootx, reboots | 5.0-5.4 s | `press c for the network console, or wait 5s` is shown for the ordinary case as for a failure | **5 s on every machine, every reboot** | stormbootx#189 |
| 12 | stormbootx on hardware | stormbootx | R6415 18-37 s, X9 12-27 s, R230 11-12 s, pve 1 s; drivers 7-26 s, `lease+engine` 10.2 s on some X9 boots, 5 s asking a port with no link | binding every platform driver and asking every port; not broken down yet | **5-20 s per hardware network boot** | stormbootx#168, stormbootx#99 |
| 13 | Kernel to the console quietly, and deferred page init | kernel | 5.2 s serial of 5.7-7.2 s on X9; memmap 0.5-1.7 s | 8250 is synchronous (#660), struct pages (#661) | **5 s + 0.5-1.7 s per hardware boot** | #660, #661 |
| 14 | Pallet listing | stormuefi | 3-3.5 s | stormuefi#25 | **2-3 s per boot** | stormuefi#25 |
| 15 | flowsdn's ordinary ADD | sandbox | 130 ms warm (cilium 76 ms), 90-264 ms in a burst | not known yet; no step timing in the ADD | **100 ms per pod**; half of a warm container start | flowsdn#396 |
| 16 | flowsdn on the record | CNI, boot | no hardware sample; the agent's log has no timestamps; `identities-watch` backs off to 16 s on a 404 during start | | the data the flavour choice needs | flowsdn#397, flowsdn#321 |
| 17 | VM's control-socket wait | VM start | 103-331 ms, new in 12.61; `report` 8 → 74-139 ms | the wait for the hypervisor's socket (rustkube-node #303) sits at a flat ~102 ms, which looks like a poll interval | **100-200 ms per VM**, VM Running back to about 130 ms on pve | rustkube-node#325 |
| 18 | Kept pods keep their old specs | CNI, keep-data install | 6 init containers and 31-51 s `wait` on the R6415 on 12.61 (about 1 s on a fresh install) | the pod `cilium-7b046` survives installs, from before #664 | **30-50 s, keep-data nodes** | #811 |

Earlier findings folded in: **#626** is fix 6. **#596** closed (12.58 back at
12.27's numbers); its +5 s on 12.61 is fix 10. **stormpump#186** is fix 1.
**#661** and **#660** are fix 13. **stormblock#448** shipped in 12.61 and is why a
pve install fell from 136 s to 91-93 s (its flow-over waits 20 s for the boot, not
90 s): the same grace does not account for hardware's 370-500 s, where fixes 3 and
5 are the rest.

The X9s' SMR drive is the limit behind fixes 5 and 7. The owner decided on
2026-11-20 against new drives: the speed comes from software (#942).

Measuring gaps, also filed: phase stamps on hardware (stormcentral#1231),
stormcentral#1182, #1183, #1081.

## The SMR machines since (#942, read 2026-12-29)

Installs of 14.13 to 14.17, whose engines have the sequential writes of
stormblock#723. The same measures as the tables above.

| machine | n | installed s | flow-over MB/s | validation MB/s | first boot to Ready s | reboot to Ready s |
|---|---:|---:|---:|---:|---:|---:|
| Dell R230, 12.58 | 1 | 500 | 14 | 32 | 244 | 193 |
| Dell R230, 14.13-14.17 (median) | 6 | 539 | 40 (28-105) | 48 | 419 | 285 |
| X9, 12.58-12.61 (median) | 5 | 483 | 15 | 34 | 252 | 225 |
| X9 server7, 14.13 | 1 | 849 | 12 | 10 | 198 | 179 |

- The Dell's flow-over is about three times as fast. Its install is not shorter.
- One X9 sample: its boots are faster, its install and flow-over are not. Its
  workloads phase took 307 s of that boot; the cause is not known.
- The Dell loses about 90 s of every boot, reboots included, between the
  bootloader and the kernel. It is not the disk (stormcentral#2609).
- The carry of a node's containers, #723's own case, is not in these numbers:
  the three installs whose logs are kept wiped the drive first
  (stormcentral#1823), so there was nothing to carry.

## Targets

For a healthy release on the machine as it is, with the fixes above. Today's
figure is the median in the tables; *guest* is `vm_guest_up`, *Running* is the VMI
reaching Running.

| | pve VM | Dell (R230, R6415) | X9 blade (SMR) |
|---|---:|---:|---:|
| Cold boot to node Ready | 25.5 → **< 20 s** | 190-244 → **< 150 s** | 252 → **< 180 s** |
| Reboot to node Ready | 24.7 → **< 14 s** | 188-193 → **< 75 s** | 225 → **< 100 s** |
| Node Ready to all pods, first boot, cilium | 15 → **< 6 s** | 30+ → **< 15 s** | 60+ → **< 30 s** |
| Node Ready to all pods, first boot, flowsdn | 3.2 → **< 3 s** | not measured → **< 5 s** | not measured → **< 10 s** |
| Install, power to laid | 91-93 → **< 60 s** | 370-500 → **< 250 s** | 483 → **< 360 s** |
| Warm container | 285-350 → **< 200 ms** | 652-1322 → **< 500 ms** | 5310 → **< 1.5 s** |
| Warm claim | 652-777 → **< 400 ms** | 7147-8453 → **< 1.5 s** | 17002 → **< 5 s** |
| Warm VM Running | 382-418 → **< 200 ms** | 1209-1438 → **< 1 s** | 6309 → **< 2 s** |
| Warm VM guest | 11.2 → **< 8 s** | 30-31 → **< 15 s** | 129 → **< 45 s** |
| flowsdn warm ADD | 130 → **< 50 ms** | not measured → **< 100 ms** | not measured → **< 300 ms** |

## Reproducing this

```bash
curl -s -H "Authorization: Bearer $(cat "$STORMCENTRAL_TOKEN_FILE")" \
    http://stormcentral.g8.lo/api/v1/metrics > tmp/metrics.json
tools/speed/tables.py tmp/metrics.json
```

The causes: `/var/lib/stormcentral/bootlog/<machine>-<started>/` on the stormcentral
VM holds each install's `console.log` + `console.times`, `pods.log` (the kubelet's
`Pod … started:` and `VMI … started:` lines carry every step) and `install.log`.
