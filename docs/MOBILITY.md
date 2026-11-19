# Mobility on a multi-node cluster (#806)

The owner's order (2026-11-06): *"after formatting and getting forge going,
getting multi node, and then testing vm and container movement, cross raid pvc
and container movement."*

The two-node cluster exists: stormcentral#360 closed on 2026-11-07 after
`testhost cluster-test` passed on pvetest1 (seed) + pvetest2 (worker), on both
flavours (cilium 12.70, flowsdn 12.71-flowsdn). That pair is formed and
dissolved inside the paired test. The five mobility tests run on that pair
first, then on hardware. Each records a sample on Releases → Performance and a
line in the release notes.

This page lists what each test needs, what is built, and what is missing, as
of 2026-11-07. It is the plan for #806, not a description of working features.

## The five tests

| # | Test | Measured | Pass |
|---|---|---|---|
| 1 | **Container movement**: a pod with a stormblock claim, drained off node A, starts on node B | eviction → Ready on B | the claim's bytes on B equal A's (sha256 of a written file set) |
| 2 | **VM live migration** A → B with its disk (`VirtualMachineInstanceMigration`) | downtime, total time | guest uptime unbroken; a checksum loop inside the guest never fails |
| 3 | **VM cold move**: a stopped VM starts on the other node with its disk | stop → guest up on B | disk bytes equal; the guest boots from it |
| 4 | **Claim across RAID sets**: a bound claim's volume moves to another RAID set or shelf (forge1's set; between nodes' pools) | copy time, pause (if any) | the pod keeps running or the pause is stated; bytes verified |
| 5 | **Container + claim together**: a workload and its claim move to another node *and* RAID set in one operation | operation time, pause | as 1 and 4 |

## What exists and what is missing

### 2. VM live migration: built, not wired on nodes

