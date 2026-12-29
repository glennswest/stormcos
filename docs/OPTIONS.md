# Optional servers (#128)

**Owner, 2026-09-27:** stormcos needs optional servers: services a cluster
runs only when asked, each managed by its own operator, which creates
instances, gives each its drive, and manages the fleet. **Only the options
operator is installed by default**; every other optional operator, and so every
optional service, comes in through it. Its decisions were taken on
2026-10-06 ("agree with all recommendations, execute"; stormcos-options#2–#5,
#138).

| service | what | operator | its resource |
|---|---|---|---|
| nextnfs | NFSv4 server | nextnfs-operator | `NFSServer` (`nextnfs.storm.io/v1alpha1`) |
| rocketsmbd | SMB server | rocketsmbd-operator | `SMBServer` (`rocketsmbd.storm.io/v1alpha1`) |
| irondirectory | AD-compatible identity provider | irondirectory-operator | `Directory` (`irondirectory.storm.io/v1alpha1`). **Not carried for now** (#1724) |

**irondirectory is left out of releases (#1724, owner 2026-12-04).** Its image is
made from fastetcd's and does not rebuild (irondirectory#90), and every wave since
12-01 was refused for it (irondirectory#92) and held fastetcd back. Releases carry
neither `irondirectory` nor `dirop`, and stormoptions' catalog drops its entry
(stormcos-options#37) so nothing offers the option. After StormKernel is done,
irondirectory resumes #90, and one commit restores the member, its `[[slab.golden]]`
and its carried line.

## stormoptions: the one default

`stormoptions` (repo stormcos-options, golden `golden-stormoptions-…`) runs as
a **stormd service from boot.d on the control plane**, with a `[kube]` table
for its apiserver identity. Its API is `:9106` (`/healthz`, `/metrics`,
`/api/v1/options`).

- **One cluster-scoped `Option`** (`options.storm.io/v1alpha1`) per optional
  service, seeded from a built-in catalog, **disabled**. Seeding never flips
  `enabled`.
- **Enable** (`spec.enabled: true`, by `kubectl`/`sc` today, later the console
  and install-config's `options:`): creates the option's namespace, applies its
  CRDs and RBAC (an allow-listed set of kinds, in a fixed order), and starts its
  operator as a **Deployment** from the operator's golden.
- **Disable** scales the operator to 0 and keeps the namespace, CRDs, resources
  and PVCs. **Purge** removes them, and takes a person and the option's own name.
- **Unavailable** when the release does not carry the operator's golden.
- **Upgrade** is the release: a new release brings new goldens, and stormoptions
  rolls the options one at a time (#138), or on `options.storm.io/restart`.

## How an option's goldens sit in the image (#140)

An optional service and its operator are ordinary image members on the system
slab, mounted at `/pallets/<name>`, where the kubelet roots a pod whose image
is that name. They get no boot.d unit and no data or logs volumes: the operator
runs as a Deployment and its instances as pods, with PVCs for their drives. The
registry marks them `start = false` (stormcentral#81), and image.toml's
`[mounts] optional` makes their mounts `?vol:path`, so a release that carries no
golden for one still boots and stormoptions reports the option `Unavailable`.
nextnfs, nfsop (#140), rocketsmbd, smbop (#390), stormgit (#638), network-operator for the VLAN option (#1475) and stormblock-csi with its operator and sidecars (#820) are carried this way, listed in `/etc/stormblock/carried` and not mounted at boot (#826; the kubelet clones the sealed golden, needs rustkube-node >= cfb9471);
cloudid (#1841) is carried the same way but is no Option: a person applies its own `deploy/cloudid.yaml`, on forge1 only;
irondirectory and dirop (#922) were carried the same way and are left out for now (#1724).

## The contract every optional service follows

1. **Goldens, not installs.** A release *carries* the service's and its
   operator's goldens and starts neither. Nothing is in boot.d for them.
2. **One namespaced resource per instance**, in the operator's API group: what
   to serve, **the drive** (a PVC by size and class, or an existing claim), the
   address (a Service with a LoadBalancer IP, #215, or a host port), the version
   and resources.
3. **The operator reconciles each into standard objects:** a pod from the
   service golden, its PVC/PV (kept when the resource goes, unless
   `reclaim: Delete`), a Secret, a Service, and `status` (phase, address, golden,
   conditions, last error).
4. **Fleet:** list and status across namespaces; upgrade one instance at a time,
   each healthy before the next; restart; resize the drive; disable without
   losing data.
5. **Health and metrics:** each instance's own health endpoint feeds `status`
   and the console, and `/metrics` is served.
6. **Auth:** an instance that calls the storage engine presents the node's
   engine token (#104). SMB and NFS against irondirectory come later.
7. **Console:** a page per service kind (stormconsole).
8. **Tests** per the test standard: short (create, ready, delete), medium (a real
   client mounts, writes, reads; an upgrade keeps the data), long (overnight churn).

## What is left

| piece | where | state |
|---|---|---|
| stormoptions in the image (unit, start line, `/state` ro, `[kube]` identity) | #346 | done |
| A release carries an optional golden without starting it | stormcentral#81 | done: registry `start = false` |
| install-config `options:` → enabled at first boot | stormpump#101 (write `/state/config/options`), stormcos-options#9 (read it) | open |
| The catalog's nextnfs and irondirectory entries | stormcos-options#8 | open (irondirectory-operator#9) |
| Acceptance on a test machine (short/medium/long) | stormcos-options#1 | open |
| nextnfs and its operator as components | #140 | in the image: members `nextnfs` and `nfsop` (system slab, no blanks, nothing in boot.d), mounted optionally at `/pallets/nextnfs` and `/pallets/nfsop`; registry `start = false` |
| rocketsmbd and smbop in the image | #390 | done the same way |
| stormgit in the image (stormfn's git server) | #638 | done the same way; its catalog entry (admin Secret first) is in stormoptions (stormcos-options#15); stormoptions' role makes its 20Gi claim (`persistentvolumeclaims` get/create/patch, no delete) |
| An option operator's ClusterRole/Role and its binding | #935 | done: stormoptions holds `escalate` and `bind` on `clusterroles`/`roles` (Kubernetes checks `bind` on the referenced role, not on the binding); stormoptions-rbac.sh binds rules it does not hold itself |
| A CSI driver option's kinds (stormblock-csi, stormcos-options#16) | #933 | done: stormoptions may get, create and patch DaemonSets, CSIDrivers, StorageClasses, MutatingWebhookConfigurations and VolumeSnapshotClasses (no delete); before it, observing stormblock-csi's node DaemonSet was a 403 on every tick, even with the option off |
