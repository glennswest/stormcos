# stormcos architecture

> **Pre-pivot plan (2026-07/08), kept as history (2026-09-30).** This describes
> the design before the stormblock pivot: rspacefs, CRI-O, systemd as init,
> "OpenShift shape always wins" (since superseded by README Rule 1), KubeVirt.
> None of that is how a node works now. For today: [README](../README.md) (what
> a node is made of, ports), [BOOT.md](BOOT.md) (the boot chain as built),
> [goldens.md](goldens.md) (build and release), [STORAGE.md](STORAGE.md).

Scope decision (2026-07-16): **one edition ships — kubernetes**. Single-node
vs multi-node is deployment config. Node roles (stormblock server, stormfork
host) are activated per node by the TOML manifest; the image carries all role
components.

## Repo layout

| Path | Contents |
|---|---|
| `crates/stormcos-manifest` | Node manifest schema — the single declarative node config (MachineConfig equivalent, issue #9); today `/state/config/stormcos.toml`, with `[cluster]` (role, name, endpoint, CA pin, #268), `[network]` (type, interfaces, #28) and `[kernel] optional` (module images a node takes, #276) |
| `deploy/` | today's build: `build-goldens.sh`, the image spec (`image.toml`), `manifests/`, `members/` (traced members, #447), `compose-release.py`, `test/` |
| `scripts/` | `add-component.py` and the release-metadata helpers |
| `tools/` | `fs-scale`, `pb-scale`: filesystem and engine scale measurements (docs/SCALE.md, docs/STORAGE.md) |
| `editions/` | Edition definitions (`kubernetes.toml`) |
| `config/` | `stormcos.example.toml` — annotated node manifest |
| `kernel/` | RHEL-kABI kernel selection + config requirements (issue #10) |
| `drivers/` | Driver-layer definitions + pipeline doc (issue #8) |
| `containers/` | Dev containers (driver-devkit); build-time only, never on nodes |
| `build/` | **Output artifacts only** — gitignored |

## Donor map: what comes from where

Surveyed 2026-07-16 (stormbase @0.3.0, rspacefs @0.2.0, rspaced @0.1.0,
zeroboot @0.2.0). "Proven" = validated end-to-end in the donor repo.

### stormblock (`../stormblock`) — the root-device + image store, proven

- `src/boot.rs` `BootManager`: release templates (golden image volumes) +
  per-machine COW snapshots; emits `root=/dev/ublkb0
  stormblock.volume=<id> stormblock.server=<addr>` cmdline + initramfs
  `boot.toml`.
- `src/migrate.rs` `migrate_to_local`: remote → local via RAID1
  add/rebuild/remove — the "flow over while running" primitive.
- `src/boot_iscsi.rs`: attach remote target as BlockDevice → slab-format →
  multi-volume partitioned disk (ESP/boot/root/swap/home) → per-partition
  ublk export → live-migrate to local disk. The stormcos install flow is
  this pattern generalized (nvme-tcp preferred transport).
- Slab extent store + thin volumes + COW snapshots + ublk server (6.0+,
  URING_CMD) — the image/layer store. 246 tests pass on macOS (FileDevice
  backend), so build-time artifact tooling can drive it portably.

### stormblock-csi (`../stormblock-csi`) — kube-level stormblock control

CSI driver (controller + node plugins) + wandering-RAID1 operator: PVC →
stormblock volume (nvme-tcp / ublk attach), snapshots/clones via
`VolumeSnapshot`/`dataSource`, master local to the pod with a prestaged
slave on another worker. Ships in the kubernetes edition's image store as
containers; stormfork bypasses the PVC path and drives stormblock directly.

### rspace_registry (`../rspace_registry`, qregistry pattern) — node registry

**The platform's registry** (decision 2026-07-17). OCI Distribution v1.1
head over rspacefs storage; v0.2 already ships the two mechanisms stormcos
needs:

- **MultiStore**: N storage partitions — reads fall through in order,
  writes go to a fixed primary, background reconciler copies primary →
  secondaries. Maps directly onto our boot model: the preloaded
  image-store volume is a read-only fall-through partition, node-local
  writable storage is the primary, and the active-partition pivot is
  explicitly an external component's job (a systemd unit driving the
  registry, during flow-over — see "init model" below).
- **RepoRouter**: per-repo storage roots via longest-prefix glob — lets
  platform images, workload images, and agent guest templates live in
  distinct store areas under one head.

On stormcos nodes it serves the preloaded image-store volume;
pull-through writes store-native layers (see "Container image store").

### stormbase (`../stormbase`) — the foundation, proven

- **Image pipeline shape**: mksquashfs rootfs → `veritysetup format` →
  busybox initramfs → root → GPT image with ESP / Root-A / Root-B / State /
  Data, systemd-boot with A/B fallback entries. The emitted root artifact becomes a
  **stormblock-format release volume** (A/B partition slots are replaced by
  stormblock snapshots). NB: stormbase's `switch_root → stormd PID 1` is an
  **appliance** init; stormcos does not follow it (see "init model").
- **Reused from stormbase**: stormctl, stormpull, stormreg, stormbundle
  (air-gap), storm-installer, cosign verification, CloudID client. stormd
  itself is **not** used on stormcos nodes.
- **Manifest heritage**: `storm-common/src/config.rs` NodeConfig — our
  stormcos-manifest is its successor (edition/pool/boot-mode aware).
- **Edition system heritage**: `editions/*.toml` + `storm-installer/src/edition.rs`.

### rspacefs (`../rspacefs`) — layering + verification substrate, working

- `rspacefs-core` LayerFS (userspace overlay: whiteouts, copy-up),
  `rspacefs-verity` (userspace Merkle/dm-verity analog, pinned-digest loads),
  `rspacefs-fuse` mount daemon (FUSE_PASSTHROUGH on ≥6.9), `rspacefs-pvc`
  (`capture_layer` → tar+zstd content-addressed revision; `pivot_upper`
  atomic upper swap).
- **Role in stormcos**: build-time edition layer composition + runtime
  container-image storage (CRI-O mount_program) — qregistry already runs a
  registry on it in production style. It is **not** the root-device or OS
  update mechanism; that's stormblock snapshots (clone-swap-reboot).

### rspaced (`../rspaced`) — build-tool + boot-services donor

- `rspaced-oci`: proven OCI v2 pull client (anon + pull-secret auth).
- `rspaced-pack`: proven layer extraction into rspacefs layer dirs +
  content-addressed store with provenance chain (compressed digest → diff_id
  → verity root), validated over a 188-component / 58 GB payload, 0 failures.
- `compose_rspaced`: the compose-CLI concept — version→artifact→OCI-image
  mapping, online/offline staging, `verify` re-check; ISO emission proven,
  PXE/raw/qcow2 stubbed.
- `rspaced_agent/DESIGN.md`: the boot-agent design (live-boot → pull → verity
  digest pinned on kernel cmdline → overlay → switch_root, same-kernel
  pivot). Design-only; code is hello-world. stormcos's netboot path (issue
  #3) supersedes it.

### zeroboot (`../zeroboot`) — concept donor only

Sub-ms VM CoW forking (memory `MAP_PRIVATE` fan-out from one immutable
snapshot) — the mental model for O(1) provisioning. **No netboot/PXE/nvme-tcp
code exists there**; root-on-stormblock netboot is built fresh in stormcos +
stormblock. (The fork engine itself is stormfork's concern, not ours.)

## Governing principle: OpenShift shape always wins

Decision 2026-07-19: stormcos is a **data-center** product. Whenever there is
a fork in how something is structured or run, **follow the OpenShift/RHCOS
convention** — systemd PID1, control plane as kubelet-managed static pods,
Ignition/MachineConfig-style first-boot, operators for orchestration, CSI for
storage, CNI for networking. The storm-native projects (stormblock, rspacefs,
rustkube, ironprom, …) replace the *implementations* behind that shape; they
do not change the shape the cluster presents. When in doubt, do what OpenShift
does.

## Init model: the OpenShift/RHCOS stack, not an appliance init

Following the principle above (data-center product), stormcos uses the
OpenShift/RHCOS node model rather than a bespoke init.

- **PID1 = systemd**, supplied by the base layer (Rocky 10, RHEL10 kABI).
  Every node component runs as a real systemd unit (the `.service` files the
  component repos ship — rustkube, rustkube-node, cadvisor, stormblock — are
  used as-is), a kubelet static pod (control plane), a CRI-O `mount_program`
  (rspacefs), or a per-op helper (VMMs, criu).
- **First-boot config = CloudID metadata + the TOML manifest** — our
  Ignition/MachineConfig equivalent.
- **Immutability + upgrade = stormblock clone-swap** — our rpm-ostree
  equivalent (A/B slots replaced by COW snapshots).
- **Node orchestration = systemd units + operators**: the flow-over pivot and
  the registry active-partition pivot are systemd units driving stormblock /
  rspace_registry, not a monolithic init daemon.
- **stormd is not used on nodes** — it was designed for appliances / minimal
  scratch containers; it belongs (if anywhere) to the agent-guest tier.

## Boot model: root-on-stormblock everywhere, RAID1 flow-over

Foundational flow (design decision 2026-07-16): the boot artifact is a disk
image/ISO = kernel + initramfs + **release image volume in stormblock
format**. There is one root mechanism for every node:

```
boot (ISO, PXE, or installed disk)
  → kernel + initramfs (stormblock client inside)
  → attach source volume: ISO payload | remote stormblock (nvme-tcp/iSCSI)
                          | local slab (already installed)
  → per-machine COW snapshot of the release template (BootManager)
  → export root via ublk (root=/dev/ublkb0) → switch_root
  → kubelet up as fast as possible — no install step blocks boot
```

**The clone is a RAID1 concept** ("flowing over"): when a node boots from a
remote/ISO source and has local media, a background path (a systemd unit on
the running system, post-switch_root) slab-formats the destination disk and
adds it as a RAID1 member of the root volume (`stormblock migrate_to_local`).
Content syncs live behind the running system; once synced, the local member
is primary and the node is installed — it never stopped running. Diskless
nodes simply keep the remote member forever.

- provision = COW snapshot (O(1))
- install   = RAID1 flow-over while running
- upgrade   = new release template → clone-swap-reboot
- rollback  = the previous snapshot that's still there (keep_releases)

**Upgrade headroom rule**: a node's slab must always have room to pull the
*next* release's boot image while the current one runs — local media is
sized for at least `(keep_releases + 1) × release image size` plus
image-store growth. Upgrade staging is a background pull of release N+1
volumes into the local slab; the swap itself is just a reboot into the new
COW snapshot.

**CoW verified in stormblock** (`volume/snapshot.rs`): `create_snapshot`
clones the extent map in the GEM and ref-counts shared slab slots; writes
to source *or* snapshot copy-on-write (`ThinVolumeHandle::cow_write`).
Snapshots are independent, writable clones — VM cloning uses the same
primitive. Caveat: `inc_ref` hits disk per allocated slot, so a clone is
O(allocated extents), not O(1) — fine for node provisioning; stormfork's
sub-ms fork budget will want batched/lazy refcount updates (upstream
stormblock work item).

## Container image store: preloaded rspacefs + node registry

Goal: **the node never pulls to boot, and a pulled image is ready for
immediate use** — no unpack step anywhere.

The release artifact carries a second stormblock volume next to root:

| Volume | Contents |
|---|---|
| `boot-template-stormcos-<release>` | OS rootfs |
| `image-store-stormcos-<release>` | **rspacefs layer store**, preloaded at build time with every `kind = "container"` edition component (Cilium, Multus, pause, …) as extracted layer dirs + verity manifests |

Both volumes get per-machine COW snapshots and both flow over to local
media with the same RAID1 mechanism — when kubelet starts, every image the
edition needs is already local, mountable in place.

On top of that store runs **rspace_registry** (the qregistry pattern: OCI
Distribution v1.1 head, per-repo rspacefs storage) as the node's registry —
delivered as the **system-registry static pod**
(`containers/system-registry/`): a FROM-scratch image preloaded in the
image-store volume, run by kubelet from `/etc/kubernetes/manifests` on
`127.0.0.1:5000`, so it is never pulled through itself:

- CRI-O's storage uses `rspacefs-mount` as mount_program; its registry
  config points at the local head.
- Image already in the store → "pull" is a metadata operation, instant.
- Image not in the store → the head pull-throughs from configured upstream
  mirrors and writes **store-native form directly** (rspaced-pack style:
  extract to layer dirs, verity manifest, content-addressed) — the moment
  the pull completes, the image mounts with zero unpacking.
- Layer verity roots chain into the release provenance (rspaced-pack
  heritage), so image integrity is verified at mount, not just at pull.
- Partition layout (rspace_registry MultiStore): the preloaded
  image-store snapshot is a **read-only fall-through partition**; the
  node-local writable area is the **primary** (pull-through lands there).
  On upgrade, the new release's store snapshot replaces the read-only
  partition — a systemd unit performs the pivot (active-partition changes
  are external to the registry by design).

### Workload tiers — don't conflate them

| Tier | Runtime path | Storage |
|---|---|---|
| **Containers** | kubelet + CRI-O (rustkube-node lineage) | image store (rspacefs) + PVCs of the built-in `stormblock` class (the kubelet clones a sealed blank over ublk; no CSI) |
| **Full VMs** | **KubeVirt** — the standard virtualization story | stormblock volumes cloned from goldens by stormvm (wandering RAID1); no CSI |
| **AI-agent microVMs** | **stormfork + stormvisor-guest** — new functionality for agents; fork/boot budgets are **milliseconds**, so nothing on this path may touch the K8s API or a volume object per sandbox | two-plane model below |

### Agent microVM plane (stormfork + stormvisor-guest, decided 2026-07-16)

Fork-host nodes serve **agent microVMs** with a two-plane storage model
(stormvisor-guest PLAN.md decision 2) — this tier exists because a PVC
round-trip costs seconds and agent forks get milliseconds:

- **Rootfs plane = rspacefs**: guest templates are read-only rspacefs
  layers (base: agent + minimal userland; tools layer) — shared in host
  page cache across every clone on the node, with a small ephemeral
  writable upper per clone. Served to the guest as plain virtio-blk by an
  **in-process backend inside the VMM** (stormfork#8) — no FUSE mount, no
  loop device, no network, no per-sandbox volume object.
- **Data plane = stormblock**: durable volumes (RAID1, wandering,
  NVMe-oF), attached on request via the direct API (not PVC) for data
  whose lifetime exceeds its VM.

What this means for the stormcos image: guest template layers and the
**guest kernel** (direct kernel boot — the kernel is the only other
host-side boot artifact; guests have no initramfs, no bootloader) are
artifacts in the **same rspacefs image store**, distributed through the
node registry like any image. `[stormfork] template_cache_gib` in the
manifest budgets that store area. The guest sees only virtio-blk on both
planes — rspacefs and stormblock are host-side machinery. Guest kernel:
compat Linux (microVM config) as the M1 bridge; **Asterinas adopted as
the destination** (hardened mode gate).

The layer/image store is **stormblock volumes + templates + COW snapshots —
already built, not recreated here**. rspacefs plays the *build-time* layer
composition role (edition rootfs assembly) and the *runtime* container-image
storage role (CRI-O mount_program), not the root-device role. stormfs (the
loopbackfs-replacement lineage: POSIX files directly on stormblock volumes)
serves file-plane needs like shared storage; not in the boot path.

Cold-start rule (issue #4): remote-rooted boot depends on stormblock, so
stormblock server + control-plane nodes keep local boot media. Power-on
order: storage nodes → stormblock quorum → control plane → diskless fleet.
Enforced in the manifest: `stormblock.server = true` + `boot.mode =
"netboot"` is a parse error.

## Build flow (all build-time work in dev containers — README rule 1)

```
kernel pin (issue #10: Rocky for releases, Stream tracked in CI)
   │
   ├─ driver devkit (containers/driver-devkit, ARG KVER)
   │    dnf install vendor kmod/firmware RPMs → depmod/weak-modules
   │    → MOK-sign → extract /lib/modules,/lib/firmware
   │    → rspacefs driver layer                    (issue #8)
   │
stormblock image build --spec deploy/image.toml   (issue #1; stormcos-compose retired, #42)
   base + driver layers + edition layer + config  (rspacefs composition)
   → rootfs → release image volume in stormblock format
   → ISO/PXE artifact (kernel + initramfs + payload volume)
   → platform-release payload (cosign-signed)
CI gate: fail if any toolchain binary lands in an image;
         kernel bump ⇒ rebuild all driver layers or fail release
```

## Orchestration (issue #9)

platform-version-operator + stormos drive rollouts per `node.pool` with
health gates: layer-swap for local-boot pools, clone-swap-reboot for netboot
pools. No separate MCO — the manifest + swap mechanics collapse it.

## Issue map

| Issue | Deliverable | Repo home |
|---|---|---|
| #1 | compose pipeline | `deploy/build-goldens.sh` + `stormblock image build` (stormcos-compose retired, #42) |
| #2 | atomic update/rollback = clone-swap-reboot over stormblock snapshots | stormblock BootManager + version-operator wiring |
| #3 | boot path: initramfs stormblock attach → ublk root → RAID1 flow-over | new crate `stormcos-initramfs` (planned) + stormblock |
| #4 | cold-start order | manifest validation (done, v0) + bootstrap drill docs |
| #5 | kubernetes edition | `editions/kubernetes.toml` (v0 done) |
| #6, #7 | compute/storage roles | folded into kubernetes edition as manifest-activated roles |
| #8 | driver layers | `drivers/` + `containers/driver-devkit` |
| #9 | manifest schema + rollout | `crates/stormcos-manifest` (v0 done) |
| #10 | kernel selection | `kernel/README.md` (position: Rocky pin / Stream track) |