Built and unit-tested against stand-ins:
- rustkube#184: the `VirtualMachineInstanceMigration` CRD and controller
  (`status.migrationState`). The CRD ships in the apiserver image (#288).
- rustkube-node#40 (306d475, ca8a9a0): the kubelet drives both halves. The
  source mirrors each disk to the target through stormstorage
  (stormstorage#44); the target waits for `synced`, starts qemu with
  `-incoming defer`, and receives over TLS. Then the disks are cut over.
- stormvm#30 (649f712): the memory stream over qemu `tls-creds-x509` with the
  node pair, verify-peer, multifd ×4, auto-converge, a 300 ms downtime limit.

Missing:
- **#682 (stormcos):** the kubelet's settings.
  - **The migration pair: wired.** `--migration-tls-cert/-key/-ca` are the
    kubelet-serving pair and `ca.crt`. A join's `stormcert-agent adopt
    --install` makes that pair the cluster-issued node certificate
    (stormcluster's `ADOPTED_PAIRS`: CN `system:node:<node>`, the node's names,
    serverAuth + clientAuth), with the cluster's anchors in `ca.crt`, so two
    joined nodes trust each other. On an SNO it is the node CA's (an SNO never
    migrates).
  - **Its credential: wired.** `--stormstorage-token-file` is
    `/data/stormcert/vm-migration.token`, kube-system/vm-migration, which may
    only create and update `vmmigrations` (88-storage-identities.yaml). The
    cluster's stormstorage reviews it at the apiserver (stormstorage#117) on
    its own token, now bound to `stormcos:token-reviewer`. sno and master nodes
    mint it; a worker gets the cluster's from its join (stormcluster#118).
  - **`--stormstorage`: not yet.** The kubelet reads `STORMSTORAGE_URL` from
    its environment, so stormcluster writes it into `env.d/rustkube-node` when
    it turns the cluster stormstorage on (stormcluster#89).
  - Port range 49152–49215 between nodes: no host firewall enforces yet, and
    the default policy allows it between nodes (SECURITY.md).
  Without these settings every migration fails and gives its reason, which is
  safe.
- The kubelet refuses some VMs, and says why: cloud-hypervisor VMs, VMs on a
  claim disk (only disks the VM owns move), pod-network VMIs. The test VM is
  qemu, with a golden-clone root plus `emptyDisk`, on the node bridge.
- stormvm#30 and rustkube-node#40 stay open until a live run between two nodes.
  stormstorage#101 (no live e2e of the disk mirror) closes on the same run.

### 1, 3, 4, 5. Claims and stopped VMs between nodes: no mechanism yet

The built-in StorageClass is **node-local**: a claim is a volume on its node's
engine, and its PV has that node's affinity. The owner's decision on
rustkube-node#68 (2026-10-07) was that replicated claims across servers come
through stormblock-csi, and that the built-in class stays node-local. So today:
- a drained pod with a built-in claim is evicted, and its replacement stays
  Pending, because the PV pins it to node A. Nothing moves the claim
  (stormcluster's drain evicts, #94).
- a stopped VM has no VMI, so the running-disk move (rustkube-node#302,
  `storm.io/move-disks`) does not apply. Nothing moves its disks to B.
- stormblock-csi would make claims reachable from any node, but no release
  runs it (#820: the master's registry entries, stormcos-options#16, #538).

Pieces that already exist and a move could reuse:
- stormstorage#44: mirror an in-use local volume to another node, `synced`,
  cut over (used by the VM live migration and #302's disk move).
- rustkube-node#302: the flow for a VM disk (mirror, pause, cut-over, switch,
  retire the source; progress in an annotation). stormblock#519 relays the
  owner change to the peer.
- stormstorage#32: tier migration between pools (stormstorage volumes).

Missing for test 4 whatever is decided:
- **stormblock#426:** move a volume onto a *named* slab, drive or RAID set,
  online, with progress (today `…/tier` picks any slab of a tier).
  stormblock#373: retier holds the volume manager for the whole move.
- **stormraid#49:** forge1's set is not brought up yet (P1).

**Decided (master for the owner, 2026-11-07, option A): the built-in claim
itself moves.** The volume is mirrored to the target node (stormstorage#44),
onto a named set if asked (stormblock#426). The pod is stopped for the
cut-over, and the pause is measured. The claim is rebound to the target, and
the pod starts there. A drain asks for the move instead of only evicting.
stormblock-csi classes (option C) can follow once stormblock-csi ships (#820).
Filed:
- **rustkube-node#338:** move a bound built-in claim (PVC annotation
  `storm.io/move-to`, mirror while the pod runs, `synced`, cut over on release,
  rebind under the same PVC name, start on B). Tests 1, 5.
- **rustkube-node#339:** a stopped VM's disks move to another node, so it
  starts there. Test 3.
- **stormstorage#106:** migrate onto a named slab, drive or set on the target,
  and of a detached volume. Tests 3, 4, 5.
- **stormcluster#104:** the drain moves a pod's built-in claims, waits for
  `synced`, then evicts. Test 1.
- **stormblock#426** (commented): the named target also when a leg is created.
- **stormcos_qa#84:** the mobility suite (a test whose mechanism is missing is
  reported as skipped with its issue).

### Where the tests run

The tests are a stormcos_qa suite, run by stormcentral's runner on a
two-node cluster:
- **stormcentral#1271:** the runner needs a cluster for topology suites. It
  proposes `two-node` on the pvetest pair (what #360 forms).
- **stormcentral#1161:** a suite may not drain or reboot a node itself (the
  test standard grants no node writes). Test 1's drain is a fault the runner
  runs between two phases of the Job.
- Samples to Performance and the release-notes line come from the runner, as
  for #360's steps.

## Order

1. #682 (kubelet settings) → test 2 on pvetest1/2 (no other missing part).
2. rustkube-node#338 + stormcluster#104 → tests 1, 5; rustkube-node#339 →
   test 3 (stormstorage#106 for a detached volume).
3. stormblock#426 + stormstorage#106 + stormraid#49 → test 4 on forge1's set, then between nodes'
   pools.
4. stormcos_qa#84 + stormcentral#1271 / #1161 → all five run every release,
   then on hardware.
