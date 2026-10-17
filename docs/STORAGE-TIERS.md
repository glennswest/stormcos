# Two storage tiers on two storage nodes (#251)

**Owner, 2026-10-03:** "we will need to automate the formatting, and need a
stable stormcos to do this. I have a second dell with 3.5inch drives. So both
will long term be stormblock1/2 storage giving us 2 tiers."

| node | hardware | tier (slab) | pool | StorageClass |
|---|---|---|---|---|
| **stormblock1** | the Dell R230 (C2NR0Q2) + the 2.5-inch NetApp shelf | `warm` | `fast` | `fast` |
| **stormblock2** | a second Dell, 3.5-inch drives | `cool` | `capacity` | `capacity` |

This is the design. Each row of "What is left" names the issue that owns it.

## How a claim reaches a tier

1. **A drive gets its tier when it is enrolled.** A stormblock slab carries
   a tier (`hot | warm | cool | cold`, stormblock `placement/topology.rs`).
   stormdrive gives it one when it formats the slab: by the drive's kind
   (`DriveKind::default_tier`), or by `[stormblock] tier_map`.
2. **stormstorage pools select by tier, across nodes.** A pool is
   `[[pools]] name, selector {tier}, replicas, rung` (stormstorage
   `config.rs`, docs/architecture.md). Its legs are RAID1 members on other
   nodes' engines, so one pool spans both machines' slabs of that tier.
   Moving a volume between pools is tier migration (stormstorage#32).
3. **A StorageClass names the pool.** Volumes for PVCs are created by
   stormblock-csi's controller through stormstorage's `/api/v1` (owner,
   2026-10-06, stormblock-csi#29/#32). The provisioner is
   `csi.stormblock.io`; the class's `stormblock.io/pool` parameter becomes
   the create's `pool` (stormblock-csi#21). `stormblock.io/tier` becomes
   `tier` and `stormblock.io/spread` becomes `rung`; redundancy stays
   `stormblock.io/replicaSlaves`. A pool name stormstorage does not know
   fails the create with `INVALID_ARGUMENT`, an Event on the claim. A `fast`
   class:

   ```yaml
   provisioner: csi.stormblock.io
   parameters:
     stormblock.io/pool: fast
   ```

   stormcos does not ship the two classes yet (the last stormcos row in
   "What is left").
4. **The storage nodes are cluster members with role `storage`**
   (stormcluster#25): the taint `node-role.kubernetes.io/storage:NoSchedule`,
   only storage pods on them, and their volumes serve other nodes' and other
   clusters' PVCs. They are the ordinary image, given the role day 2, not a
   separately built storage image (see "Drift" below).

## Formatting by policy, not by hand

stormdrive already has most of it, all of it opt-in:
- discovery and monitoring;
- the NetApp sector reformat (520 → 4096, `src/format.rs`);
- `auto_add` with `auto_format_slab`, which registers a qualified drive and
  formats a slab, with a tier from `tier_map`.

Two things are missing for these two nodes:

- **The tier per node, not per drive kind.** Both shelves are likely SAS HDDs,
  so `tier_map` (kind → tier) gives them the same tier. stormdrive's config is
  in the shared service golden, the same on every node, so it cannot say
  "stormblock1's drives are warm".
- **The reformat as part of the policy.** `auto_add` skips a drive that
  `needs_reformat()`, and every NetApp drive does.

The answer proposed in stormdrive#45 and #42 is a **DrivePolicy** object
(`storage.storm.io`, storage-admin only, stormcos#250):
- a node selector and a drive selector (kind, size, sector size, shelf);
- the actions: reformat to 4096, enrol as data, the tier;
- the guards that already exist: never a drive holding data, one per
  failure domain.

It is filed as stormdrive#50.

## stormblock-csi's sidecars

stormblock-csi's controller Deployment and node DaemonSet run the upstream
CSI sidecars by golden name (`image: csi-provisioner`, running
`/csi-provisioner` and so on), because nodes pull nothing public. They are
pinned by their linux/amd64 child digests in `deploy/pinned-images.txt` and
imported as **optional** goldens (pinned components, not base-image members):
only a cluster running stormblock-csi needs them (#536, owner's option (a) on
stormblock-csi#40).

| golden | upstream |
|---|---|
| `csi-provisioner` | external-provisioner v5.1.0 |
| `csi-attacher` | external-attacher v4.8.0 |
| `csi-resizer` | external-resizer v1.13.2 |
| `csi-node-driver-registrar` | node-driver-registrar v2.13.0 |
| `csi-snapshotter` | external-snapshotter v8.6.0, the same release as the snapshot-controller (#357) and the snapshot CRDs (#170) |

## What is left

| step | owner | issue |
|---|---|---|
| DrivePolicy: per-node tier, reformat and enrol by policy | stormdrive | stormdrive#50 (new), with #42 |
| StorageClass `stormblock.io/pool` → stormstorage create | stormblock-csi | stormblock-csi#21 (done, 21b3bf2) |
| Tier migration between pools, verified on real engines | stormstorage | stormstorage#32 |
| A node joins as `storage` (node-side lifecycle) | stormcluster | stormcluster#21 |
| stormstorage reaches the other node's engine: the cross-node engine credential | stormcos | #241 (owner's decision) |
| stormblock-csi in the image (sidecars, controller) | stormcos / stormblock-csi | #357, stormblock-csi#40 |
| `fast` and `capacity` StorageClasses + stormstorage's two pools in its registry config | stormcos | here, after the rows above |
| A stable release on the Dell: the gate, and the Dell back up | stormcentral / master | stormcentral#349, #337 |
| Register the second Dell as `stormblock2` (its BMC address and service tag) | owner, then the master | asked on #251 |

## Drift

The old storage appliance (`deploy/image-storage.toml`, `PROFILE=storage`,
its own cluster, taint `storm.io/dedicated=storage:NoSchedule`) is retired
(#77). stormcluster#25 settled the day-2 shape: the normal image, role
`storage`, and the taint `node-role.kubernetes.io/storage:NoSchedule`.
The `bastion` profile is retired too (#269): every SNO starts stormipmi.
