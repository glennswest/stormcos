# The network type, chosen per node rather than built per network (#245)

**Status: design accepted, not built.** Owner, 2026-10-03: "fix flowsdn and
get it working. As a different build for now, and after it working, as a
network type." So the flowsdn flavor stays a separate build until it is a
working pod network (#145, flowsdn#291/#296; its BPF object needs the build
box's toolchain, stormcentral#367), and only then does the switch below get
built. Two more network asks from the same answer: a VLAN/bridge mode with a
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
| `build-goldens.sh` `EDITION=` | pulls and converts the cilium images | builds flowsdn's agent and CNI binaries |
| the apiserver image's `manifests.d` | Cilium's DaemonSet, operator, relay | until #261, **the same Cilium manifests**; since #261, links pick flowsdn's (agent DaemonSet, CNI install) because only its image is mounted |
| every other image (stormpump, kubelet, control plane, services) | — | identical: 11.78-flowsdn picks exactly the images 11.78 does |

The last two rows matter. Everything except the network images is already
shared. And **the flowsdn flavor is not yet a working pod network**: nothing
starts `flowsdn-agent`, its image lacks the BPF object, and its manifests,
operator and relay are open questions (stormcos#145, flowsdn#296). A runtime
switch therefore needs a second network that works before it has anything to
switch to.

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
- **Layout:** the common manifests stay where they are, and each network's
  set moves to `manifests.d/network/<type>/`.
- **Selection:** the apiserver applies the chosen subdirectory.
- **What that needs:** stormd learns `${NETWORK_TYPE}` from the node manifest,
  as it already fills in `${NODE_IP}` (stormd `nodevars.rs`), and rustkube's
  `--manifest-dir` takes two directories, or applies one named subdirectory.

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
- **Command line:** three cilium mounts and one flowsdn mount together add
  about 18 bytes to today's cilium line, which leaves about 70 of the 2,047
  bytes. That is fine until the next component; stormblock#262 (moving the
  mount list off the command line) removes the limit.

## Recommendation

Do it, in this order:
1. **Make flowsdn a working pod network first** (stormcos#145, flowsdn#296).
   Until then a switch has nothing to switch to, and the second flavor is
   only a packaging test.
2. **stormblock#262.** All network mounts on one command line need the room.
3. **The selection:**
   - stormd's `${NETWORK_TYPE}`;
   - rustkube applying the chosen `manifests.d/network/<type>/`;
   - #82 writing `[network] type` from `networking.networkType`;
   - stormcluster refusing mixed types.
4. **Collapse the flavors.** stormcos drops the `edition` filter on network
   members and mounts, and stormcentral composes one release per arch ×
   edition with network-type test modes.

Until step 4, keep building the flavors as today.
