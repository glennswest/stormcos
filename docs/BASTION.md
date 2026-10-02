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

## Forge: what the node's engine does not do yet

forge.g16.lo runs stormblock as the full daemon (`stormblock --config
stormblock.toml`): an NVMe-oF/TCP target on :4420, the iSCSI target,
discovery, and boot claims answered with an NVMe-TCP tuple. A node runs
`stormblock adopt-ublk`, which serves the management API and the per-export
portals (`/serve/v1`) and **no shared :3260/:4420 target and no discovery**
(stormblock README). A claim's reply carries no attach tuple when no NVMe-oF
target is running. So a bastion can hold boothost synonyms today, but it
cannot yet boot another machine. See stormblock#206.

## Gaps

- **Forge mode on a node's engine:** stormblock#206.
- **Anonymous admin:** the bastion's apiserver runs `--dev-anonymous-admin`,
  like `sno`, because stormipmi and the console have no identity of their own
  yet (#76 step 2). On a machine that holds every BMC's credentials this is the
  first gap to close.
- **stormcentral stages `sno` only,** and its copy of stormipmi's config has no
  `[stormblock]`: stormcentral#112.
- **minismbd** (virtual media for BMCs) is not a golden yet (stormcentral#98).
- **microdns** (the machine network's DHCP/DNS) is optional and not packaged.
- **An install on a test machine** is the master's, once the above land.
