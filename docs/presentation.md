---
marp: true
theme: default
paginate: true
title: stormcos — the platform
description: What stormcos is, how a node boots and runs, and how it is built and released, from the code and docs
---

<!-- Render: npx @marp-team/marp-cli docs/presentation.md          (HTML)
             npx @marp-team/marp-cli --pdf docs/presentation.md    (PDF)
     Written 2026-10-07 (#65) from README.md and docs/; every component has its
     own deck in its repo (docs/presentation.md). Where this and a component's
     deck disagree, the component's code wins: file an issue. -->

# stormcos

### A Kubernetes-compatible node OS where everything is a block image

Releases 11.8x–11.9x · github.com/glennswest/stormcos

---

## What it is

A node runs **Kubernetes** (rustkube, fastetcd), **VMs** (stormvm) and
**storage** (stormblock), and every part of it is an **image**: a read-only
block volume served by the node's own storage engine and **cloned**, never
copied, for each thing that runs it.

- One image for every node. What a node *does* (SNO, master, worker, storage,
  forge) is decided on the running node, day 2, not at install.
- A node **boots from the network** the first time, then **flows over** onto
  its own disk and boots from that. Data survives a hard power cut.
- Every component of ours is written in Rust, built from its pinned commit.
  What is not ours (qemu, cloud-hypervisor, Cilium) is traced to its recorded
  source: a signed Fedora package or an upstream release (#447). Nothing is
  pulled from the internet at runtime.

---

## How a node boots

1. **stormbootx** (UEFI, from USB, ISO or the network card) names the machine
   (DNS name, else its MAC) and **claims** `boothost/<name>` from a forge.
2. It attaches the release over **NVMe/TCP** and starts **stormuefi**, which
   checks the release's pallets and picks a kernel from its boot ladder (A/B).
3. The kernel's **initramfs** (stormblock) opens the node's slabs, mounts its
   volumes, and hands the running engine over.
4. **stormpump** is PID 1. It reads `/etc/stormpump/boot.d` and starts each
   unit in its own root, a clone of its image.
5. The install boot **flows over** onto the local disk. The next boot is local;
   the network is only for updates.

docs/BOOT.md

---

## What a node runs (boot.d)

| unit | what |
|---|---|
| `00-timesync` | the clock from NTP early, written back to the RTC |
| `00-stormblock` | the storage engine (`adopt-ublk`), :9090 |
| `10-registry` | sbregistry, :5100: every image the kubelet runs |
| `15-stormcert` | tier-0: the node CA, keys and every certificate and token |
| `20-fedora` | the ssh login (`sc` configured) |
| `30-kube` | fastetcd, apiserver, controller-manager, scheduler (by role), kubelet |
| `40-services` | stormdrive, stormstorage, stormconsole, cadvisor, stormlb, vmimages, stormvm, stormimds, stormrdp, stormcluster |
| `50-stormpanel` | the node's status on tty8 |
| `90-boot-ok` | marks the booted pallet good once the node is healthy |

Each service runs under **stormd**, its in-container init: restarts, liveness
probes, logs, and a process API on its port + 100.

---

## Storage

- **stormblock** is the engine: **slabs** on the node's drives (a system slab at
  the front, a data slab last and growable), thin volumes, clones, snapshots,
  RAID, and serving over ublk and NVMe/TCP.
- **Images and their clones** are volumes: a release is a set of images, and a
  container's root, a VM's disk and a claim are clones.
- **stormdrive** finds and watches drives (SMART, wear, enclosures, LEDs, the
  NetApp 520 → 4096 reformat). **stormraid** is the RAID layer.
- **stormstorage** places volumes across nodes in **pools** chosen by tier
  (docs/STORAGE-TIERS.md). PVCs are the kubelet's built-in `stormblock` class,
  made on the node's own engine; **stormblock-csi** serves external and pool
  classes.
- **Who may change storage:** `storage-admin` only (docs/SECURITY.md).

---

## Control plane and network

- **fastetcd**: etcd-compatible, Raft, mutual TLS, a separate backup volume.
- **rustkube**: apiserver, controller-manager, scheduler. Manifests in the
  apiserver's image are applied at start (`manifests.d`).
- **rustkube-node**: the kubelet. Containers and VMs are stormpump workloads,
  and their volumes are engine clones.
- **The pod network is a flavor of the release:** `cilium` (the default) or
  `flowsdn` (our own). Each ships its own manifests (docs/NETWORK-TYPE.md).
- **stormlb** is the ingress router (:80); Cilium's L2 answers for LoadBalancer
  addresses from install-config's pool once the node writes it (#215,
  stormpump#100). **stormcoredns** is DNS.

---

## Identity and security

- **stormcert**: each node has its own CA (ten years) in tier-0. Every
  control-plane client, serving pair and ServiceAccount token is minted there
  at boot, and `stormcert-agent renew` keeps them current.
- **The rule** (owner, #81): every API is TLS with a node-CA certificate, every
  client authenticates, and only health probes answer anonymously.
  `deploy/test/check-security.sh` checks a node against it.
- **Not yet true:** stormd's process APIs (#371), anonymous admin on `sno`
  (#76), the engine's admin gate in audit mode (#368). docs/SECURITY.md lists
  every port.

---

## Day 2: clusters, roles, options

- Every node starts as a **single-node cluster (SNO)**. **stormcluster** forms
  and joins clusters through Kubernetes objects (`Cluster`, `ClusterMember`;
  `sc node join`), and assigns roles: master, worker, storage.
- **Every SNO is a forge**: it can boot other machines. Joining a cluster turns
  that off, except for a two-node forge pair (docs/FORGE.md).
- **Optional servers** (NFS, SMB, directory) come only through **stormoptions**,
  the one default operator (docs/OPTIONS.md).
- **install-config.yaml** gives a new node its keys, registry credentials,
  token and address pool at first boot (docs/INSTALL-CONFIG.md).

---

## How it is built and released

- **stormcentral** (stormcentral.g8.lo) builds each component's image from a
  pushed commit on the build box, unprivileged, and seals it, immutable, named
  by content. stormcos's `deploy/build-goldens.sh` builds the special images
  (stormpump, the control plane, kernels) in its stage mode.
- **A release** composes every flavor from the newest release plus picks.
  Everything not picked is the base's, verified by digest.
- **Test machines** (the Dell, pve VMs, blades) install releases through
  stormcentral, run each component's short, medium and long suites, and
  record boot timings (docs/TESTBED.md, docs/BOOT-TIMING.md).
- **One session per component**, each with its own issues. stormcos holds the
  image spec, the node's units and the docs.

---

## What is not done

- **An update over a running node** (N → N+1, data kept) has never been run
  (stormcentral#225).
- **The 72-hour soak** has never run (#50).
- **The first production node** waits on those gates (#127).
- **The mount list leaves the kernel command line** (#259), which unblocks the
  updater (#208), stormoptions (#346), minismbd (#364), sectionsystems (#227)
  and the stormraid daemon (#293).
- **Owner decisions open:** multi-NIC and VLANs (#249, #248), bastion (#269),
  the cross-node engine credential (#241), the forge peer (#271).

---

## Where to read more

| | |
|---|---|
| `README.md` | what a node is, its ports, the docs map |
| `docs/BOOT.md`, `BOOT-TIMING.md` | the boot chain and where its time goes |
| `docs/STORAGE.md`, `STORAGE-TIERS.md`, `SCALE.md` | storage, tiers, PB scale |
| `docs/CLUSTER.md`, `FORGE.md`, `OPTIONS.md` | day 2 |
| `docs/SECURITY.md`, `SECRETS.md` | every port, every credential |
| `docs/goldens.md` | how images are built (the build's own name for them) |
| each component's `docs/presentation.md` | that component, from its code |
