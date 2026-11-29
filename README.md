# stormcos

**stormcos — the platform's one operating system.** An image-based node OS
where everything a node runs is a read-only **image** from the node's own
registry, run as a **container** with its own writable layer, and started by
**stormpump** as PID 1. No systemd, no
CRI-O, no package manager on the host, and no installer: a drive that boots a
release has nothing left to install.

> **Status, 2026-11-20.** Releases are built, composed and published by
> [stormcentral](https://github.com/glennswest/stormcentral) (composed to 12.97, both flavors, cilium and flowsdn;
> 12.74 is the newest published; 12.62 was tombstoned: #814). The control plane runs as kubelet static pods (#559).
> Test machines: the Dell R230 `C2NR0Q2`, the pve VMs `pvetest1`/`pvetest2`,
> the blades (docs/TESTBED.md). Fresh installs are verified; **no release has been
> installed over a running node as an in-place update yet** (stormupdate#19, #774;
> the units for it are in, #803). The per-component plan is in
> [CLAUDE.md](CLAUDE.md); where time goes at boot is [docs/SPEED.md](docs/SPEED.md).
> What a node looked like before the pivot (Rocky 10, CRI-O) is
> [history](docs/history/2026-08-readme.md).

---

## How a node boots

```
firmware → stormbootx (USB/ISO)      names the machine (DNS name, else its MAC), claims
                                     boothost/<name> on forge, attaches its clone over NVMe/TCP
         → ESP: stormuefi            reads the boot pallets, verifies, picks one by its ladder
         → kernel + initramfs        stormblock's initramfs: network, the node's name, the slabs
         → switch_root               root is a container of the stormpump image
         → stormpump (PID 1)         reads /etc/stormpump/boot.d: mounts images, starts units
```

On first boot from forge the node **flows over** onto its own disk (system slab
first, data slab last and growable) and boots locally afterwards. Details, the
boot intent (install / local), and how a machine is keyed are in
[docs/BOOT.md](docs/BOOT.md).

## What a node is made of

`deploy/image.toml` is the spec. A release is a disk of:

| part | holds |
|---|---|
| `[esp]` (64 MiB FAT16, #188) | `BOOTX64.EFI` = stormuefi |
| pallet `kernel1` (`kind = boot`) | kernel, initramfs, cmdline, and the kernel's core modules and firmware (`modules`); labelled with its kernel's version (#57). A server release carries no `gpu` or `misc` module image (#254) |
| pallet `system1` | the images: stormpump, stormblock, registry, fedora, busybox, the pod network (cilium, cilium-operator and hubble-relay, or flowsdn, by edition), coredns, `cni-bin`, `pod-logs` (`/var/log/pods`, #231), every service, cloud-hypervisor and qemu, stormpanel, and each service's empty `-logs` volume |
| pallet `kube1` | the control plane and node agent: fastetcd, rustkube-apiserver/-controller-manager/-scheduler, rustkube-node, and their `-logs` volumes |
| pallet `data1` | the empty volumes that seed the data slab: every service's `-data`, the state volumes, and the PVC size classes |
| `[slab]` (system, `rest`) | the containers everything runs in; replaced by an install |
| `[data_slab]` (16 GiB, #122) | state that survives an install: `-data` volumes, tier-0 (`/data/stormcert`), `/state`, fastetcd's data and its backups (`fastetcd-backup`, a volume of its own: a corrupt store restores from it), the kubelet's `/var/lib/kubelet` (`kubelet-data`), PVC size classes |

**Every node built from `image.toml` carries every image**; a node's role is
which of them its boot.d starts. `PROFILE=sno` (the default) starts the control
plane and every service, stormipmi included: every SNO manages servers and is
a forge (docs/BASTION.md; the `bastion` profile is retired, #269). A storage node is the same image with the day-2 role `storage` (stormcluster#25); the old `storage` profile is retired (#77). stormimds, stormdrive and
stormcluster start on every profile, and stormpanel (the node status panel) on tty8. The control plane's start lines are written on every profile with `roles=sno,master`: stormpump runs them when the node's `[cluster] role` in `/state/config/stormcos.toml` holds (none recorded = sno), and starts or stops them live when stormcluster changes it (#38, #282). Editions pick the pod network: `EDITION=cilium` (default)
or `flowsdn`. Choosing it per node instead, at install, is designed in
[docs/NETWORK-TYPE.md](docs/NETWORK-TYPE.md) (#245), not built.

### Services and ports

What a `sno` node listens on. Every service is a container supervised by stormd;
ports and health paths of the service components are stormcentral's registry
(`stormcentral component export`).

| component | port | notes |
|---|---|---|
| stormblock (engine) | 9090 | management API; bearer token or node-CA client certificate; TLS from stormcert's pair, plain too while callers move (#374); token at `/run/stormblock/engine/api_token` |
| stormblock (engine) | 9089 | boot verbs only, plain: what stormbootx and the initramfs ask before there is a system (#374) |
| sbregistry | 5100 | the node's registry: every image, for the kubelet |
| fastetcd | 2379, 2380, 2381 | client (TLS, client certificate required, #146), peer, `/metrics` only (#242) |
| rustkube-apiserver | 6443 | TLS from the node CA; sno still admits anonymous admin (#76 step 2) |
| kube-controller-manager / kube-scheduler | 10257 / 10259 | `/healthz` (open), `/metrics` (a bearer the apiserver authorises), HTTPS from node-CA pairs (rustkube#90, #384) |
| kubelet | 10250 | serving cert from the node CA (#81) |
| stormd (stormcert 9082, kubelet 9085) | 9082, 9085 | its process API: plaintext and anonymous on nodes today; stormd has TLS and client certificates since stormd#32, turned on by #371. fastetcd (9081), controller-manager and scheduler (9083, 9084) have no stormd since they became static pods (#559) |
| stormd (per service container) | the service's port + 100, on 0.0.0.0 (9192, 9193, 9194, 9195, 9196, 9197, 9199, 9201, 9202; stormlb 180, stormimds 8269) | the same API, the same gap (#371) |
| stormcert (cluster tier) | 9098 | in the apiserver's image; TLS, its certificate naming the node's address (stormcert#9, #148) |
| stormdrive | 9092 | `/api/v1/health` |
| stormstorage | 9093 | `/api/v1/health` |
| stormconsole | 9094 | health on `/healthz` (#102; no stormd liveness, #523); reads stormcluster over TLS with its own pair (#294) |
| stormvm | 127.0.0.1:9095 | `/healthz`; loopback only (the console and the kubelet call it on the node) |
| cadvisor | 9096 | `/healthz` |
| stormipmi | 9097 | optional; on more than one node, one leads by a Lease (stormipmi#3) |
| vmimages | 9099 | `/healthz` |
| stormrdp | 3389 (RDP), 8443 (HTTPS: cluster logins, RD Gateway, browser client), 127.0.0.1:9101 admin | |
| stormimds | 169.254.169.254:80; admin 127.0.0.1:8169 | instance metadata; health `/admin/health` on the admin port |
| minismbd | 445 SMB, 8445 API (loopback; stormd 8545) | read-only SMB for BMC virtual media, beside stormipmi on every SNO (#364) |
| stormoptions | 9106 (stormd 9206) | the options operator on the control plane: the optional services' catalog and installer (#346, #128) |
| stormupdate | 9088 (stormd 9188) | the cluster updater on every node: the agent for itself, the controller on its Lease holder (#208, stormupdate#1) |
| stormlb metrics | 9111 | `/metrics`, plain and read-only, like cilium `:9962` (stormlb#12, #367); 9104 until stormlb#30, which moved it off stormblock-csi's port |
| stormlb | 80 | the ingress router; its `*.storm1` certificate is minted (#363), served once stormlb's `[router.tls]` is on (stormlb#21) |
| hubble-relay | 4245 | `EDITION=cilium`; gRPC, hostNetwork, plaintext (docs/SECURITY.md) |
| stormcluster | 9102; stormcast 239.255.42.1:5514/udp | the day-2 cluster operator, on every profile (#47, #210); TLS only apart from `/healthz`: reads need a node-CA client certificate, writes the group `stormcluster:nodes` or its token (stormcluster#5) |

The security state of each listener is [docs/SECURITY.md](docs/SECURITY.md).

### Storage

**PVCs are the built-in `stormblock` StorageClass, the cluster default**: the
kubelet makes the volume from a pre-formatted empty image on the node's own
engine and attaches it over ublk, and a PV is bound and reclaimed by it. There is no CSI plugin on a node,
by design: the `stormblock.storm.io` CSIDriver object only names the built-in driver, and the scheduler
places a claim only where the node's published capacity holds it (#151). `stormblock-csi` is for external
and pool classes (docs/STORAGE-TIERS.md); the image ships no class for it.
See [docs/STORAGE.md](docs/STORAGE.md) and [docs/CLUSTER.md](docs/CLUSTER.md).

## How it is built and released

This part is for engineers, and uses the build's own words: a **golden** is
an image underneath, a **CoW clone** a container ([docs/GLOSSARY.md](docs/GLOSSARY.md)).

Goldens and releases go through stormcentral, from pushed commits, on the build
box (`stormbuild@dev.g8.lo`), each build on its own drive that is deleted
afterwards:

- **a service golden:** `stormcentral component build <name>` (its recipe is
  stormcentral's registry entry);
- **special goldens** (stormpump, fedora, the control plane, the kernel
  goldens, blanks): `deploy/build-goldens.sh` in **stage mode**, driven by
  `stormcentral component stage <golden>`;
- **members we do not build** are traced, not rebuilt (#447): qemu is Fedora's
  signed packages (`deploy/members/qemu-provenance.sh` records each one),
  cloud-hypervisor is upstream's static release at the tag and sha256 in
  `deploy/upstream-pins.txt` (`deploy/members/cloud-hypervisor.sh`), and the
  pinned container images name their upstream in `deploy/pinned-images.txt`;
- **a release:** `stormcentral release compose` (the newest release plus picks)
  and `release publish`, then a test machine installs it (stormcentral's, the
  master's).

[docs/goldens.md](docs/goldens.md) is the one authority for this.
[docs/ADDING-A-COMPONENT.md](docs/ADDING-A-COMPONENT.md) says how a component
gets into the image (`scripts/add-component.py`). Tests of a running component
follow stormcentral's test standard (the stormcos system suites are
`stormcos_qa`).

## Docs

| | |
|---|---|
| [BOOT.md](docs/BOOT.md), [BOOT-TIMING.md](docs/BOOT-TIMING.md) | the boot chain as built, and its timing |
| [CONTROL.md](docs/CONTROL.md) | the control container: where `ssh root@<node>` lands, its tools, what it sees, its kept `/root` and `/maint` (#968) |
| [RUST-CONTROL.md](docs/RUST-CONTROL.md) | stormshell-admin integration and the existing maintenance functions it must prove (#1698) |
| [PROJECTS.md](docs/PROJECTS.md) | a project (namespace) per node service, `storm-<component>`; kube-system for the control plane (#1020) |
| [NIC.md](docs/NIC.md) | host NICs at runtime: FEC rule, per-port settings/state/counters, who builds what (#958, #959) |
| [SPEED.md](docs/SPEED.md) | where boot, install, container and VM start time goes per machine type, ranked fixes, targets (#804) |
| [ISO-SIZE.md](docs/ISO-SIZE.md) | what a release ISO and a z-stream diff weigh, where the bytes are, ranked savings, targets (#817) |
| [TESTBED.md](docs/TESTBED.md) | test machines: how a session gets one, the flowsdn pair, who owns what |
| [presentation.md](docs/presentation.md) | the platform in slides (Marp): boot, node, storage, control plane, security, day 2, build and release |
| [OPTIONS.md](docs/OPTIONS.md) | optional servers: stormoptions, the contract each optional service follows, what is left |
| [goldens.md](docs/goldens.md), [ADDING-A-COMPONENT.md](docs/ADDING-A-COMPONENT.md) | building, composing, adding |
| [GLOSSARY.md](docs/GLOSSARY.md) | what users see (image, container, volume) and what it is underneath (golden, CoW clone) |
| [BUILDER.md](docs/BUILDER.md) | the builder role: any node runs stormcentral's build VMs, chosen day 2 on the Node (#1029) |
| [HARDWARE.md](docs/HARDWARE.md) | the hardware guide: which storage controllers give end-to-end T10 PI (DIX: Broadcom 95xx/96xx on `mpi3mr`; SAS3 HBAs are DIF-only) and how to tell on a node (#1016) |
| [STORAGE.md](docs/STORAGE.md), [storage-story.md](docs/storage-story.md), [SCALE.md](docs/SCALE.md), [STORAGE-TIERS.md](docs/STORAGE-TIERS.md) | storage, PB/EB scale, and the two storage tiers |
| [CLUSTER.md](docs/CLUSTER.md), [RUNTIME.md](docs/RUNTIME.md), [ARCHITECTURE.md](docs/ARCHITECTURE.md) | joining (design), the runtime design, the pre-pivot architecture (history) |
| [SECURITY.md](docs/SECURITY.md), [SECRETS.md](docs/SECRETS.md), [METRICS.md](docs/METRICS.md) | listeners, secrets, metrics |
| [INSTALL-CONFIG.md](docs/INSTALL-CONFIG.md), [NETWORK-TYPE.md](docs/NETWORK-TYPE.md) | first-boot input to a node; the network type per node (design) |
| [SYSTEM-DATA.md](docs/SYSTEM-DATA.md), [API-HEALTH.md](docs/API-HEALTH.md) | the node's kept record of itself (#456); API health at the OS level (#458), design |
| [FORGE.md](docs/FORGE.md), [BASTION.md](docs/BASTION.md), [BUILD-FARM.md](docs/BUILD-FARM.md) | forge, the bastion (every SNO), the build farm |
| [history](docs/history/2026-08-readme.md) | the 2026-08 image and plan |

---

## Rules

1. **OpenShift is a reference, not an authority.** It is the best available
   record of what a data-center Kubernetes actually has to handle, and we read
   it that way: where its shape encodes a hard-won operational lesson, we keep
   the lesson. But we are going past it, and we do not inherit a structure
   merely because OpenShift has it. A shape that exists only to carry legacy
   — a compatibility seam, a shim process, a format from another project's
   lineage — goes.

   *(Supersedes "OpenShift shape always wins", which is why the 2026-08 image
   had systemd PID1, kubelet-managed static pods, and containers-storage; see
   [docs/history](docs/history/2026-08-readme.md).)*

2. **Keep the contracts with an outside consumer; everything internal is
   ours.** "Get rid of legacy" needs a boundary or it eats conformance too.
   The line: a contract stays if something outside the platform depends on it.

   | Kept — external consumer | Free — internal only |
   |---|---|
   | Kubernetes API + conformance (workloads, operators, `kubectl`) | how the control plane is launched and supervised |
   | OCI image format + distribution (what customers build and push) | how images are stored, cloned and mounted on-node |
   | RHEL kABI driver ABI (vendor kmods load unmodified) | how driver layers are composed and delivered |
   | UEFI (firmware must boot us) | everything above the first thing firmware hands control to |
   | Linux syscall ABI (workloads run unmodified) | PID1, unit model, supervision |

3. **Runtime-only userland.** Nodes ship runtime binaries only. No compilers,
   no build toolchains — ever. Build tooling runs in dev containers.
4. **Everything we originate is Rust.**
5. **Immutable + verified**: read-only root, images verified by their whole
   sha256, signature-verified images, no package manager, no interactive shell
   in production editions. *(Owner, 2026-10-07, #197: "We have a sha for the
   whole image, so we do a sha on it, we need to verify but not molasses." So
   there is no dm-verity and no per-read check. Every sealed image's sha256 is
   recorded at seal and in the release manifest, stormcentral re-checks every
   image's digest daily (stormcentral#130), and an image is checked where it is
   taken into use (#45, #49). Pallet signatures are undecided (stormuefi#18).
   ssh lands in the `fedora` container, which has a shell and `dnf` in its own
   root, not on the host.)*


## License

MIT, in [LICENSE](LICENSE). Every crate in the workspace inherits it (`license.workspace = true`); `tools/fs-scale` states it itself.
