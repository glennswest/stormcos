# stormcos

**Storm CoreOS — the platform's one operating system.** An immutable, image-based
node OS, storm-native from first boot. Talos/FCOS/RHCOS are not used anywhere in
the platform.

> **Status — 2026-08-19.** This README documents **what the build actually
> produces**, verified by mounting a release artifact, not the target design.
> The current image does not yet deliver the storm-native premise: it is a
> Rocky 10 + CRI-O + kubelet node image whose preloaded image store is
> unreachable and whose control plane references images it does not carry.
> A pivot onto stormblock-for-everything is underway — see
> [Where this is going](#where-this-is-going--the-stormblock-pivot).
>
> `docs/ARCHITECTURE.md` and `editions/kubernetes.toml` still describe the
> pre-pivot target. They have not been rewritten yet; where they disagree with
> this file, **this file is the observed truth and they are the stale plan.**

---

## Current state — verified

Method: release `stormcos-2026-08-19-a0791bd4` (built 16:06 UTC by
stormcos-builder), attached with `qemu-nbd` over a COW overlay, stormblock slab
opened with `stormblock boot-local`, erofs root mounted and enumerated.

### Image layout

GPT, 5.6 GiB virtual / 1.1 GiB qcow2 (980 MB `raw.zst`):

| Partition | Size | Contents |
|---|---|---|
| p1 `ESP` (vfat, label `STORMCOS`) | 256 MB | `EFI/BOOT/BOOTX64.EFI` (systemd-boot), `vmlinuz` (16 MB), `initramfs.img` (5 MB), `loader/entries/stormcos.conf` |
| p2 `stormblock` | 5.4 GB | stormblock slab holding four volumes |

Volumes in the slab:

| Volume | Size | Format | Role |
|---|---|---|---|
| `boot-template-<release>` | 411.7 MB | erofs | read-only root, exported as `/dev/ublkb0` |
| `image-store-<release>` | 688.6 MB | erofs | preloaded OCI content, exported as `/dev/ublkb1` |
| `var-<release>` | thin | xfs (`x-systemd.makefs` on first boot) | `/var` |
| `containers-<release>` | thin | xfs (`x-systemd.makefs` on first boot) | `/var/lib/containers` |

Kernel command line:

```
console=ttyS0 root=/dev/ublkb0
rd.stormblock.slab=/dev/sda2 rd.stormblock.meta=/etc/stormblock/meta
stormblock.volume=boot-template-<release>
rd.stormblock.overlay=tmpfs:1G
rd.stormblock.image-store=image-store-<release>
rd.stormblock.writable=var-<release>:/var,containers-<release>:/var/lib/containers
```

Root immutability today is **read-only erofs + a 1 GB tmpfs overlay upper**.
There is no dm-verity: no roothash, no verity arguments on the cmdline, only
stock systemd verity units that nothing activates.

### What actually ships in the root

Rocky Linux 10.2 (Red Quartz), kernel `6.12.0-211.34.1.el10_2.x86_64`
(RHEL-kABI lineage), 456 MB, SELinux `enforcing`.

| Binary | Size | Source | Launched as |
|---|---|---|---|
| `kubelet` | 9.7 MB | `rustkube-node` RPM | systemd unit (enabled) |
| `kube-proxy` | 4.3 MB | `rustkube-node` RPM | systemd unit (enabled) |
| `cadvisor` | 3.5 MB | `cadvisor` (Rust) RPM | systemd unit (enabled) |
| `crio` | 27 MB | base layer | systemd unit (enabled) |
| `crun`, `conmon` | 388 KB / 60 KB | base layer | invoked by CRI-O |

Also enabled: `NetworkManager`, `sshd`, and `stormcos-relabel-var.service`
(restorecon over `/etc /run /var /home` — required because the overlay upper
comes up `tmpfs_t` and would otherwise break DNS and `authorized_keys` under
enforcing).

No package manager (`dnf`/`rpm`/`yum` all absent) — this claim holds.
`bash` and `sh` are present; the "no interactive shell" goal is not met.
`cosign` is not in the image; nothing verifies signatures on-node.

### Where container content lives

Two stores, one of which does not work.

**Runtime store — works.** `/etc/containers/storage.conf` sets the `overlay`
driver with `graphroot = /var/lib/containers/storage`, and `/var/lib/containers`
is its own stormblock thin volume formatted xfs on first boot. So runtime
container storage is **stormblock thin volume → xfs → containers/storage
overlay**. `rspacefs` is not involved and is not in the image.

**Preloaded store — unreachable.** `storage.conf` lists
`additionalimagestores = ["/var/lib/stormcos/image-store"]`, and the store
volume holds `pause:3.10`, `cilium:v1.16.5`, `multus-cni:v4.0.2`
(`stormblock-csi` and `system-registry` recorded as skipped). It fails twice
over:

1. **Nothing mounts it.** The initramfs passes `--image-store` to
   `stormblock boot-local`, which exports `/dev/ublkb1` — and no code path
   mounts that device. `/etc/fstab` is empty, there is no `.mount` unit, and
   `stormcos-relabel-var.service` orders itself `Before=` a
   `var-lib-stormcos-image\x2dstore.mount` **that does not exist in the image**
   (a silent no-op), while its `ExecStartPre` creates the directory empty.
2. **Wrong on-disk format.** The store is laid out `blobs/` + `extracted/` +
   `image-store.json` + `provenance/`. `additionalimagestores` requires
   containers-storage layout (`overlay/`, `overlay-images/`, `overlay-layers/`).
   Even mounted, CRI-O would read nothing.

### Declared but absent

`editions/kubernetes.toml` declares roughly 25 components. Present in the
artifact: the five binaries above, plus pause/cilium/multus in the (unreachable)
store. **Absent from the image entirely:**

`rspacefs` · `rspacefs-mount` · `rspace-registry` · `stormblock` ·
`stormfs` · `stormfork-host` · `stormvisor-shim` · `cloud-hypervisor` ·
`firecracker` · `criu` · `stormblock-csi` · `stormblock-operator` ·
`rspacefs-csi` · `ironprom`

There is no `/etc/stormcos`, `/etc/stormblock`, or `/etc/rspacefs` — the TOML
node manifest, the MachineConfig equivalent the design rests on, has no
presence in the image.

### Known broken

| # | Problem |
|---|---|
| 1 | Preloaded image store is never mounted (no `.mount` unit, no fstab entry) |
| 2 | Preloaded image store is not in containers-storage format |
| 3 | Static pod manifests reference `ghcr.io/glennswest/{fastetcd,rustkube-apiserver,rustkube-controller-manager,rustkube-scheduler}:latest` — private, `:latest`, and **not in the store**. A control-plane node gets four permanently-pending pods, against a design that promises no pulls at boot. |
| 4 | No dm-verity and no cosign — the "immutable + verified" posture is half-built |
| 5 | Storm-native storage, fork host, and CSI are declared but ship nothing |

Items 2 and 3 are regressions of commits that **exist** in this repo
(`image store -> CRI-O: containers-storage format` and `images: rewrite runtime
refs to the local preloaded store`, both 2026-07-22) but never reached an
artifact — see below.

### Why: frozen inputs

`stormcos_builder` composes from **staged inputs on the build host**, not from
component sources. Its staged edition layer contains three binaries
(`kubelet`, `kube-proxy`, `cadvisor`) — exactly the two components that have a
`[components.harvest]` block in `stormcos-builder.toml`. Everything else is
staged and stale; the preloaded store predates the commits meant to fix it.
The builder reports success while shipping it.

The fix is the rework in `stormcos_builder/ARCHITECTURE.md`: harvest every
component from its release, build in a disposable clone, publish only when the
manifest actually changed.

---

## How it's built

`stormcos-builder.g8.lo` (VM 2059 on `pve.g8.lo`, `192.168.8.59`, web UI and
REST on `:8088`) watches ten component repos every 300 s and composes one node
image — deliberately one, because node roles are a runtime manifest concern,
not a build concern.

| Path | Contents |
|---|---|
| `crates/stormcos-manifest` | node manifest schema |
| `crates/stormcos-compose` | layer flatten + erofs compose |
| `editions/kubernetes.toml` | the one edition (pre-pivot, stale) |
| `drivers/` | driver-layer definitions (`net-core`, `storage-hba`, `nvidia`) |
| `containers/` | `driver-devkit`, `store-packer`, `system-registry` |
| `scripts/` | `build-base-rootfs.sh`, `build-edition-layer.sh` |
| `keys/` | `stormcos.pub`, `qe.pub` |

---

## Where this is going — the stormblock pivot

The current design spreads storage across stormblock (block), rspacefs
(layers/overlay), and containers-storage (runtime). That split is the source of
most of the breakage above. **stormblock-registry** now provides copy-on-write
image semantics directly on stormblock — an image is extracted once per manifest
digest into an immutable golden, and every consumer takes a CoW clone. That
makes **rspacefs obsolete**: one substrate can serve all of it.

Direction:

- **stormblock is the only storage substrate.** Root, container image content,
  PVCs — all stormblock volumes and CoW clones. rspacefs and rspacefs-csi are
  retired, not fixed.
- **Ideally the boot chain itself is CoW images** — kernel, initramfs, and
  bootloader as stormblock volumes rather than files on an ESP.
- **stormboot becomes the node runtime.** Proven on MikroTik as a converging
  starter that brings containers up from stormblock CoW images in dependency
  order, waiting on readiness rather than on "container exists". In stormcos it
  grows to start **containers, two microVM types, and possibly a further
  container type** — the launcher half of a Rust CRI-O replacement.
- **CRI-O is replaced by a Rust implementation** built around stormboot. This
  retires the last large non-Rust component in the node userland.
- **New image build tooling** replaces the staged-inputs pipeline.

Open questions, not yet designed:

- **systemd.** What PID1 and the unit model look like when the launcher is
  stormboot and the image is a CoW clone — how much of the systemd surface
  survives, and what stormboot owns instead.
- **SIOV.** Scalable IOV support: device model, driver layer, and how VF/SF
  lifecycle is expressed in the node manifest.

Sequencing, dependencies, and the migration off the current artifact are still
to be worked out. Nothing in this section is implemented.

---

## Rules

1. **OpenShift shape always wins.** Data-center product: follow the
   OpenShift/RHCOS convention for control-plane topology, provisioning,
   storage and networking. Storm-native pieces replace *implementations*
   behind that shape. (The PID1 half of this rule is now open — see the pivot.)
2. **Runtime-only userland.** Nodes ship runtime binaries only. No compilers,
   no build toolchains — ever. Build tooling runs in dev containers.
3. **Everything we originate is Rust.**
4. **Immutable + verified**: read-only root, dm-verity, signature-verified
   images, no package manager, no interactive shell in production editions.
   *(Read-only root and no-package-manager hold today; dm-verity, signature
   verification and no-shell do not.)*
