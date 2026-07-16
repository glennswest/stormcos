# stormcos architecture

Scope decision (2026-07-16): **one edition ships — kubernetes**. Single-node
vs multi-node is deployment config. Node roles (stormblock server, stormfork
host) are activated per node by the TOML manifest; the image carries all role
components.

## Repo layout

| Path | Contents |
|---|---|
| `crates/stormcos-manifest` | Node manifest schema — the single declarative node config (MachineConfig equivalent, issue #9) |
| `crates/stormcos-compose` | Edition image composer CLI (issue #1): base + driver layers + edition layer |
| `editions/` | Edition definitions (`kubernetes.toml`) |
| `config/` | `stormcos.example.toml` — annotated node manifest |
| `kernel/` | RHEL-kABI kernel selection + config requirements (issue #10) |
| `drivers/` | Driver-layer definitions + pipeline doc (issue #8) |
| `containers/` | Dev containers (driver-devkit); build-time only, never on nodes |
| `build/` | **Output artifacts only** — gitignored |

## Donor map: what comes from where

Surveyed 2026-07-16 (stormbase @0.3.0, rspacefs @0.2.0, rspaced @0.1.0,
zeroboot @0.2.0). "Proven" = validated end-to-end in the donor repo.

### stormbase (`../stormbase`) — the foundation, proven

- **Image pipeline shape**: mksquashfs rootfs → `veritysetup format` →
  busybox initramfs (DHCP → verity root → `switch_root` → stormd PID 1) →
  GPT image with ESP / Root-A / Root-B / State / Data, systemd-boot with A/B
  fallback entries. stormcos-compose reimplements this in Rust with rspacefs
  layers replacing the monolithic squashfs-per-edition.
- **Runtime userland**: stormd (init/supervisor), stormctl, stormpull,
  stormreg, stormbundle (air-gap), storm-installer, cosign verification
  (`stormd/src/cosign.rs`), CloudID client (`stormd/src/cloud.rs`).
- **Manifest heritage**: `storm-common/src/config.rs` NodeConfig — our
  stormcos-manifest is its successor (edition/pool/boot-mode aware).
- **Edition system heritage**: `editions/*.toml` + `storm-installer/src/edition.rs`.

### rspacefs (`../rspacefs`) — layering + verification substrate, working

- `rspacefs-core` LayerFS (userspace overlay: whiteouts, copy-up),
  `rspacefs-verity` (userspace Merkle/dm-verity analog, pinned-digest loads),
  `rspacefs-fuse` mount daemon (FUSE_PASSTHROUGH on ≥6.9), `rspacefs-pvc`
  (`capture_layer` → tar+zstd content-addressed revision; `pivot_upper`
  atomic upper swap).
- **Gap stormcos owns**: there is **no deployment/slot manager** — atomic OS
  update/rollback (issue #2) is built here on top of pinned-verity mounts +
  `pivot_upper`/`capture_layer` primitives.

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

## The two boot/update paths

```
local boot (control-plane / stormblock-server nodes):
  ESP → kernel+initramfs → dm-verity base → rspacefs layer set (release N)
  upgrade  = stage release N+1 layers, atomic switch on reboot (issue #2)
  rollback = boot the retained N-1 layer set (keep_releases)

netboot (workers):
  PXE (pxemanager) → discovery (baremetalservices) → CloudID identity
  → initramfs nvme-tcp attach → root = stormblock COW clone of the
    release image volume (issue #3)
  provision = clone (O(1)) · upgrade = clone-swap-reboot · rollback = snapshot
```

Cold-start rule (issue #4): netboot depends on stormblock, so stormblock
server + control-plane nodes keep local boot media. Power-on order: storage
nodes → stormblock quorum → control plane → diskless fleet. Enforced in the
manifest: `stormblock.server = true` + `boot.mode = "netboot"` is a parse
error.

## Build flow (all build-time work in dev containers — README rule 1)

```
kernel pin (issue #10: Rocky for releases, Stream tracked in CI)
   │
   ├─ driver devkit (containers/driver-devkit, ARG KVER)
   │    dnf install vendor kmod/firmware RPMs → depmod/weak-modules
   │    → MOK-sign → extract /lib/modules,/lib/firmware
   │    → rspacefs driver layer                    (issue #8)
   │
stormcos-compose edition kubernetes --arch <a>     (issue #1)
   base (squashfs+verity) + driver layers + edition layer + config
   → bootable image (local) + netboot image volume artifact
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
| #1 | compose pipeline | `crates/stormcos-compose` |
| #2 | atomic update/rollback (deployment manager over rspacefs) | new crate `stormcos-deploy` (planned) |
| #3 | netboot root path (initramfs nvme-tcp + CloudID) | new crate `stormcos-initramfs` (planned) + stormblock |
| #4 | cold-start order | manifest validation (done, v0) + bootstrap drill docs |
| #5 | kubernetes edition | `editions/kubernetes.toml` (v0 done) |
| #6, #7 | compute/storage roles | folded into kubernetes edition as manifest-activated roles |
| #8 | driver layers | `drivers/` + `containers/driver-devkit` |
| #9 | manifest schema + rollout | `crates/stormcos-manifest` (v0 done) |
| #10 | kernel selection | `kernel/README.md` (position: Rocky pin / Stream track) |
