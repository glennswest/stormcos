# stormcos

**Storm CoreOS — the platform's one operating system.** A rebuild of stormbase into an FCOS-class immutable image OS, storm-native from first boot: stormblock, stormfork, and rspacefs aren't add-ons, they're the reason the OS exists. Editions cover every node role; Talos/FCOS/RHCOS are not used anywhere in the platform.

Planning: `kubespecs/platform-gap-analysis.md` §1.1. Donor repos: **stormbase** (foundation), **rspaced/compose_rspaced** (boot services + build tool concepts), **zeroboot** (netboot-root concept).

## Rules

1. **OpenShift shape always wins.** This is a data-center product. When there's a fork in how something is structured or run — PID1, control-plane topology, provisioning, storage, networking — follow the OpenShift/RHCOS convention (systemd PID1, control plane as kubelet-managed static pods, Ignition/MachineConfig-style first-boot, operators for orchestration). Storm-native pieces (stormblock, rspacefs, rustkube) replace *implementations* behind that shape, they don't change it.
2. **Runtime-only userland.** Nodes ship runtime binaries: kubelet, CRI-O, Cilium agent (precompiled CO-RE eBPF), drivers/firmware. **No compilers, no build toolchains — ever.** All build-time tooling runs in dev containers.
3. **Everything we originate is Rust.**
4. **Immutable + verified**: read-only root, dm-verity, cosign-verified images, no package manager, no interactive shell in production editions.

## Components

### Foundation (from stormbase)

| Component | Role |
|---|---|
| Immutable root (squashfs + dm-verity) | Verified, read-only OS image |
| **TOML manifest** | Single declarative node config (the MachineConfig equivalent) |
| **Edition system** | Purpose-built images per role from one build system |
| **CloudID** | EC2-compatible metadata: per-node identity, SSH keys, Ignition/Kickstart templates (first-boot config, the OpenShift Ignition equivalent) |
| **PID1 = systemd** (OpenShift/RHCOS model) | Data-center node init; components run as systemd units. Reused Rust tools: stormctl, stormpull, stormreg (control, image pull, registry). *stormd is not used on nodes — it's an appliance init* |
| cosign verification, kernel lockdown, seccomp/AppArmor/userns | Host security posture |
| Air-gap image bundles, multi-arch (x86_64/aarch64), <5s boot | Operational envelope |

### Kernel & drivers

| Component | Role |
|---|---|
| **Kernel: RHEL-kABI lineage** (CentOS Stream / AlmaLinux / Rocky builds) | The stable-kABI contract is what makes the **entire RHEL driver ecosystem work unmodified**: vendor kmod RPMs (NVIDIA precompiled-for-RHEL, Mellanox/Broadcom NIC, HBA, DPU) load as-is. Consume vendor-published + rebuild-project packages only — no Red Hat binaries redistributed |
| **Driver-layer pipeline** (build-time) | RPM is a build-time format only: dev container installs kmod/firmware RPMs against the target kernel → depmod/weak-modules → **MOK-sign modules** (secure boot/lockdown) → extract `/lib/modules` + `/lib/firmware` → emit as an rspacefs **driver layer**, composed per edition. No rpm/dnf on nodes, ever |
| Source-only drivers | Built in the same dev container (our driver-toolkit equivalent) in CI; `.ko` output joins the driver layer |

### Filesystem & updates (the FCOS-class part)

| Component | Role |
|---|---|
| **rspacefs** | Pure-Rust userspace OverlayFS + dm-verity, CoW — build-time edition layer composition + runtime container-image storage (loopbackfs replacement lineage; qregistry runs on it) |
| **Image store + node registry** | Preloaded rspacefs layer store ships **inside the boot image** as a second stormblock volume and flows to the RAID1'd disk with root — nodes never pull to boot. **rspace_registry** head serves the store on-node: a pull that's present is metadata-only; a network pull lands store-native (extracted + verity) — **a pulled image is ready for immediate use** |
| Update flow | OS images are **platform-release payload artifacts**: release image volumes in **stormblock format**. All nodes: upgrade = stormblock **clone-swap-reboot**, rollback = the snapshot that's still there. Install = boot from source (ISO/remote) and **RAID1 flow-over** to local disk while running. Orchestrated per pool by **platform-version-operator** + stormos |

### Storage & boot

| Component | Role |
|---|---|
| **stormblock client** | nvme-tcp/iSCSI initiator + ublk; **root-on-stormblock for every node**: root = COW clone of the release image volume (provision O(1)), boot immediately from ISO/remote source, then **RAID1 flow-over** to local media in the background — kubernetes is up before the install finishes |
| PXE path | **pxemanager** + **baremetalservices** (hardware discovery) → CloudID → attach root clone |
| Cold-start rule | **Storage-edition and control-plane nodes keep local boot media** — the cluster must self-host before netboot exists. Bootstrap order: storage nodes → control plane → diskless fleet |

### Virtualization & fork hosting

| Component | Role |
|---|---|
| KVM + **Cloud Hypervisor / Firecracker** | microVM substrate |
| **stormfork host** | Fork daemon baked into compute edition: whole-VM CoW fork (memory `MAP_PRIVATE` × rspacefs/stormblock disk), hibernate/resume, per-clone eBPF NAT shim |
| CRIU | Container checkpoint/restore tier (stormbase heritage) |
| Agent-microVM guest images | From **stormvisor-guest** — **AI-agent tier only** (containers = kubelet/CRI-O; full VMs = KubeVirt; agents = stormfork microVMs at ms budgets). Guest rootfs = **rspacefs template layers** in the node image store (page-cache-shared across clones, ephemeral upper per clone, served by stormfork's in-process virtio-blk backend); durable agent data = stormblock direct API (no PVC round-trip); guest kernel = direct-boot artifact (compat Linux bridge; **Asterinas adopted** as destination) |

### Kubernetes node stack (kubernetes edition)

| Component | Role |
|---|---|
| **kubelet** (upstream) → **rustkube-node** (as totrust boundaries go green) | Conformance-honest now, Rust long-term |
| **CRI-O** | CRI (version-locked to the K8s rebase) |
| **Cilium agent** (CO-RE) + Multus | CNI (decided) + secondary networks for VMs |
| **stormvisor** shim | RuntimeClass for sandboxed pods (parallel track) |
| **stormblock-csi** | CSI driver + wandering-RAID1 operator — kube-level control of stormblock (default StorageClass); stormfork bypasses PVC and hits stormblock directly |

### Networking & observability

| Component | Role |
|---|---|
| **stormnet** | eBPF dataplane for storm-native (non-K8s) deployments and future full-VM fork identity |
| Node metrics | cadvisor (Rust) + node exporters → ironprom/Prometheus stack |

## Editions

One edition ships: **kubernetes** (control plane/storage nodes boot local per the cold-start rule; workers netboot). Single-node vs multi-node is a deployment choice, not a separate image. Node roles (stormblock server, stormfork host) are selected per node via the TOML manifest, not via separate editions. The edition system remains in the build tooling, so a future role is a new TOML — not a new build system.
