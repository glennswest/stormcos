# Becoming a cluster

**Status:** design, with its operator started. **Owner, 2026-10-01 (#47):**
joining is driven by a cluster operator, **stormcluster**, which assigns roles
and tells nodes to join, in both directions; masters talk to masters, and
nothing changes unless the masters agree. stormcluster runs on every node
(`boot.d/40-services`, every profile, :9102, stormcos 78fd012, #210) and
announces the node on the stormcast group (`storm-cluster@0`). It is written
and unit-tested against a simulated cluster (stormcluster v0.1, 0.0.0); on a
node it refuses to form until `endpoint.mode` is decided (#47) and refuses
everything but drain/uncordon until the node lifecycle API exists
(`node_api.port`, #38). The `stormcos join` / `leave` / `token` commands below
are the original sketch of the steps. Discovery and the capability beacon below are built.

**The API is Kubernetes (owner, #38, 2026-10-03).** Join, promote, demote,
drain and split are `cluster.storm.io` custom resources: their `spec` says
what is wanted, their `status` what happened, including what stands in the
way. stormcluster reconciles them, on the masters for the cluster and on each
node for that node's own part (stormcluster#12). `sc` is the command line and
stormconsole the UI, both through the apiserver. The node acts through PID 1
(stormpump#88): start lines chosen by its role at boot, and the control plane
started and stopped at runtime: 30-kube's control-plane lines carry
`roles=sno,master` on every profile, and stormcluster writes `[cluster] role`
into `/state/config/stormcos.toml` (mounted read-write, with tier-0 and
`stormcert-agent` in reach; #282). It overrides a unit's settings through
`/state/config/env.d/<spec>` (`KEY=VALUE`, and a change restarts the unit).
fastetcd's data dir (`FASTETCD_DATA_DIR`) and the kubelet's apiserver
(`APISERVER_URL`) are set by stormd's `env_default`, which env.d overrides.
fastetcd is a kubelet static pod since #559: its `fastetcd` task fills
`FASTETCD_DATA_DIR` into the pod's manifest from env.d, or the default, and
places it again when env.d changes (docs/STATIC-PODS.md). Its membership comes
the same way (#635): a joining or promoted master's env.d/fastetcd sets
`FASTETCD_NAME=<node>`, `FASTETCD_INITIAL_CLUSTER=<name>=https://<ip>:2380,…`
and `FASTETCD_INITIAL_CLUSTER_STATE=existing`; unset, they are fastetcd's own
defaults (`default`, empty = a cluster of one, `new`), so an SNO is unchanged. A
master on an HDD or SMR disk also gets `FASTETCD_HEARTBEAT_INTERVAL=1000` and
`FASTETCD_ELECTION_TIMEOUT=5000` (#648) until fastetcd#167 separates the
replication timeout; the defaults stay 250/1000, since a lone member waits one
election timeout for its own vote at every start. A
node that joins or is promoted then starts fastetcd on a fresh data dir as a
member of the existing cluster, and a
worker's kubelet points at the cluster. This needs a stormd with `env_default`
in the images (stormd#43). With an older one, both stay as flags and the build
says so. The CRDs ship in the apiserver's manifests
(`81-cluster-storm-io-crd.yaml`), and stormcluster reaches the node's apiserver
as `kube-system/stormcluster` (`87-stormcluster.yaml`, its token minted into
`/data/stormcert/stormcluster.token`; #278).
On a joined worker the storage services use tokens the cluster issued, not the
node's own (stormblock#557 option A, #838): stormcluster asks the cluster's
apiserver for kube-system's stormblock, stormcluster, stormdrive, stormstorage
and vmimages tokens (a kube-system Role in `87-stormcluster.yaml`, only those
five; vmimages for its placements on other nodes' engines, #241) and writes
them over the node's in `/data/stormcert`, with `engine-cluster.json` for the
engine. stormdrive and stormstorage read the file on each call and bind the
directory, so a replaced token needs no restart. A release erases tier-0, and
the node's mints make its own again.
A join ends only once every DaemonSet that runs on the new node has a Ready pod
there, the pod network's agent among them (stormcluster#103); stormcluster reads
DaemonSets for it (get, list; #840).
A drain moves a pod's built-in stormblock claims to another node before it evicts
the pod (stormcluster#104): it annotates the claim `storm.io/move-to` and waits for
the kubelet's `storm.io/move-state: synced` (rustkube-node#338), reading PVs and
CSIStorageCapacities to pick the node (patch on claims, reads only otherwise; #841).

How a stormcos node that boots alone becomes one of several, without a second
boot, and where each piece of the Kubernetes stack runs while that happens.

## The rule this is built around

**A node boots useful, alone, knowing nothing about a cluster.** Joining is a
day-2 act performed on a running node, never a reason to install or reboot it.

That is the opposite of the OpenShift model this replaces, where
`install-config.yaml` decides a node's role before it exists, MachineConfig
renders it into Ignition, and changing your mind costs a reboot. That model
buys one thing — a node that is correct the first time it starts — and pays for
it with a provisioning system, a rendering pipeline, and a reboot per decision.
A node that is *already useful* does not need to be correct in advance.

Concretely: an unjoined node runs its own storage, its own registry, its own
control plane and its own node agent. It is a single-node cluster. You can put
workloads on it. Joining it to another cluster changes which control plane it
answers to, and nothing else about how it boots.

## What runs, and what it is

Everything is a container started by stormpump from an image on the node;
nothing is installed, and nothing pulls at boot.

| Asset | Role | Present when |
|---|---|---|
| `stormblock` | storage engine; adopts the ublk devices from the initramfs, serves `/serve/v1` and the management API | always |
| `registry` | image digests, clone minting | always |
| `fastetcd` | the datastore | control plane only |
| `rustkube-apiserver` | the API | control plane only |
| `rustkube-controller-manager` | controllers | control plane only |
| `rustkube-scheduler` | scheduling | control plane only |
| `rustkube-node` | kubelet + CNI plumbing (its image also holds a `kube-proxy` binary, which nothing starts: Cilium replaces it, and the flowsdn flavor handles Services itself) | every profile but `node` |
| *(no CSI driver)* | PVCs are the built-in `stormblock` StorageClass (the cluster default, `deploy/manifests/45-storageclass.yaml`): `rustkube-node`'s kubelet clones a sealed blank on the engine next door (minting one for a size class the image does not ship) and attaches it over ublk. A `CSIDriver` object, `stormblock.storm.io` with `attachRequired: false` (`46-csidriver.yaml`), A claim grows online (`allowVolumeExpansion: true`, #1032: the engine grows the volume in place, the kubelet its ext4 or xfs), and `VolumeSnapshot`s take the default class `stormblock` (`92-volumesnapshotclass.yaml`), served by the kubelet with no snapshotter sidecar. The CSIDriver tells the attach-detach controller to skip VolumeAttachments and, with `storageCapacity: true` (#151), has the scheduler place an unbound claim only where the node publishes room for it; there is no CSI driver process. **No CSI driver or sidecars on a node, by design**: they'd be five upstream images pulled into every node, which §What would destroy this rules out | always, as part of `rustkube-node` |
| `cadvisor` | container metrics | `sno` and `bastion` |
| `network-operator` | reconciles Cilium from a `Network` CR | **never in the image** (owner, 2026-10-09, network-operator#30): it is for other rustkube clusters; stormcos ships its network as manifests in the release (Cilium from stormcos-cilium's render, or flowsdn) |
| `system-operator` | day-1 storage sizing, device claim, node events | *not in the image* (see What is missing) |
| `stormcluster` | the day-2 operator: discovery, form, join, split (:9102) | every profile |

**A role is which assets are running, not a property baked into an image.**
stormpump can start and stop an asset in milliseconds, so promoting or
demoting a node is starting or stopping four containers — not an install, not
a reboot, and not a different image. Every node ships every image.

## Seconds, not hours

A cluster forms in **seconds**. That is a budget the design is held to, not an
aspiration, and it is achievable only because of what has already been removed:

| Step | Budget | Why it can be that fast |
|---|---|---|
| `init` on the first node | < 2 s | Write one CR and start four containers that are already on disk |
| `join --role worker` | < 2 s | Stop four containers, repoint one, restart it |
| `join --role master` | < 5 s + catch-up | Add a learner and start three containers; catch-up is bounded by how little bootstrap state there is |
| Three-node cluster, nodes already up | **< 15 s** | The three above, in sequence |

Nothing here installs, nothing pulls, and nothing renders a configuration. The
containers are made from images already on the node, and stormpump starts
one in milliseconds. A role change is process control — that is the whole
reason a role is not baked into an image.

### What would destroy this

Each of these is ordinary, reasonable-looking engineering that turns seconds
into minutes, and two of them have already bitten this stack:

- **Pulling anything at join time.** The moment a join needs an image that is
  not in the slab, the budget is the network's, not ours. Everything a node
  might need as a control-plane node ships in every node.
- **Waiting for a poll interval instead of an event.** A reconciler that
  notices on its next pass turns a millisecond into however long the loop is.
  Join must be event-driven end to end; the loop is the fallback, not the
  mechanism.
- **Warming up before serving.** The registry currently builds six blank
  filesystem templates at start-up and answers no HTTP until it finishes —
  minutes, for work that only makes the *first* PVC of each size faster. A
  warm-up must never gate readiness (stormblock-registry#20).
- **Verifying more than was asked.** Every check that runs at join is paid at
  every join. Checks belong in the console against running nodes, continuously,
  where they cost nothing and can be fixed where they stand.

### Measured, or it is not true

The claim is only worth making if it is checked, so the number belongs in a
test run on stormcentral's test machines (`stormcentral test run`; GitHub Actions
is off, #126):
bring up three nodes, `init` one, `join` two, and fail the run if it takes
longer than the budget. Anything that regresses it then shows up as a failing
test with a time in it, rather than as a cluster that quietly takes a minute.

Boot time is a separate number and is **not** currently seconds — a node takes
a couple of minutes from power to serving, most of it decompressing a 373 MB
initramfs and walking every device for its driver. That is worth attacking on
its own terms (a smaller initramfs for known hardware, drivers loaded from the
root rather than the initramfs), but it is not what "a cluster in seconds"
means: the nodes are up, and forming them into a cluster is the part that must
not take an afternoon.

## Joining

The hard part is not the mechanism, it is being honest about the data.

**Two running clusters cannot be merged.** Two Raft logs with independent
histories have no common ancestor; there is no correct interleaving of them,
and anything that claims to merge them is choosing a winner silently. So
joining never merges. It **adopts**:

- A node that has only ever bootstrapped itself has nothing worth keeping. Its
  datastore holds the objects it created to describe itself, and those are
  reconstructible. It discards them and adopts the cluster's.
- A node that has been running workloads has state that is not reconstructible.
  Joining such a node must be **refused**, with the objects that would be lost
  named. The operator can export what matters and retry with `--adopt-cluster`,
  which says the loss is intended.

That distinction is the whole safety story, and it is checkable: a node knows
whether anything other than its own bootstrap objects exists in its store.

### Worker

No datastore, so nothing to reconcile:

1. `stormcos join <endpoint> --token <t> --role worker`
2. Verify the endpoint's identity against the token's CA pin.
3. Stop `fastetcd`, `rustkube-apiserver`, `-controller-manager` and
   `-scheduler`.
4. Point `rustkube-node` at the cluster endpoint and restart it.
5. The node registers itself; the cluster schedules to it.

Joining takes seconds, with no reboot.

Leaving is a reboot (stormblock#291, the owner's 1B): a release records the
engine's erase-once ticket and boots into it, so the node comes back a fresh
single-node cluster with its cluster state erased. stormcluster does it
itself (stormcluster#21): it writes `reboot.tmp` in PID 1's request directory,
records the ticket (a storage-admin call, with its tier-0 token), answers the
coordinator, then renames it to `reboot` (stormpump#71). stormcos binds that
directory into stormcluster's unit (`stcreq`, #659). Without it a leave
answers 501 and asks for no ticket.

### Control plane

fastetcd is multi-node Raft, so a member is added rather than a log merged:

1. Steps 1–2 as above, with `--role master`.
2. Refuse if the local store holds anything beyond bootstrap (see above).
3. Add this node to the cluster's fastetcd as a **learner** — it receives the
   log without voting, so a slow or unreachable joiner cannot stall quorum.
4. When caught up, promote to voter.
5. Start the local apiserver, controller-manager and scheduler against the
   now-multi-member store. They are replicas, not a second cluster.

**The ServiceAccount signing key is cluster material** (#176). Every apiserver
of a cluster must hold the same `sa-token.key`/`.pub`, or a token one replica
signs fails on the other. Each node mints its own in tier-0 as an SNO (the
apiserver image's `stormcert-sa` one-shot, which keeps a key that is already
there). So the promote carries the seed's keypair, and the node writes it
before its role becomes `master`, refusing to flip if it can't
(stormcluster#38, built 10-21). Rotating it needs several verifying keys
at once, which the apiserver takes (`--service-account-key-file` repeatable,
rustkube#223, built). One gap left: the apiserver loads both files only at
start, so a node whose apiserver is already running when the pair arrives
(a promote to a node that is already a master, or a master join from an SNO)
keeps its old key until it restarts. rustkube#298 asks it to follow the files.
A single-node cluster is unaffected.

**Quorum is the operator's problem and must be stated as such.** Going from one
member to two makes the cluster *less* available, not more: two members
tolerate zero failures, where one tolerates zero but has no partner to
disagree with. `join --role master` should say so and require `--yes` when it
would leave an even member count.

### The token

A join token carries the endpoint, a CA pin, and an expiry. It is **built**,
as a stormcert `Enrollment` (#25): stormcluster mints one for the node being
joined (`POST /api/v1/enrollments` on stormcert's :9098, stormcluster
`src/clients.rs` `enroll`) with `endpoint`, `caPin`, `expiresAt`,
`boundHost` and `singleUse: true`, and the token is the object's name (32
random bytes). The CA pin is `sha256:` followed by the hex SHA-256 of the
CA certificate's DER `SubjectPublicKeyInfo`, its public key, not of the
certificate (owner, stormcert#16, #475): re-certifying the same key keeps the
pin, so tokens and stormcluster's cluster id stay valid; only a new key
changes it. stormcert enforces both bindings: the CSR must claim the bound
host (CN, `system:node:<host>` or a DNS SAN), and the token is claimed with a
compare-and-swap before signing, so it works once (stormcert#9, #36, #37). A
person asks for it through `sc node join` (sc#19), not a `stormcos token`
command. Nothing about it is in an image, so a node's identity is not decided
before it boots — which is the point.

### Where the cluster's pieces meet in the image

- **Worker tokens (#838, #241):** `stormcos:stormcluster` may create
  `serviceaccounts/token` for exactly `stormblock`, `stormcluster`, `stormdrive`,
  `stormstorage` and `vmimages` (resourceNames) in `kube-system`, so the cluster
  issues a joined worker's storage tokens to
  `/data/stormcert/<name>.token` instead of a shared secret. It also gets
  DaemonSets get/list (#840, the join's `WaitDaemonPods`), PVC get/list/patch and
  PV get/list (#841, a drain moves claims) and `nodes/status` patch (#568).
  `deploy/test/worker-tokens-rbac.sh` checks this on a real rustkube.
- **stormstorage at one address (#354):** `88-stormstorage-service.yaml` makes a
  selectorless `stormblock-system/stormstorage` Service on :9093. stormstorage
  runs under stormd, not in a pod, so its elected leader writes the Endpoints
  itself (`[store] publish_service`); the manifest ships none, and grants that
  namespace's `endpoints` get/create/update plus read of `clustermembers`.
  On a single node nothing writes or reads it.
- **API VIP in the certificate (#362):** the apiserver's serving certificate
  names `${CLUSTER_VIP}` (empty until stormcluster writes it to the master's
  `env.d/stormcert`). It is added only when the staged stormd fills that variable
  in an argument (stormd#72); otherwise the line is left alone.
- **Cluster CRD (#833):** `81-cluster-storm-io-crd.yaml` is stormcluster's own
  copy (spec.endpoint, spec.forge, status.operation.progress). A new schema reaches
  a kept store only with the apiserver image; `cluster-crd.sh` checks it.
- **Forge trust (#837):** `stormcos:forge-trust` holds `get` and `settrust` on
  `forge` (the engine's PUT `/api/v1/forge/trust`), not `update`.

## Choosing the network

CNI is a **cluster** property, not a node property: nodes in one cluster must
agree, and a node that has not joined has no cluster to agree with.

- **Unjoined**, containers run on the host's network — which is what stormpump
  already does with `profile host`. A single-node cluster needs no overlay, and
  giving it one would be work undone at the first join.
- **On joining**, the node runs the cluster's network, which comes with the
  release: Cilium (manifests rendered by stormcos-cilium) or flowsdn, its
  settings in those manifests, once, for the cluster. No operator reconciles it
  from a CR: network-operator stays outside stormcos (owner, 2026-10-09,
  network-operator#30), and the network is moving to flowsdn.

The node image therefore carries the Cilium container and no opinion about how
it is configured.

## The console

The one part of the assisted-installer model worth keeping is that there is a
**console** — somewhere to see the machines, decide what they are, and watch it
happen. What is not worth keeping is what it is a console *over*.

OpenShift boots a discovery ISO, inventories the hardware, runs validations,
waits for everything to be perfect, and only then installs. Every check it runs
is a *prediction* about a node that does not exist yet, the phase takes as long
as it takes, and nothing is running at the end of it — the install still has to
happen. The discovery phase exists because the booted node is useless: it
cannot answer questions about itself as the thing it will become, so a separate
phase is needed to ask them.

Our node is useful the moment it boots. It pivots to disk, its storage engine
adopts the devices, its registry and its control plane come up, and it is a
working single-node cluster before anyone has decided anything about it. So
discovery and installed are the same state, and the console is not an installer
— it is a view of real nodes running real services.

That changes what the console can promise:

- **Every check is against the running thing.** "Storage is healthy" is the
  engine's own `/serve/v1/ready`, not an inventory of disks that might work.
  "The image store has what it needs" is a registry answering, not a manifest
  being predicted. There is no gap between what was validated and what runs,
  because they are the same process.
- **Nothing is blocked on being perfect.** A node with a problem is a node that
  is running with a problem, and it can be fixed where it stands. There is no
  state in which a fault means starting the phase again.
- **Forming a cluster is an action, not a phase.** Pick the first node, `init`;
  pick the others, `join`. Each is seconds on a machine that was already
  serving, and each is reversible.

### Finding the nodes

A node announces itself by existing. It already emits to the multicast group
(`239.255.42.1:5514`) from the moment stormpump's log service starts (the
initramfs sends nothing) — hostname, boot id, and everything it is doing — so a console that joins the
group sees every node on the segment with no configuration on either side.
That is the same channel `mcastsyslog` reads, and the same reason it is
multicast: nodes do not know who is listening, and listeners do not have to be
registered.

A node's *capabilities* — cores, memory, drives, which pallets it booted, its
release and role — travel on a small periodic beacon beside the logs, not an
inventory protocol: stormpump's `storm-beacon@0` (#26, closed 10-01), which
stormcluster reads. That is enough to list a node and decide it is a candidate;
everything else comes from the node's own API once it has an address.

### What it is for after day 1

The same thing. A console that is only an installer is abandoned the day the
cluster exists, which is the day the interesting problems start. This one is a
view of running nodes from the first boot onward: the same list, the same
health, the same actions — join, promote, demote, drain, replace a disk. Day 2
is not a later phase that needs different tooling; it is every day, including
the first.

## Configuration, and where it comes from

Three tiers, and nothing else:

1. **The kernel command line** — only what is needed before storage exists:
   which slab, which volume is root, what to mount, `ip=`, `stormpump.syslog=`.
   (Time servers come from DHCP option 42, written to `/run/ntp-servers` for the
   `timesync` service. `rd.stormblock.ntp=` only switches the initramfs's clock
   step on or off, stormblock#251.) These cannot come from the cluster because they are
   how the node gets far enough to have one.
2. **The node's own data volume** — what it learned about itself: its identity,
   its join state, its device claims. Written by the node, read by the node.
3. **The cluster API** — everything a cluster agrees on: the `Network` CR,
   registry configuration, storage classes, policy.

There is no MachineConfig, no rendering step and no Ignition. There **is** an
`install-config.yaml` (owner, #82, 2026-09-29), but it does not decide roles:
it is first-boot input to tier 2, giving SSH keys, registry settings and a pull
secret, the API token, `options`, and this host's name and network. Every node
still starts as an SNO, and clusters are formed on day 2. See
[INSTALL-CONFIG.md](INSTALL-CONFIG.md). A node that has not joined is
configured entirely by tier 1 and 2, and both are things it can be told at boot
or discover for itself.

## Custom resources

The stack needs its own objects, and they belong with the component that
implements them rather than in a central schema repo:

What exists and what is design are kept apart (checked against each repo's
CRDs, 2026-09-30, #80, and against `deploy/manifests/*crd*.yaml`, 2026-10-09):

| Kind | Owner | For | Status |
|---|---|---|---|
| `VolumeSnapshot`, `VolumeSnapshotContent`, `VolumeSnapshotClass` (`snapshot.storage.k8s.io/v1`) | upstream external-snapshotter v8.6.0 | snapshots of claims | **in the release** (`91-volumesnapshot-crds.yaml`, #170); the snapshot-controller too (`93-snapshot-controller.yaml`, image `/pallets/snapshot-controller`, upstream v8.6.0, pinned by digest, #357); the driver's csi-snapshotter waits on stormblock-csi#40 |
| `VirtualMachineSnapshot`, `VirtualMachineRestore` (`snapshot.kubevirt.io/v1beta1`) | the kubelet (rustkube-node) through stormvm | a VM's snapshot and restore | **in the release** (`92-kubevirt-snapshot-crds.yaml`, #170); served by the kubelet, no controller |
| `VirtualMachine`, `VirtualMachineInstance`, `VirtualMachineInstanceMigration` (`kubevirt.io/v1`) | rustkube (controllers, `migrate` subresources) and the kubelet through stormvm | VMs, and live migration of a running one | **in the release** (`90-virtualmachineinstances-crd.yaml`; the migration kind since #288, rustkube#184); the transfer itself is rustkube-node#40 |
| `MigrationPolicy` (`migrations.kubevirt.io/v1alpha1`, cluster-scoped) | the kubelet reads it (rustkube-node#397) | whether a live migration may switch to post-copy (`allowPostCopy`, `completionTimeoutPerGiB`, `bandwidthPerMigration`), for the VMIs and namespaces its selectors match; none matching means pre-copy | **in the release** (`90-migrationpolicy-crd.yaml`, #1038); post-copy itself is stormvm#132 |
| `Cluster`, `ClusterMember` (`cluster.storm.io/v1alpha1`) | stormcluster | the cluster and each node's place in it: join, promote, demote, drain, split | **in the release** (`81-cluster-storm-io-crd.yaml`, copied from stormcluster, #278) |
| `CiliumLoadBalancerIPPool` (`cilium.io/v2`), `CiliumL2AnnouncementPolicy` (`cilium.io/v2alpha1`) | Cilium (v1.20.2, verbatim) | LoadBalancer addresses and their ARP answers | **in the release**, cilium flavor only (`56-cilium-lb-crds.yaml`, #215) |
| `RaidSet`, `RaidPool`, `RaidSpares`, `RaidBench` (`storage.storm.io/v1alpha1`) | stormraid | RAID sets on a node's drives; a RaidSet's `spec.scrubRequest` asks for a full scrub, a RaidBench benchmarks (and overwrites) drives, both run by the node's daemon (stormraid#71, #856) | **in the release** (`94-stormraid-crds.yaml`, #293); the controller runs on every node (60-stormraid) |
| `Drive`, `DriveOperation`, `DrivePolicy`, `Shelf`, `HostBusAdapter`, `CardOperation` (`storage.storm.io`) | stormdrive (its controller on every node) | a `Drive` per physical drive on the node; a `Shelf` per enclosure or backplane it sees, with its bays; a `HostBusAdapter` per SAS card, and a `CardOperation` flashes one (firmware or BIOS, a storage-admin write); a `DriveOperation` formats (with T10 PI `protection`), enrols or closes one, a storage-admin write; a `DrivePolicy` does it by node selector | **in the release** (`82-stormdrive-crds.yaml` from stormdrive cdd6451, #683, #1242, its role `83-stormdrive.yaml`, #369); the controller is on (`[kubernetes] controller = true`) |
| `Volume`, `Replication` (`storage.storm.io/v1`, cluster-scoped) | stormblock (each node's engine publishes its own volumes and replications, stormblock#655) | a `Volume` per engine volume, named by its uuid, labels `storm.io/node` and `storm.io/name`; its spec's `sizeBytes`, `sealed`, `access`, `retention`, `redundancy` and `resync` are taken back by the node's engine within 15 s (a grow is `status.lastResize`, a refusal `status.specError`); a `Replication` is a sync from a peer engine, run on its `storm.io/node` | **in the apiserver image** (`82-stormblock-crds.yaml`, copied from stormblock's `deploy/crds.yaml` at b56852a6, with `stormcos:stormblock-objects` bound to `kube-system/stormblock`, #1050); a spec change is a storage-admin's |
| `Image` (`registry.storm.io/v1`, namespaced) | stormblock-registry (every node's registry is its controller, stormblock-registry#187) | an image by digest, imported or pushed, where it is placed, and each node's copy of it (`status.nodes`) | **in the apiserver image** (`95-registry-image-crd.yaml`, copied from stormblock-registry; its identity `kube-system/registry` in `95-registry.yaml`, token `registry.token`, 10-registry pointed at the node's apiserver, #1043); the controller runs once the node's registry carries #187 |
| `MachineConfigPool`, `MachineConfig` (`machineconfiguration.openshift.io/v1`, cluster-scoped) | stormupdate (stormupdate#70) | a pool per node role (`master`, `worker`) and a rendered config per release a pool has run (`rendered-<pool>-<hash>`, the controller annotation), so `oc get mcp`/`oc get mc` and `oc adm prune renderedmachineconfigs` work (#1490, sc#151) | **in the apiserver image** (`99-machineconfig.yaml`: both CRDs and `stormcos:machineconfig-writer` for stormupdate); the pools and rendered configs are stormupdate#70's |
| `NetworkAttachmentDefinition` (`k8s.cni.cncf.io/v1`) | the Multus/OpenShift standard | an extra network for a pod (`k8s.v1.cni.cncf.io/networks`) or a VM (KubeVirt `multus` network) | **in the release** (`97-network-attachment-crd.yaml`, #249); acted on by rustkube-node and stormvm once they land |
| `HostFirewallPolicy` (`stormfw.storm.io/v1alpha1`) | stormfw | the node host firewall: which ports on a node answer whom; stormfw renders it into the backend's cluster-wide policy (Cilium or flowsdn) | **in the apiserver image** (`95-stormfw-crd.yaml`, the default policy `95-stormfw-default.yaml` in audit, role `95-stormfw.yaml`, token `stormfw.token`; #877); stormfw itself is not on the node yet |
| `ClusterUpdate` (`stormupdate.storm.io`) | stormupdate | one action upgrades the cluster to a release, node by node | **in the release** (`99-stormupdate.yaml`, #208); stormupdate on every node |
| `CertificateSigningRequest` signers `kubernetes.io/kube-apiserver-client`, `…-client-kubelet`, `kubernetes.io/kubelet-serving` | stormcert's external signer (the node CA) | the test runner's and kubelets' certificates; the controller-manager leaves these signerNames (`--csr-external-signer-names`) | **in the release** (`84-csr-signer.yaml`, `/etc/stormcert-server.toml`, #286); no signing Policies yet (stormcert#129) |
| `CertificateSigningRequest` signer `storm.io/sqlair-serving` | stormcert's external signer (the node CA) | SQLair instances' serving pairs, filed by sqlair-operator | **in the release** (#1764): approved only by Policy `sqlair-operator-serving` (one ServiceAccount, `<name>.<ns>.svc[.cluster.local]`, never the apiserver's names; `docs/SECURITY.md`) |
| stormfn's RBAC (`kube-system/stormfn`) | stormfn | its identity on the node | **in the apiserver image** (`98-stormfn.yaml`, token `stormfn.token`, #636); the service itself waits on the registry switch |
| `Network` (`network.storm.io`) | `network-operator` | CNI style and its parameters | **not in stormcos** (network-operator#30): the CRD and operator are for other rustkube clusters |
| `WanderingVolume` (`stormblock.io/v1alpha1`) | `stormblock-operator` (stormblock-csi repo) | a volume that follows its workload (wandering RAID1) | **exists** as a CRD; the operator is not in the image. `VolumePolicy` is gone (stormblock-csi#17, #365): bandwidth class and copy count are StorageClass parameters |
| `StormVolume`, `StormSnapshot` | `stormblock-operator` | volumes and snapshots as objects, beyond a PVC | *design*: no CRD anywhere |
| `StormTemplate` | `stormblock-operator` | sealed filesystem templates and their standing clones | *design*: no CRD anywhere |
| `StorageDevice`, `NodeStorage` | `system-operator` | device claim, day-1 sizing | *design*: system-operator defines no CRDs (it works on `Node`s); drives are stormdrive's (`/api/v1/drives`, its kube `Drive`) |
| `Registry`, `RegistryMirror` | registry operator | registry configuration and mirroring as cluster state | *design*: the operator doesn't exist |

PVCs need no new kind and no CSI driver: the kubelet serves the built-in
`stormblock` StorageClass itself (a volume made from a pre-formatted empty image, attached over
ublk, a PV bound and reclaimed by it). `stormblock-csi` is a separate, optional
driver with its own class, `stormblock-csi`, which is **not** the default
(stormblock-csi#23) and is not in the image. The `Storm*` kinds are for the
things a PVC cannot express: a sealed template, a standing clone, a snapshot
policy.

## What is missing

Repos that exist and are not yet integrated into the image:

- `system-operator`: no image in the release yet. (`network-operator` is not
  coming: it stays standalone, network-operator#30.)
  (`rustkube-node`, `rustkube`'s control plane, `fastetcd` and `cadvisor` are
  images in every release now.)
- `stormblock-csi`: an optional CSI driver with its own non-default class; node
  PVCs are the kubelet's built-in `stormblock` class. It, its operator and the
  five CSI sidecars are carried in the image but not mounted or started
  (`[mounts] carried`, #820); stormoptions applies them when the catalog entry is
  enabled (its role covers the entry's kinds, #933).

Work that does not exist anywhere yet:

- Promote to master and a worker keeping the API through a master reboot are
  not shown yet (stormcentral#1272, #47). The worker path (form, join, one API
  through the VIP, pod + claim + VM on the worker, reboot and rejoin, release to
  SNO, dissolve) passed twice on the pvetest pair (stormcentral#360, 12.70 and
  12.71-flowsdn); the VIP is in the apiserver's certificate (#362). stormlb's
  API moved to `127.0.0.1:9109` (stormlb#30), and stormcluster dials it there
  (stormcluster#110). sectionsystems runs on every node (#227).
- The bootstrap-only check that makes refusing a lossy join possible.
- A registry operator and its CRs.
- fastetcd learner-then-promote as a single supported operation rather than two
  calls an operator has to sequence correctly.

## Why not a config file

Because a file describing a node has to be written by something that knows
about the node before the node exists, and that something is a provisioning
system. Every node that boots identically and discovers its role is a node that
needs no such system, no rendering, and no reboot to change its mind. The
cluster is the source of truth for everything a cluster agrees on; the command
line is the source of truth for the handful of facts that must precede storage;
nothing else needs a file.
