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
- The kubelet's golden carries `/etc/kubernetes/mirror-namespaces.json`, which
  maps each PID 1 asset to its project. The kubelet puts each mirror pod there,
  so `sc get pods -n storm-block` shows stormblock (rustkube-node#418 reads it).
  Until then every mirror pod stays in `kube-system`.
- The console lists `storm-*` as system projects, hidden from a user's project
  list. An admin should see them with their pods (stormconsole#375).

## Phase 2: each service's own objects in its project

Each service's ServiceAccount and token, Secrets, ConfigMaps, Services and
Role(Binding)s move from `kube-system` to its project. It touches every
component that names its identity, such as:
- stormcluster's `tokens::NAMESPACE` and `service_tokens.accounts`;
- the engine's reviewer token (`kube-system/stormblock`);
- stormstorage's published Service, `stormblock-system/stormstorage`;
- stormcentral's checks and proofs.

It needs one release in which each component reads its new namespace. The plan
and its issues are #1020's follow-up.
