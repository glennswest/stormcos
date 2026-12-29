# Projects: one per node service (#1020)

Owner, 2026-11-18: "namespace usage similar to openshift". A project is a
namespace. Each platform component lives in its own, as OpenShift has
`openshift-monitoring` and `openshift-storage`, and `kube-system` holds the
control plane alone. 2026-11-19: "#4 project name per services", which is
option A: `storm-` plus the component's name without a leading `storm`.

| asset | project |
|---|---|
| stormblock, stormdrive, stormraid, stormconsole, stormvm, … | `storm-block`, `storm-drive`, `storm-raid`, `storm-console`, `storm-vm`, … |
| cadvisor, ironprom, registry, minismbd, vmimages | `storm-cadvisor`, `storm-ironprom`, `storm-registry`, `storm-minismbd`, `storm-vmimages` |
| fastetcd, rustkube-apiserver, -controller-manager, -scheduler, rustkube-node (the kubelet) | `kube-system` |
| the control container (fedora, sshd, ssh-keys) | `storm-control` |
| the node's plumbing (boot-ok, console-tty*, timesync, tlshd, …) | `storm-node` |

The table is `deploy/node/projects.toml`: a rule plus the exceptions.
`deploy/node/projects.py` applies it to every `spec` build-goldens.sh runs, so a
new service gets its project without an edit. `deploy/test/projects.sh` checks
that `08-projects.yaml` holds exactly the Namespaces that table gives.

## Phase 1: the projects, and each service's pod shown in its own

