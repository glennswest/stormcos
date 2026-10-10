# The bastion (#90)

**Owner, 2026-09-25:** "boot a node as a bastion, and it can act as forge and
server management." **2026-09-27:** server8, a Supermicro MicroCloud node on
g16, becomes the first one (#144).

**Owner, 2026-10-09 (#269): every SNO is a bastion.** There is no bastion
image or profile. Every SNO starts **stormipmi** (every BMC: power, serial
console, service tag, the release each machine boots), as every SNO is a
forge (below). A node is "the bastion" when BMCs are registered in it: it
holds them as `BareMetalHost` objects in its own apiserver. One idle service
per SNO is the cost.

## What it starts

The normal SNO set (docs/BOOT.md), with stormipmi in it:

| unit | what | why |
|---|---|---|
| 00-stormblock | the storage engine, :9090 | always; it is also the forge (below) |
| 30-kube | fastetcd, apiserver, controller-manager, scheduler (`roles=sno,master`), kubelet | stormipmi keeps every machine as a `BareMetalHost` (BMC credentials in a Secret) |
| 40-services | stormconsole, stormlb, and the rest of an SNO's services | the Machines page, reachable by name through the router |
| 40-services | **stormipmi** (`roles=sno`), :9097 | every BMC |

stormipmi reads the engine's token (`/run/stormblock` read-only,
`STORMBLOCK_TOKEN_FILE`), and its `[stormblock]` section points at the engine
on the same node (`http://127.0.0.1:9090`). Without it the Machines API lists
hosts, but every release is empty and `forge.error` says "no forge
configured".

A node that joins a cluster stops stormipmi (`roles=sno`). Keeping it running
there while the node still holds BareMetalHosts is stormcluster's to decide.
Workloads may run on an SNO that manages servers: there is no taint.

`deploy/test/stage-build.sh` (`ONLY=stormpump`) checks the start line and the
token mount; `PROFILE=bastion` is refused with the reason.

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

So booting machines needs no profile either: any SNO does it.

## Gaps

- **Anonymous admin:** an SNO's apiserver runs `--dev-anonymous-admin`, because stormipmi and the console have no identity of their own
  yet (#76 step 2). On a machine that holds every BMC's credentials this is the
  first gap to close.
- **minismbd** (virtual media for BMCs) runs beside stormipmi on every SNO
  since #364 (SMB :445, its API on loopback :8445).
- **microdns** (the machine network's DHCP/DNS) is optional and not packaged.
- **The live check** (a BMC registered on an SNO, power and SOL from the console) is the master's install.
