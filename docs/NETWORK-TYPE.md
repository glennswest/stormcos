# The network type, chosen per node rather than built per network (#245)

**Status: design accepted, not built.** Owner, 2026-10-03: "fix flowsdn and
get it working. As a different build for now, and after it working, as a
network type." So the flowsdn flavor stays a separate build until it is a
working pod network, and only then does the switch below get built. Pods have
a network on it since #261 (11.81-flowsdn on pvetest1); its own acceptance is
flowsdn#291 (pods) and flowsdn#292 (Services, policy). Two more network asks from the same answer: a VLAN/bridge mode with a
default VLAN per namespace and a VLAN manager (#248), and multi-NIC pods and
VMs (#249).

**The original question.** Owner, 2026-10-03: "two diff network types at
the moment, and I want a third soon (Unless you can figure out how to do that
at flow over time)". The other build axes stay separate builds: server and
laptop editions, arm and x86.

**Answer: yes.** The network type can be chosen when a node is installed. One
release per arch × edition can carry every network type, and a node runs the
one it was given. Nothing in the image forces the network to be a build-time
choice. Today it is one only because two places are filtered by edition: the
image spec's member list and the kernel command line.

## How a flavor differs today

A flavor (`11.78`, `11.78-flowsdn`) is a separate composed release. What
actually differs between the two:

| place | cilium | flowsdn |
|---|---|---|
| `deploy/image.toml` members tagged `edition` | `cilium`, `cilium-operator`, `hubble-relay` | `flowsdn` |
| kernel command line (`compose-release.py` `cmdline_for`) | mounts the three cilium images | mounts `flowsdn` |
| `build-goldens.sh` `EDITION=` | pulls and converts the cilium images | builds flowsdn's agent (glibc with Fedora's OpenSSL when it has the `kubernetes` feature, #171) and CNI plugin, and carries flowsdn's own manifests (and `nft`, with the Kubernetes agent) |
| the apiserver image's `manifests.d` | Cilium's DaemonSet, operator, relay, LB pool and L2 policy, linked through `/pallets/cilium` | `60-flowsdn.yaml` (flowsdn's RBAC, config, agent DaemonSet, from its image, #264) and stormcos's masquerade DaemonSet (`network-flowsdn/63-flowsdn-masquerade.yaml`), linked through `/pallets/flowsdn`. No kube-proxy: Services are flowsdn's own (owner, #265; flowsdn#292) |
| every other image (stormpump, kubelet, control plane, services) | — | identical: 11.78-flowsdn picks exactly the images 11.78 does |

The last two rows matter. Everything except the network images is already
shared, and one apiserver image serves both flavors: each network's manifests
are linked through its own image's mount, so a link into the network the node
does not mount resolves to nothing and is skipped. The agent embeds its BPF
object, and its `install` writes the CNI plugin into the node's `/opt/cni/bin`
and `00-flowsdn.conflist` beside the node's CNI config. flowsdn has no operator and no relay yet (flowsdn#296).

## The design

**1. The release carries every network type's images.** Drop the `edition`
filter from the network members and their mounts. Each node then carries
every network image. An image nothing runs takes its own space and nothing
more, so the unchosen one costs slab space and nothing else.

**2. The node records its type.** The node's own manifest gets
`/state/config/stormcos.toml` → `[network] type = "cilium"`. It comes from the
install-config, which already has `networking.networkType` (cilium | flowsdn,
validated in storminstall's `install-config` crate). It is written at first
boot by #82's apply. `/state` survives updates, so the choice does too.

**3. The cluster applies only that type's manifests.** The network is
deployed through Kubernetes objects the apiserver applies at startup from
`/etc/kubernetes/manifests.d` in its image. The change:
- **Layout:** done in a different shape: each network's set is in
  `/etc/kubernetes/network/<type>/` (or in its own image), linked from
  `manifests.d` through `/pallets/<type>`.
- **Selection:** today it is which network image the node mounts. Once every
  release carries both, the apiserver applies the chosen type's set.
- **What that needs:** stormpump writes `NETWORK_TYPE=<type>` into
  `/state/config/env.d/rustkube-apiserver` (and `rustkube-node`) from
  install-config's `networking.networkType`, beside `[network] type` in the node
  manifest (stormpump#143). stormd already reads env.d over its `env_default`
  (#282), so it needs no change. The apiserver then runs `--manifest-dir
  /etc/kubernetes/manifests.d --manifest-dir /etc/kubernetes/network/${NETWORK_TYPE}`,
  which needs rustkube's `--manifest-dir` to be repeatable (rustkube#265).

Node-level pieces (bpffs, `/run/cilium`, `/opt/cni/bin`) are already shared by
both types. Nothing in stormpump's boot.d differs by network today.

**4. When it can change.** It is set at install or flow-over, on first boot.
On day 2 it can change only on a single-node cluster that has not joined
another: the old network's objects are deleted, its BPF pins and CNI config
are removed, and every pod is restarted on the new one. A cluster's members
must agree, so stormcluster refuses a join with a different type (#47/#38).

**5. Composing and testing.**
- **Compose:** stormcentral composes one release per arch × edition. The
  flavor loop (`11.78` / `11.78-flowsdn`) goes away, and with it a second
  install and a second set of release notes per release.
- **Testing:** test machines carry a network type in their boothost record or
  install-config, and the release gate runs each type as a mode on the same
  release.
- **A third type** adds images, a `manifests.d/network/<type>/` directory and
  a schema value, not another release.

## Size cost

These are image sizes (`build-goldens.sh`); the content is close to
the device size for the converted images.

| network | images | size |
|---|---|---|
| cilium | cilium 944 MiB, cilium-operator 192 MiB, hubble-relay 128 MiB | 1,264 MiB |
| flowsdn | flowsdn (agent + CNI, static musl) | 64 MiB |

- **Release size:** a release with both is 64 MiB bigger than today's cilium
  release, or 1.26 GiB bigger than a flowsdn-only one. Against the ~116 GiB
  system slab that is about 1%.
- **Install time:** a flow-over copies about 1.3 GiB more for a node that runs
  flowsdn. That is about 11 s at 1 Gb/s, and noise at 25–100 Gb/s.
- **Command line:** the cilium line as compose writes it is 2,034 of the
  2,047 bytes, and the flowsdn mount adds 19 more, so both no longer fit on
  it. The mount list in `/etc/stormblock/mounts` (stormblock#262, done; #259)
  removes the limit once the line drops its list (stormcentral#496).

## Recommendation

Do it, in this order:
1. **Make flowsdn a working pod network first.** Pods have one since #261;
   its acceptance is flowsdn#291 and flowsdn#292.
2. **The mount list off the command line** (#259 phase 2, after
   stormcentral#496). All network mounts on one line do not fit.
3. **The selection:**
   - stormpump#143: `[network] type` and `NETWORK_TYPE` in env.d from `networking.networkType`;
   - rustkube#265: `--manifest-dir` repeatable, so the apiserver applies the chosen type's directory;
   - stormcluster#33: reading the type, and refusing mixed types.
4. **Collapse the flavors.** stormcos drops the `edition` filter on network
   members and mounts, and stormcentral composes one release per arch ×
   edition with network-type test modes (stormcentral#656).

Steps 3 and 4 are filed and queued behind flowsdn's acceptance (flowsdn#291,
flowsdn#292), as the owner set the order (2026-10-03).

Until step 4, keep building the flavors as today.

### Installing the other flavor over kept data (#668)

The data half survives an install, so etcd still holds the old flavor's objects.
At start, the apiserver's manifest applier deletes what it applied in `Reconcile`
mode and no file names any more (rustkube#236); a link into the absent network
names nothing. Every object only one flavor applies says `Reconcile`
(`deploy/test/flavour-prune.py`). CRDs are kept, since pruning one deletes its
instances, and they run nothing.

The applier prunes only what it recorded, from the first start of an apiserver
with that change. Objects applied before it are in no record and stay until they
are deleted.
