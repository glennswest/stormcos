# One stormd, mounted: the contract (#822)

Decision (master, 2026-11-20, option A on #822): every stormd-based image stops
carrying its own copy of stormd. The release carries the stormd image once
(`golden-stormd-<commit>`, layout `bin/stormd`), and every place that runs a
stormd-based root mounts it read-only. Measured on 12.58 (docs/ISO-SIZE.md):
the same 11.8 MiB binary was in 23 images, about 107 MiB compressed off a
1002 MiB ISO. A z-stream then changes stormd only when it picks stormd.

## The layout in a stormd-based image

| path | today | after phase 3 |
|---|---|---|
| `/stormd` | the binary | a link: `.stormd/bin/stormd` |
| `/.stormd/` | absent | an empty directory: the mount point |
| `/bin/<applet>`, `/usr/bin/<applet>` | links to `../stormd`, `../../stormd` | unchanged (they resolve through `/stormd`) |

`argv /stormd …` in units and the images' own entrypoints stay as they are.

## Who mounts it

- **boot.d container units** (stormcos, `deploy/build-goldens.sh`): every
  `domain container` spec whose root is a stormd-based image gets
  `mount stormdbin /.stormd ro` and `volume stormdbin /pallets/stormd`.
- **pods** (the kubelet, rustkube-node): a pod whose image root has `/.stormd`
  gets the node's stormd image bound there read-only, as the release's
  `/pallets/stormd`.
- **the release** (stormcentral compose): `stormd` is a member of system1,
  mounted at `/pallets/stormd` on every node, picked like any member.

## The phases (each one leaves every release working)

1. Images gain the empty `/.stormd` directory and keep their own `/stormd`
   (stormcentral's service builder; `stormdbase_stage` here).
2. Units, the kubelet and the release mount the shared stormd at `/.stormd`.
   With phase 1 in place nothing reads it yet.
3. Images replace `/stormd` with the link. From here the images carry no
   stormd, and a release that lacks the stormd member does not compose (its
   `@@SHIPS_WITH`).

A node then runs the release's one stormd everywhere: an updated stormd
restarts every stormd process, as a rebuild of every image does today.

## Where it stands

- **Phase 1:** stormcentral's service builder and `stormdbase_stage` lay `/.stormd`.
- **Phase 2, stormcos (#1551):**
  - `stormd` is a system1 member, picked by compose (stormcentral#1628), with a slab clone. It is mounted at `/p/stormd` (= `/pallets/stormd`). The mount is **optional**, so a z-stream whose base has no stormd member still boots.
  - The 18 boot.d units that run `/stormd` declare `volume stormdbin /pallets/stormd` and `mount stormdbin /.stormd ro optional`. Those are stormcert, rustkube-node and the 16 services.
  - The control plane's static pods are the kubelet's to bind (rustkube-node#465).
- **Phase 3:** stormcentral#1628, after #1551 and rustkube-node#465. With the link in place, the bind stops being optional.