- `08-projects.yaml`: the 23 Namespaces, labelled `storm.io/system: "true"`.
- The stormpump root carries `/usr/share/stormcos/kubelet/mirror-namespaces.json`,
  which maps each PID 1 asset to its project. boot.d's `rustkube-node` binds it
  read-only at `/etc/kubernetes` (#1666), so a new service's project is a
  stormcos build, not a kubelet one. The kubelet puts each mirror pod there,
  so `sc get pods -n storm-block` shows stormblock (rustkube-node#418 reads it).
  Seen on pvetest2, 12.97-flowsdn: stormblock's pod is in `storm-block`.
- The console lists `storm-*` as system projects. An admin sees them with their
  pods, marked as system, with an All / Mine / System filter (stormconsole#375).

## Phase 2: each service's own objects in its project

Each service's ServiceAccount and token, Secrets, ConfigMaps, Services and
Role(Binding)s move from `kube-system` to its project. It touches every
component that names its identity, such as:
- stormcluster's `tokens::NAMESPACE` and `service_tokens.accounts`;
- the engine's reviewer token (`kube-system/stormblock`);
- stormstorage's published Service, `stormblock-system/stormstorage`;
- stormcentral's checks and proofs.

It needs one release in which each component reads its new namespace: #1240
has the plan.

### The identities, and where each one goes (#1240)

Each `stormcert-agent sa-token` mint in build-goldens.sh, and the
ServiceAccount, Roles and bindings in its manifest, move together. The token
file keeps its path (`/data/stormcert/<sa>.token`), so a service that only reads
the file needs no change. What changes is the subject, from
`system:serviceaccount:kube-system:<sa>` to `system:serviceaccount:<project>:<sa>`.

| ServiceAccount (kube-system today) | moves to | its manifest |
|---|---|---|
| stormblock | storm-block | 88-storage-identities |
| stormdrive | storm-drive | 88-storage-identities, 83-stormdrive |
| stormstorage | storm-storage | 88-storage-identities, 88-stormstorage-service |
| stormcluster | storm-cluster | 87-stormcluster |
| stormconsole, stormconsole-admin | storm-console | 89-stormconsole |
| registry | storm-registry | 95-registry |
| ironprom | storm-ironprom | 95-ironprom |
| cadvisor, cadvisor-scraper | storm-cadvisor | 96-cadvisor |
| stormraid | storm-raid | 94-stormraid |
| stormimds | storm-imds | 93-stormimds |
| stormrdp | storm-rdp | 86-stormrdp |
| stormlb | storm-lb | 85-stormlb |
| stormipmi | storm-ipmi (its BareMetalHosts' Secrets in `metal`) | 86-stormipmi |
| stormport | storm-port | 99-stormport |
| stormupdate | storm-update | 99-stormupdate |
| stormoptions | storm-options | 98-stormoptions |
| vmimages | storm-vmimages | 98-vmimages |
| stormcert-forge | storm-cert | 84-forge-signer |
| ssh-keys | storm-control | 98-ssh-keys |
| stormfw | storm-fw | 95-stormfw |
| stormfn, sectionsystems | their own projects (`storm-fn`, `storm-sectionsystems`) | 98-stormfn, 96-sectionsystems |
| vm-migration | **kube-system** (the kubelet's credential; the kubelet stays) | 88-storage-identities |
| cilium-certs, coredns, the cilium SAs, snapshot-controller | **kube-system** (the network and the control plane) | 2x–8x, 93 |

**Code that names one of these namespaces, filed per component:**
- stormcluster: `tokens::NAMESPACE` for every account it issues (stormcluster#120, done: an account may be `<namespace>/<name>`). **At the switch, `stormcos:stormcluster-tokens` must grant `serviceaccounts/token` create in every new namespace that holds one of those accounts.** The hand-over is all-or-nothing, so one missing grant leaves a worker with no tokens at all;
- stormupdate: its Lease and its hook namespace (stormupdate#49);
- vmimages: `lease_namespace`, which is already a setting (the registry's config, set at the switch);
- stormfw: its ConfigMaps (stormfw#6);
- stormcentral: it reads node-service pods in kube-system. This breaks in phase 1 already, when rustkube-node#418 moves them (stormcentral#1524).

stormblock and stormstorage name `kube-system` only for the control plane's own claims (fastetcd), which stay. stormcert's bootstrap tokens stay in kube-system, as Kubernetes requires.

`storm-fw`, `storm-fn` and `storm-sectionsystems` are added to projects.toml at the switch: they are pod workloads, not PID 1 assets, so the rule doesn't give them.

### The switch, in two releases (#1240)

**Release 1 (this one):**
- every node service's ServiceAccount also exists in its project;
- every `sa-token` mint makes the token from the new identity;
- every binding names both subjects, `kube-system/<sa>` and `<project>/<sa>`.

The old kube-system ServiceAccounts stay. A component still asking for a kube-system identity (stormcluster's worker tokens, a Lease in kube-system) keeps working, and a node that has the new tokens holds the same rights. Namespaced Roles stay where their objects are: stormfw's on Cilium's `cilium-config` stays in kube-system, with the subject `storm-fw/stormfw` (stormfw#6), and storage-users' in storm-users.

**Release 2 (#1452), with release 1 on the test machines (14.06):**
- 16 kube-system twins and every kube-system subject beside them go: cadvisor, cadvisor-scraper, ironprom, registry, sectionsystems, ssh-keys, stormcert-forge, stormconsole, stormfn, stormfw, stormimds, stormoptions, stormport, stormraid, stormrdp and stormupdate. A node that jumps here from before release 1 is fine: `sa-token` keeps a token only while it names the same ServiceAccount, so each is minted again for its project.
- **Five stay for now: the hand-over twins** stormblock, stormcluster, stormdrive, stormstorage and vmimages. stormcluster still issues them to joining workers from kube-system, because its `[service_tokens] accounts` (`["stormcluster", "stormdrive", "stormstorage", "vmimages"]`) and `engine_account` (default `stormblock`) are bare names, which mean kube-system (stormcluster#120). Dropping them first would leave a joining worker with no tokens, because the hand-over is all or nothing.
- **Granted ahead, so the master's settings can come in any order:** `stormcos:stormcluster-tokens` in storm-block, storm-cluster, storm-drive, storm-storage and storm-vmimages (each its own account), and vmimages' Lease Role in storm-vmimages beside kube-system's. stormupdate's Lease rights are cluster-wide already.
- `stormcert-cabundle` (#1637) is minted in storm-cert, stormcert's project, as `stormcert-forge` is. `stormgit-certs` (#1542) stays in kube-system until stormgit's own manifest binds `storm-cert/stormgit-certs` (stormgit#92).
- `deploy/test/kube-system-identities.py` fails on any other node-service identity in kube-system: a ServiceAccount, a mint or a binding subject.

**The master's settings, then release 3:**
- stormcluster's `[service_tokens]`: `accounts = ["storm-cluster/stormcluster", "storm-drive/stormdrive", "storm-storage/stormstorage", "storm-vmimages/vmimages"]` and `engine_account = "storm-block/stormblock"`;
- vmimages' `lease_namespace = "storm-vmimages"`; stormupdate's Lease and hook namespace `storm-update` (stormupdate#49).

Once those are in a release, the five hand-over twins and kube-system's vmimages Lease Role and token grants go, and the check's HANDOVER list empties.

