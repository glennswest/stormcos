# The stormcos runtime — stormboot, stormpump, and stormblock-as-everything

**Status: design, 2026-08-19.** Recorded so the shape survives.
**Since built (2026-09-30):** stormpump is PID 1 and starts the node from
`/etc/stormpump/boot.d` (tasks and stormd-supervised goldens, `profile host`
containers); pallets and goldens are how a release ships (`deploy/image.toml`);
a node **flows over** from its network clone onto its own disk (the
assimilation below, as stormblock's boot-local); sbregistry turns images into
goldens and every consumer takes a CoW clone. stormpump's spawn path for the
machine domains (microVM booted, microVM forked, VM: 3, 4, 5) is built
(stormpump `docs/VM.md`), and the engine is handed over to the running system
by `00-stormblock` running `stormblock adopt-ublk` (hazard 2 below).
The kubelet (rustkube-node) drives stormpump over its ring
(`--runtime stormpump`), not a CRI socket (decision 6 below).
**Not built:** a separate stormboot. The other open decisions at the end are
not made.

Companion to the pivot section in [`../README.md`](../README.md). Supersedes
the CRI-O / containers-storage / static-pod model that release
`stormcos-2026-08-19-a0791bd4` actually shipped.

## The one idea

**Every workload is a root filesystem plus an execution domain.** The root
filesystem is always the same thing — a stormblock CoW clone of a golden. Only
the execution domain varies, from "chroot and fork" up to "full VM". That is
the whole abstraction, and it is what lets one launcher serve containers, pods,
VMs and microVMs without special-casing each.

sbregistry already proves the storage half on RouterOS: extraction happens
**once per manifest digest** into an immutable golden, and every consumer —
container content, PVC, install medium — takes a CoW clone. stormcos adopts
that model wholesale and adds the execution half.

## Division of labour

Traditional CRI-O is one component doing eight jobs. Splitting it is the point,
not a side effect:

| Job | Owner | Budget |
|---|---|---|
| Pull, verify, extract-once, golden lifecycle, GC | **sbregistry** | seconds, off the start path |
| Volume clone / attach / detach, RAID1, snapshots | **stormblock** | O(1) in volume size |
| Dependency order, readiness gating, convergence | **stormboot** | as slow as the slowest dependency |
| **Start and stop, nothing else** | **stormpump** | **milliseconds** |

**stormpump does not pull.** That is not a limitation, it is the enabling
constraint — the millisecond budget survives only if nothing in the start path
can block on a network, an extraction, a signature check or a GC pass. Anything
that can block has to have already happened. Start becomes: clone a golden,
attach, enter the domain, exec.

stormboot stays what it already is on MikroTik — the floor and the sequencer,
converging on *readiness* rather than on "the container exists". It starts
stormpump; stormpump starts everything else.

## The isolation ladder

Six domains, one root-filesystem mechanism. Ordered by isolation, which is
also roughly the cost order. The numbers are stormpump's ABI
(`stormpump-abi` `Domain`): 0 is `Spin`, a process with no root of its own.

| # | Domain | Isolation | Root filesystem | Notes |
|---|---|---|---|---|
| 1 | **task** | mount namespace only; shares net/PID/IPC with host | CoW clone, `pivot_root` | The systemd-unit replacement — "a fork with a chroot". No sandbox to build, so cost is fork+exec. |
| 2 | **container / pod** | full namespaces + cgroups | CoW clone | The OCI case. Pod = shared sandbox, N containers. |
| 3 | **microVM, booted** | KVM | CoW clone as virtio-blk | **stormvisor-guest** direct-boot (`root=/dev/vda init=/sbin/guest-agent`), Cloud Hypervisor / Firecracker. Pod-shaped workloads needing hardware isolation. |
| 4 | **microVM, forked** | KVM | CoW clone via in-process virtio-blk | **stormfork**: snapshot mapped `MAP_PRIVATE`, sub-ms, never boots. Agents and throwaway sandboxes. |
| 5 | **VM** | KVM, full | CoW clone | KubeVirt-shaped, full guest OS. |

An LXC-style full-OS container is not a domain (see "On LXC" below).

Domains 3 and 4 are the "two flavors" — and the distinction is real, not
cosmetic: **flavor 4 forks and never boots; flavor 3 boots.** They have
different cold-start costs, different snapshot semantics, and different guest
contracts.

### On domain 1

This is the interesting one, and it is the piece with no existing equivalent in
the stack. The requirement — *container-like, but less isolation, almost a fork
with a chroot* — describes something with its **own mount view and nothing
else**: no network namespace (it is host networking by definition), no PID
namespace (it should be visible and signalable like a service), no cgroup
sandbox unless resource limits are asked for.

That is close to systemd's `RootImage=` + `PrivateMounts=` shape, which is
worth reading as prior art rather than reinventing. The payoff is that a system
service becomes exactly as image-managed, versioned and rollback-able as a
workload container, at fork-and-exec cost, without pretending it is a pod.

It is also the most likely answer to the open systemd question: if system tasks
are domain-1 workloads under stormpump, most of what PID1 is for moves.

### On LXC

LXC was listed as "maybe" and is not in the ABI; it stays out until something needs it.
Domains 1 and 2 bracket it closely — a full-OS container with its own init is
mostly domain 2 with a different PID 1 — so it needs a workload that neither
neighbour serves before it earns a code path.

## Pallets

A **pallet** is the unit of "the set of containers an application needs" —
bundled, versioned, and available at boot so the application can run without
composing anything at start time.

The metaphor is load-bearing in both directions: containers stack onto a
pallet, and a pallet is what actually gets loaded and shipped. Stacking pallets
composes the image. `crate` is deliberately not used — it means the Cargo unit
in this repo (`crates/stormcos-manifest`) and
nothing else.

## Build pipeline

Left to right, each stage feeding the next:

```
source → RPM → container image → stormblock golden → pallet → image
```

- **RPM** stays as a build-time format. It is a kept contract: the RHEL kABI
  driver ecosystem is the whole reason, and vendor kmods must load unmodified.
  No rpm on nodes, ever.
- **Container image** is built from the RPM — OCI format, another kept contract
  (it is what customers build and push).
- **stormblock golden** is the extract-once artifact, in sbregistry's format,
  keyed by manifest digest. This is where the OCI format stops and the platform
  representation starts.
- **Pallets** group goldens into what an application needs.
- **Stacking** composes pallets into a bootable image.

*Since (owner, 2026-10-08, #447): a member we do not build is not rebuilt
from source but traced to a recorded source: Fedora's signed packages (qemu,
`deploy/members/qemu-provenance.sh`), an upstream release by tag and sha256
(cloud-hypervisor, `deploy/upstream-pins.txt`), or our own commit. See
[goldens.md](goldens.md).*

The point of the chain is that the expensive, blocking work happens here, at
build time, so that `stormpump start` has nothing left to do but clone and exec.

## Boot and assimilation

Assimilation is the borg-boot state machine applied to a whole node: boot from
a source that is not the local disk, then materialise onto local media while
running, then evict the source.

```
firmware
  → floor (ESP today: bootloader + kernel + initramfs)
  → initramfs carries stormblock; opens the slab, exports the boot volume
  → pivot into the system
  → stormboot converges the floor, then starts stormpump
  → stormpump starts the pallets (tasks, containers, VMs)
  → assimilation: format the system drive as a bootable stormblock volume,
    RAID-1 it against the boot source, rebuild images onto the new volume,
    then break the mirror and drop the source
```

Source-agnostic by construction: the same sequence runs whether the boot source
is an ISO or an iSCSI/NVMe-oF target, because in both cases it is a stormblock
volume being mirrored to another stormblock volume. Data PVCs an application
needs follow the identical path — they are stormblock volumes too, so
"materialise this app's data locally" is the same operation as
"materialise this node's root locally".

Ideally the boot chain itself — kernel, initramfs, bootloader — is also CoW
volumes rather than files on a filesystem, leaving only the irreducible floor
outside stormblock.

### Two hazards in the pivot, both already visible in today's init

**1. The floor cannot live on what it serves.** stormboot names this property
outright — it "runs from a plain image on the local disk and depends on nothing
it starts", because a component that serves volumes cannot have its own root on
one. That constraint moves to stormcos rather than disappearing. Deciding
*what* the irreducible floor is — ESP, firmware/iPXE, or a network leg — is
prerequisite to "kernel and initramfs are CoW images", not independent of it.

**2. The storage engine has to survive the root pivot.** *Answered since: the
third option. The initramfs's engine hands the ublk devices over, and
`00-stormblock` runs `stormblock adopt-ublk` under stormpump, which takes over
serving them (deploy/build-goldens.sh). The design note follows as written.*
The initramfs of the time ran
`stormblock boot-local` in the background and then `exec switch_root /sysroot
/sbin/init` — which frees the initramfs contents out from under a process that
is, at that moment, *serving the root filesystem*. It works today, but it is a
live hazard and it gets sharper when stormblock is serving everything rather
than one volume. There are only a few honest answers — keep the engine in a
floor that is never torn down, re-exec it from the new root, or hand the
serving state over to a stormpump-managed instance — and the choice constrains
the whole boot design. Note the terminology: today's init does `switch_root`,
not `chroot`; the distinction matters precisely because of this hazard.

## Consequences elsewhere

Retiring rspacefs is not a stormcos-local change:

- **stormfork** currently runs a two-plane disk model — rspacefs for the
  image/rootfs plane (in-process virtio-blk, `stormfork#8`), stormblock for the
  data plane. When stormblock does CoW images, **that collapses to one plane.**
  This is a simplification of stormfork, not a port: one clone mechanism, one
  backend, one page-cache story.
- **stormvisor-guest** builds template rootfs layers as erofs "as the
  development stand-in for the rspacefs-assembled template image". That
  stand-in becomes the real thing if the template is a stormblock golden.
- **rspacefs-csi** goes away; data PVCs are stormblock volumes.
- **rspace_registry / qregistry** are superseded by sbregistry on stormblock.

## Open decisions

1. ~~The crate/Cargo naming collision~~ — **decided: pallet.**
2. **The floor** — how small the pre-stormblock floor can get, and how the
   storage engine survives the root pivot. See [BOOT.md](BOOT.md).
3. **systemd** — how much survives once system tasks are domain-1 workloads.
   Stormboot's converge-on-readiness overlaps systemd's job engine, but not its
   device, socket-activation or cgroup surface.
4. **SIOV, and its link to the millisecond budget.** Network attach is the
   classic hidden cost in container start — a CNI `ADD` is tens to hundreds of
   milliseconds, which would blow the budget on its own. If SIOV gives
   pre-provisioned VFs/SFs that can be attached to a starting workload rather
   than created for it, then SIOV is not a separate feature request — it is
   *how the millisecond budget is met for networking*, in the same way
   pre-extracted goldens are how it is met for storage. Worth deciding under
   that framing rather than as an independent driver-support item.
5. **Whether LXC earns a code path** (above).
6. *Answered since: no CRI on the node. rustkube-node runs with `--runtime
   stormpump` and talks to stormpump's ring through `/run/stormpump.sock`
   (`deploy/build-goldens.sh`, the node agent). The note follows as written.*
   **Where the CRI boundary lands** — kubelet conformance is a kept contract,
   so something must speak CRI. Whether that is a thin adapter in front of
   stormpump, or stormpump speaking CRI natively for domain 2 only, is
   undecided — but stormpump's other four domains have no reason to be
   expressed in CRI terms.
