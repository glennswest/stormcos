# Build farm (#144)

**Owner direction, 2026-09-27.** dev.g8.lo builds on an SMR disk, with 30–40%
I/O wait and builds queued for an hour. The build farm replaces it. server1–8
(Supermicro blades, BMCs on g11) each run stormcos, and each runs one
**buildbox2 VM** whose build space is on the blade's own drives. Builds run in
that VM, and the goldens they make are sealed to forge.

## Who does what

| step | owner | state |
|---|---|---|
| BMCs online, blades powered | owner | server1 in progress |
| blade installs stormcos (stormbootx ISO via minismbd, `boothost/<serial>`) | master | server1 in progress, 11.50 |
| register blades as machines with a `build` role | stormcentral | not started |
| the buildbox2 golden (Fedora 44 + dev's toolchain, empty `/work`) | buildbox2 | playbook done; sealing waits on buildbox2#2 / stormblock#143 |
| **the blade's build VM** | **stormcos: `deploy/build-farm/buildvm.sh`** | written, checked offline; not yet run on a blade |
| sc-build picks a free build VM | stormcentral | a fresh build VM per job exists (`SC_BUILD_VM=1`, stormcentral#107); default and template: stormcentral#417; a blade's VM: not started |

## The blade's build VM

```bash
BUILD_PUBKEY=<key sc-build logs in with>.pub GOLDEN=golden-buildbox2-<sha12> \
    deploy/build-farm/buildvm.sh <blade-address>
DRY_RUN=1 deploy/build-farm/buildvm.sh <blade-address>        # print only
```

It creates, once. A re-run reports what exists and changes nothing:

- **namespace `build-farm`.**
- **claim `work`** of the built-in `stormblock` class (`WORK_SIZE`, default
  400Gi). The class provisions on the node's data role, which is the blade's
  own drive. The claim outlives the VM, so a rebuilt VM gets its checkouts
  and cargo target directories back.
- **secret `buildbox2-cloudinit`.** It puts the build key on `stormbuild`,
  mounts the work disk (`/dev/disk/by-id/virtio-work`) at `/work`, and sets the
  hostname `buildbox2-<node>`. Credentials are given at start and never live
  in the golden.
- **VM `buildbox2`.** Its root is a CoW clone of `GOLDEN`, bridged on
  `stormbr0`. It gets the node's allocatable CPU and memory, minus what the
  node's pods request, minus `RESERVE_CORES`/`RESERVE_MEMORY_MI` (2 cores,
  4 GiB) for the node. The MAC is fixed per node (52:54:00 + the node name's
  hash), so the network's microdns can hold a reservation for it and sc-build
  has a stable address.

This is the long-lived VM of #144 step 5. buildbox2's docs/ephemeral-builds.md
(one VM per build) is the later shape, and it uses the same objects in a
namespace per build.

Tested offline by `deploy/test/build-farm.sh`: the four objects, the
claim class, the golden, size, and a MAC that is stable per node and
distinct between nodes.

## What it still waits on

- **The golden.** No `golden-buildbox2-*` exists yet. Shipping the sealed disk
  as a media golden is buildbox2#2, which is blocked on stormblock#143.
- **The golden reaching the blade.** A blade has only what its release
  carries. A VM golden made elsewhere reaches it only once nodes pull media
  from forge (#129: vmcloud-image-operator asks the forge itself,
  vmcloud-image-operator#29) or the release carries it.
- **The VM's address.** stormvm#40 means the VMI reports no bridged address.
  The fixed MAC and a microdns reservation on the blades' network cover this
  (`DHCP_API=` prints the lease).
- **More than one drive.** The install puts the data role on the drive it
  installs to (`rd.stormblock.slab=/dev/sda`). Enrolling a blade's other drives
  as data (stormdrive) is not automated. The work claim uses whatever the data
  role has.
- **A node's own sbregistry has to be up** for the golden to be cloned
  (it is since #135 and stormpump#54, both closed).
