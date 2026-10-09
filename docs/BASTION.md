# The bastion (#90)

**Owner, 2026-09-25:** "boot a node as a bastion, and it can act as forge and
server management." **2026-09-27:** server8, a Supermicro MicroCloud node on
g16, becomes the first one (#144).

A bastion is a stormcos node like any other. It carries every golden, as
every node does, and differs only in what it starts: `PROFILE=bastion` in
`deploy/build-goldens.sh`. From one bastion a fleet can be brought up cold,
and forge (today `forge.g16.lo`, a hand-built box) becomes a stormcos node.

## What it starts

| unit | what | why |
|---|---|---|
| 00-stormblock | the storage engine, :9090 | always; on a bastion it is also the forge (see "Forge" below) |
| 10-registry | sbregistry, :5100 | goldens and images for the fleet |
| 20-fedora | the ssh login | always |
| 30-kube | fastetcd, apiserver, controller-manager, scheduler, kubelet | stormipmi keeps every machine as a `BareMetalHost` (with its BMC credentials in a Secret) in the apiserver |
| 40-services | stormimds, stormdrive, stormcluster (:9102) | on every node |
| 40-services | **stormconsole**, **stormlb**, **cadvisor** | the Machines page, reachable by name through the router |
| 40-services | **stormipmi**, :9097 | every BMC: power, serial console, service tag, the release each machine boots |
| 00-timesync, 50-stormpanel, 90-boot-ok | the clock, the panel on tty8, marking the boot successful | on every node |

It does **not** start stormstorage, vmimages or stormvm. A bastion runs no
volumes or VMs for anyone.

The kubelet registers with the taint `storm.io/dedicated=bastion:NoSchedule`
and the label `storm.io/role=bastion`, so no workload lands on it without a
deliberate toleration. `sc get nodes -l storm.io/role=bastion` finds it.

stormipmi gets the engine's token (`/run/stormblock` read-only,
`STORMBLOCK_TOKEN_FILE`) and a `[stormblock]` section that points at the
engine on the same node (`http://127.0.0.1:9090`,
`tokenFile = /run/stormblock/engine/api_token`). Without that section the
Machines API lists hosts, but every release is empty and `forge.error` says
"no forge configured".

`deploy/test/stage-build.sh` with `PROFILE=bastion ONLY=stormpump` checks all
of the above in the staged stormpump.

## Forge: every SNO is one (day 2)

Forge mode lives in every node's own engine now. `adopt-ublk` serves the
shared NVMe/TCP target and answers boot claims with an attach tuple
(stormblock#206). The switch is per node and kept in the engine, not in the
image (stormblock#272): `PUT /api/v1/forge` turns it on live, `DELETE` turns it
off, and `<data_dir>/forge.json` brings the same state back on the next start.
Both calls need the admin token.

It is **on by default on every SNO** (stormblock#287). The owner, on
stormcluster#16: "forge is off on all except sno nodes", and a forge stays
outside a cluster, except that a two-node cluster may be a redundant forge.
Each node's own stormcluster keeps its engine in line with that rule
(stormcluster#16, `Cluster.spec.forge` for the pair), with the engine token
from `/run/stormblock` mounted read-only (#283). Nothing in the image marks a node
as "the forge", and no profile is needed for it.

So booting machines from a bastion needs no bastion profile: any SNO does it.

## A bastion profile, or a day-2 role? (#269)

`PROFILE=bastion` is still a separately staged stormpump: the start set above
and the kubelet's taint are fixed when the image is built. No release carries
it (stormcentral stages `sno` only, stormcentral#112). Under the day-2 model
the same image serves every node, and stormpump chooses start lines by
`[cluster] role` and changes them live (stormpump#88). Whether a bastion
becomes such a role, or whether every SNO runs the server-management set, is
the owner's decision on #269. `PROFILE=bastion` and its stage check stay until
that decision is made.

## Gaps

- **Anonymous admin:** the bastion's apiserver runs `--dev-anonymous-admin`,
  like `sno`, because stormipmi and the console have no identity of their own
  yet (#76 step 2). On a machine that holds every BMC's credentials this is the
  first gap to close.
- **stormcentral stages `sno` only,** and its copy of stormipmi's config has no
  `[stormblock]`: stormcentral#112.
- **minismbd** (virtual media for BMCs) is registered as a component
  (stormcentral#98) but is not in the image and no profile starts it.
- **microdns** (the machine network's DHCP/DNS) is optional and not packaged.
- **An install on a test machine** is the master's, once the above land.
