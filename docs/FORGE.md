# forge.g16.lo — the artifact host

**Status, 2026-12-29: the forge is forge1**, the EPYC machine, a stormcos node
with a 3+1 stormraid set. It is the only engine forge: builds, composes,
installs and the test registry use it. The old forge VM was archived and
deleted on 2026-12-22 (stormcentral#1452), so there is no fallback copy.
`forge.g16.lo`, `forge.g8.lo` and `forge1.g16.lo` all resolve to
`192.168.31.203`. The engine is on `:9090` and the registry on `:5100`, both
https with auth. A second forge, forge2, is planned (stormcentral#1738).

The sections from "What it is" on describe the deleted VM (`192.168.31.202`)
and are kept as history.

### What is left of #187

| goal | state on 2026-12-29 |
|---|---|
| A stormcos node is the forge, the old one is off | done |
| Rebuild the world, compose a release from it | 14.30 was composed from scratch on forge1; both flavors' last pve installs failed, on the VM probe (stormcentral#2427) |
| An update keeps the data, every image still served | **not met**, see below |

**Updates and data.** forge1's 14.18 and 14.19 installs (2026-12-16 and 12-17)
ended failed at "data half kept". 63 of the registry's blob volumes are no
longer on the engine (stormblock-registry#314). The registry made them with no
role, so they were in the system half, which an install lays again. That an
install dropped them is inferred, not proven (stormblock#880).

**Before forge1's next install or upgrade**, the release it takes must carry:

1. the installer fix of stormblock#880. The release's own engine does the
   install, so this protects the blobs already in the system half;
2. registry 0.102.0 or later (stormblock-registry b3be212): new blobs go to the
   data half, and a lost one is reported and fetched again.

14.30 has neither: its registry is 5b9963a, and #880 is open. Blobs in the
system half move out only once stormblock-registry#316 runs on the node. The
upgrade path itself is stormcentral#2550 and #2551: forge1 serves its own boot,
so the 2026-12-29 upgrade to 14.30 failed and forge1 came back by itself.

## The forge is a stormcos node (#187)

**Owner, 2026-10-03:** the first node of a site, installed from the ISO, can
become the site's forge. It is a bastion: one node (sno), or two, acting as
the master registry and the BMC/IPMI controller. It is optional, and it stays
a whole stormcos node, running containers and VMs like any other. **The first
one is the incoming EPYC machine** (owner, 2026-10-28: "we need stormraid for
our new build and forge epyc boxes"), a stormcos node on its own hardware.
Until 10-28 it was to be a stormcos VM on pve with pve's 4 × 10 TB SAS drives
passed through to it directly. Either way it has stormraid under its stormblock (owner, 2026-10-07 on
stormraid#18, settling #238: not `sas-lvm-thin`, whose md RAID5 does ~7
fsync/s, and not md RAID10). One format-2 stormraid set, parity 1, internal
journal (stormraid#42, #43), final before the forge holds data, because that
data must never need recreating. Releasing the drives from `sas-lvm-thin` is a
pve host step (the master's). It starts empty: every golden is made again
into it, each member traced to its recorded source (a Fedora package, an
upstream release or our commit, #447), and forge.g8.lo stays up, untouched,
until the new one has four releases that passed.

*(As planned before the move. In the event the old forge was deleted on
2026-12-22, before four releases had passed.)* forge1 was brought up by
2026-11-18 on 12.91, with its stormraid set Optimal.

### Named client credential image contract (#1709)

The image source seeds a bounded `stormcentral-forge-named-client` policy in
`stormcert-server.toml`. Only a requester in `stormcentral:forge` may request a
client certificate with `CN=forge-client:<name>` (lowercase letters, digits and
hyphens; at most 63 name characters), no SAN, no more than 720 hours, and O
values drawn from `stormcentral:forge-client:{read,map,seal}` (several O in one
certificate are kept, one scope each). A longer requested lifetime is denied,
not capped (`refuseOverMaxDuration`). The private key belongs to the browser or
CLI that requests it. The issuer's own certificate remains
`CN=stormcentral, O=stormcentral:forge` and keeps its separate `storage-admin`
binding.

The renewal policy and the named-client policy both match requester group
`stormcentral:forge`, and a matching policy's deny wins. Each one therefore
carries `matches.subjectPattern` (`^stormcentral$`, `^forge-client:`) so it
judges only its own CNs. Without that, each denied the other's requests,
stormcentral's own renewal included (#1712).

**Revocation by the issuer.** The named-client policy carries
`delegate = { revoke = true }`. stormcentral, with its own enrolled node-CA pair,
lists and revokes the certificates *that policy* approved at stormcert's `:9098`:
`GET /api/v1/delegations/stormcentral-forge-named-client` and
`POST …/revocations` with `{"subject": "forge-client:<name>"}` or a serial. It
cannot revoke its own certificate or reach `POST /api/v1/revocations`, policies,
signers, or the release of a retired name (403). A revoked name is retired:
the policy denies it again until an admin releases it
(`DELETE /api/v1/delegations/stormcentral-forge-named-client/retired/<CN>`). The
revocation lands in the node CA's CRL (`/data/stormcert/crl/root.crl`), which
the engine re-reads without a restart: the client gets 401 from its next
connection (stormblock#772).

The image binds each named-client O to exactly one `storage.storm.io` permission:
`read`, `map` or `seal` on the synthetic `forge-clients` resource. That resource
is an authorization target for the engine's per-request SubjectAccessReview,
not a general volume permission. The named groups receive no CSR rights,
`storage-user` or `storage-admin`. The engine config names the node CA CRL at
`/etc/stormcert/crl/root.crl`; stormcert re-signs it after revocation. The
apiserver already reads the same CRL and refreshes it every 30 seconds.

The image source is paired with stormcert#188 (bounded issue and delegated
revoke) and stormblock#772 (scope checks for every call, node-CA CRL reload and
last-used), both closed. The apiserver stage runs the shipped `stormcert` with
the seeded policies (`deploy/test/named-client-policies.sh`): renewal, a bounded
issue, the refusals, and the delegated revoke into the CRL. A forge1-class node
test must still prove read/map/seal grants, refusal of another verb and 401
after revocation before this source is claimed as shipped.

The earlier `sc-cred-<name>` scheme (stormcentral#1996, #1710) is retired:
stormcentral files only `CN=forge-client:<name>` since stormcentral#2054, and
a seal is the engine's `seal` review on `forge-clients` above. #1710's binding
of `O=stormcentral:scope:seal` to `destroy` on volumes is removed, and the
stage checks refuse any binding of `stormcentral:scope:seal` or
`stormcentral:credential`. A pre-#2054 `sc-cred-` certificate keeps only the
node-CA ordinary tier to its expiry.

### ktest's fleet issuer credential (#1826, once, on forge1)

The image seeds the policies ([SECURITY.md](SECURITY.md)); the credential is made
by an admin of forge1's stormcert, once a release carrying them runs there. The
admin pair is on the node, in `/data/stormcert/admin/`.

1. Make a key and a CSR with CN `ktest-fleet-issuer`, O `ktest:fleet-issuer`, no SAN:
   `openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout issuer.key -subj "/CN=ktest-fleet-issuer/O=ktest:fleet-issuer" -out issuer.csr`
2. As the admin, `POST https://<forge1>:9098/api/v1/namespaces/ktest/certificaterequests`:
   `{"metadata":{"name":"ktest-fleet-issuer-1"},"spec":{"request":"<issuer.csr>","signerRef":"root","usages":["clientAuth"],"expiration":"720h"}}`,
   then `POST …/ktest-fleet-issuer-1/approval` with `{"approved":true}`. The answer's
   `status.certificate` is the pair's certificate, good for 30 days.
3. Give ktest one private file (0600), its `node.issuer.credential_file`:
   `{"cert_pem","key_pem","ca_pem","engine"}`, with `ca_pem` from `admin/ca.crt` and
   `engine` `https://forge1.g16.lo:9090`.

Renew it the same way, under a new request name, before the 30 days end. The forge
engine's side, what `ktest:<node>` may do, is stormblock#857.

**One image, and forge is a day-2 fact of a running node, not an install
choice** (owner, 2026-10-03 and 2026-10-05: "a sno node should have it by
default"). Every node installs and boots as an SNO, and **every SNO is a
forge**: its engine serves the NVMe/TCP target and answers boot claims unless
its own persisted state says off (stormblock#287). There is no install-config
route (storminstall#7 closed) and no separate image or stormpump profile
(every SNO is also the bastion since #269: docs/BASTION.md).

- **The switch** is the engine's `PUT`/`DELETE /api/v1/forge` (admin token),
  kept in `<data_dir>/forge.json` across restarts and updates (stormblock#272).
- **Who flips it** is the node's own stormcluster, day 2 (stormcluster#16):
  - an SNO, including one released back from a cluster, is on;
  - a member of a cluster is off;
  - a two-node cluster may be a redundant forge (`Cluster.spec.forge: true`),
    and a third member is refused.
  - A forge stays outside a cluster otherwise.
- **The credential it needs:** stormcluster's unit mounts the engine token
  (`/run/stormblock` read-only, #283) for its reads. Forge on/off is a
  destructive verb: the engine takes it with its admin token or a
  `storage-admin` bearer (stormblock#274), and kube-system/stormcluster is
  bound to `storage-admin` (`88-storage-identities.yaml`, #296). The engine
  runs that gate in audit mode for now (`STORMBLOCK_ADMIN_GATE=audit`, #296),
  so the node token still gets through.

| piece | where | state |
|---|---|---|
| The engine serves NVMe/TCP and boot claims | stormblock#206 | done |
| …switched per node, kept in the engine, no unit or mount changes | stormblock#272 | done |
| …on by default on every SNO | stormblock#287 | done |
| Off on cluster members, on for an SNO and a forge pair | stormcluster#16 | done; engine token mounted (#283), storage-admin identity (#296) |
| Boot helpers served to machines (minismbd) | #364 | done (minismbd, minismbd-logs, minismbd-data in the image) |
| The master registry and the BMC controller | sbregistry, stormipmi | sbregistry on every node; stormipmi on every SNO (#269) |
| Cleanup, so a node-sized forge does not fill | stormblock-registry#70 | done |
| `registry-data` sized for a sync (4 GiB in the image; forge1 filled it in a 72 GB sync): the registry grows it through the engine's Volume object (stormblock#655, v24.26.0), and holds pulls to the space it has | stormcos#1042, stormblock-registry#194, #193 | registry side open; by hand meanwhile (STORAGE.md) |
| Builds and composes into a stormcos forge, boots from it | stormcentral#416 | done (`[build] forges`) |
| Data survives an update (N → N+1, every golden still served) | stormcentral#225 | done |
| A node's registry mirrors another forge, set day 2 (`PUT /v1/replication`, kept on the data slab), whole (`kind: "*"`, `POST /v1/sync`) | stormblock-registry#175, #177/#178 | done in registry v0.63.0 (golden-registry-3074c2d6596c); no stormcos unit change (the file stays at its default path on the data slab) |
| forge1 as the forge, the cutover | the master, stormcentral | done: only engine forge, old VM deleted 2026-12-22 |

Why not a wrapper in the stormblock unit: it would need new mount targets
(`/state`, a shell) in the stormblock golden, and a release pairing a new
stormpump with an older stormblock golden would then fail to start the engine,
and with it the node. The engine owning its forge settings keeps old and new
goldens pairable.

### Making a node mirror another forge

Written for forge1 mirroring the old forge.g16.lo, now deleted; the steps are
the same for any pair.

On forge1's registry (`:5100`, as a global admin), once a release carries
registry ≥ v0.63.0:

1. `PUT /v1/replication` with a peer for forge.g16.lo and a rule
   `{"kind": "*", "mode": "mirror", "from": ["<peer>"], "create_absent_tags": true}`.
   A bad policy answers 400 and changes nothing. A good one is written to the
   data slab and is live at once.
2. `POST /v1/sync` brings everything the peer lists now. The mirror then
   repeats every `mirror_every_secs`.
3. `GET /v1/replications` lists what is still missing, until it is empty.

The policy survives a restart and an update, because it lives on the data slab.
`DELETE /v1/replication` stops it.

## Boot overrides from stormipmi (#493)

A forge asks stormipmi what to do with each machine that claims a boot from
it: `hold`, `install` a release, `local`, or `recovery`. It then reports how
the boot went (stormblock#354, stormipmi#70). On a stormcos node the engine
is told where stormipmi is with `STORMBLOCK_BOOT_OVERRIDE_URL=http://127.0.0.1:9097`
in its boot.d unit. Every SNO runs stormipmi (#269), so a node serving claims
asks its own. stormipmi's writes are open while its `api.tokenFile` is unset,
so no token file is set yet. When stormipmi gets one,
`STORMBLOCK_BOOT_OVERRIDE_TOKEN_FILE` names the same file. If stormipmi
doesn't answer, the engine logs it and the boot goes on as it would have.

The forge is a stormcos node since #187, so it has this.

## Public images: only the forge pulls them (#321)

**Owner (stormblock-registry#57):** no public pulls. From sbregistry v0.30,
`SBREGISTRY_PULL_THROUGH` is off by default, so a node's registry fetches only
from its peers, never from a public registry. The forge is always one of them
(#271): install-config's `forge.url` (`/state/config/registry/forge-url`), else
the forge the node booted from (`/run/stormblock/forge/url`), with no
`replication.json` (stormblock-registry#145/#148); `replication.json` and the
cluster's peers file add to it. The forge (tier 2) is the one that may cache public images,
with `SBREGISTRY_PULL_THROUGH=1` and an allowlist in
`SBREGISTRY_PULL_THROUGH_ALLOW` (today's pins: `quay.io/cilium/*,docker.io/library/busybox`);
setting it is stormcentral#516. stormcos's builds take public images as
**pinned imports** by digest (`deploy/pinned-images.txt`), which are allowed
either way.

## What it was: the old forge VM (history)

One VM on `pve.g8.lo` that owns everything a node or a build needs to *fetch*,
and owns no compiling. Three jobs, one box:

| Job | Service | Port |
|---|---|---|
| Serve the whole-disk golden a node netboots from | `stormblock-serve` | NVMe/TCP `:4420`, API `:9090` |
| The pallet/stack view of those goldens | `sbregistry` | `:5100` |
| Destination for crates, container images and CI artifacts | (to be chosen) | — |

**As of 2026-09-02 forge is the only host that does any of this.** Both units
were removed from `dev.g8.lo` — not merely stopped: unit files, binaries and
data directories are gone, so neither can be restarted there by habit or by
accident.

**It does not build.** Builds are `sc-build` jobs, and **nothing is kept
between them** (owner, 2026-09-28: "private drive per build, and nothing
kept"): each job gets its own new volume for the checkout, target dir, `TMPDIR`
and `HOME`, deleted when the job ends. Since 2026-10-07 the jobs run on
disposable build VMs (`SC_BUILD_VM=1`, stormcentral#107); `dev.g8.lo` is
retired as a build box. So there is no shared `/build/cargo` and no shared
stormblock binary (`/build/cargo/stormblock/release/stormblock` is gone, #174).
Anything that needs stormblock builds a pinned revision inside its own job (as
stormuefi's stage does, stormuefi ccb9eb3, and `tools/pb-scale/run.sh` here) or
takes a stormblock golden. What moves to forge is the *output*, and it moves
**by push, not by file**.

> A build does not write a file into a directory on forge. It **pushes to the
> registry**, and the engine behind it owns the bytes.

`/srv/goldens` is only where a whole-disk *drive file* sits. The goldens
themselves live **inside the stormblock engine**, which is exactly what
sbregistry is a view of — it "owns no storage: every drive, pallet and clone it
reports comes from the engine at `:9090`". Landing a build output as a file in
an exported filesystem is not landing it in the golden store at all; it is the
staging step the design exists to remove.

The path is the OCI distribution API, `/v2/`, on `:5100`:

```
a build     →  push blobs + manifest to forge :5100/v2/…
            →  sbregistry serves /v1/pallets itself, passing through to the engine's /api/v1/pallets
            →  the engine allocates, writes and verifies inside the partition
```

`sbregistry pallet push` defines a pallet and pushes its members; `pallet
publish` puts it on a drive. A member may also be *by reference* — a layer
whose annotations name an image digest resolves to a volume already in the
engine rather than to bytes on disk, which is how an app pallet ships
containers without re-encoding them. Nothing is copied, staged or untarred.

**Verified 2026-09-02, from dev, over the g16 leg:**

```
GET  /v2/                                 200
GET  /v2/_catalog                         200   {"repositories":[]}
POST /v2/stormcos/test/blobs/uploads/     202 Accepted
```

so a build host can push to forge across the wire today. (The upstream README
still claims the OCI distribution API is unimplemented — stale Phase 0 text,
filed as
[stormblock-registry#26](https://github.com/glennswest/stormblock-registry/issues/26).)

## Why it is not dev.g8.lo

Written 2026-09-02, when `dev.g8.lo` both built and served (it does neither
now). Serving there was wrong in three ways at once:

1. **The wire.** Everything dev serves leaves through `vmbr0` on `lan0`, a
   2.5 GbE Realtek. A node pulling a 32 GB namespace over that is bounded at
   ~280 MB/s no matter what the storage does.
2. **The disk.** `/build/serve` lives on `impulse1` — an 8 TB ST8000DM004,
   spinning. A golden read cold comes off a platter.
3. **The blast radius.** A build that fills the SSD, or a `cargo` run that
   pins every core, degrades the thing nodes boot from. Serving should not
   share a failure domain with compiling.

forge fixes all three: its own NIC leg on the g16 fabric, goldens on NVMe, and
no compiler on the box at all.

## Shape

```
pve.g8.lo
  VM 2060  forge.g16.lo   8 cores · 24 GB (balloon floor 8 GB)  Fedora 43 Cloud
    net0  virtio → vmbr0   eth0  192.168.8.151/24   management, default route
    net1  virtio → vmbr1   eth1  192.168.31.202/20  g16 data, no gateway
    scsi0 services-lvm-thin   80 G  /              SATA SSD
    scsi1 test-lvm-thin      800 G  /srv/goldens   NVMe, xfs, label `goldens`
    scsi2 services-lvm-thin 1200 G  /srv/cache     SATA SSD, xfs, label `cache`
```

`vmbr1` is a new bridge over `mlx100g0`, with **no host IP** — pve already
reaches g16 through `vmbr0` and the default route, and addressing the bridge
would make that asymmetric. The bridge exists to hand the wire to guests.

forge keeps **one** default route, via g8. g16 is a directly connected /20, so
every node on the fabric is reachable over `eth1` without a second gateway.

Fedora 43 Cloud, matching the build hosts (then `dev.g8.lo`, now the build VMs),
so a binary built there runs on forge without a libc argument.

### Storage, and why each disk is where it is

**Goldens on NVMe (`test-lvm-thin`, Crucial P3 Plus 2 TB).** This is the disk
that has to feed the wire on a cold read, before page cache exists. Its thin
pool has ~1.5 TB free; `production-lvm` (Samsung 990 EVO Plus) is the faster
device but has only 276 GB free, which is eight goldens.

> The pool is named `test-lvm-thin` and this is not test data. Renaming it is
> a separate job — flagged, not done.

**Caches on SATA (`services-lvm-thin`, 2× Samsung 870 QVO).** Crate mirrors,
container layers and CI artifacts are read warm and written once. ~1.8 TB free.

**RAM is the serving asset.** After the first node reads a golden it is in page
cache, and the second node reads it from memory. 24 GB is sized for that, with
a balloon floor of 8 GB because `pve` has only ~34 GB uncommitted.

## The 100G leg — read this before believing the number

The ConnectX-5 is real and the optic is seated, and **the link will not do
100 Gb/s on this machine.**

```
mlx5_core 0000:85:00.1: 31.504 Gb/s available PCIe bandwidth, limited by
8.0 GT/s PCIe x4 link at 0000:80:1d.0 (capable of 126.016 Gb/s ... x16)
```

The card is in a **PCIe 3.0 x4** slot. The ceiling is ~31.5 Gb/s — about
3.5 GB/s — and it is shared by both ports. That is still ~12× the 2.5 GbE path
everything uses today, and it is the number to design against. Moving the card
to an x16 slot is the only thing that changes it.

**The link is up (2026-09-02, after the cable was reseated).**

```
mlx100g0  Speed: 100000Mb/s  Duplex: Full  Link detected: yes  <UP,LOWER_UP>
mlx100g1  no transceiver — dark
```

What is on the far end, from LLDP and from listening on the wire:

```
System Name       dsw1        Dell S5148F-ON, OS10 10.4.3.6
Port ID           ethernet1/1/51
Port Description  to-pve-mellanox
```

and an **untagged** broadcast from `192.168.16.1`, the g16 gateway. So
`1/1/51` — the GB10 port in the old plan — has been repurposed to pve and is an
**access port on the g16 fabric**. No VLAN tag; the guest leg is untagged.

Verified from forge over that leg: `192.168.16.1` and `192.168.31.252` both
answer at ~0.26 ms. **Not verified: throughput.** Nothing on g16 that answers
today runs `iperf3`, so the bridge has not been benched and the 31.5 Gb/s
figure remains a slot calculation, not a measurement.

### Jumbo frames — done, and verified end to end

The g16 fabric runs 9000 and NVMe/TCP is the reason. **No reboot was needed
for any of it**: MTU is live-settable on Linux. The one restart was forge
itself, because a guest cannot raise its own MTU past the `host_mtu` the
virtio device advertises — that is fixed at NIC creation, so the guest NIC has
to be re-made with `mtu=9000`:

```bash
qm set 2060 --net1 virtio,bridge=vmbr1,queues=8,mtu=9000
```

The chain, all four links of which must agree:

| Link | Where | Set by |
|---|---|---|
| `dsw1 ethernet1/1/51` | switch | already `mtu 9216` |
| `mlx100g0` | pve | own stanza in `/etc/network/interfaces` |
| `vmbr1` | pve | `mtu 9000` on the bridge |
| `tap2060i1` | pve | `mtu=9000` on the guest NIC |
| `eth1` | forge | NetworkManager `802-3-ethernet.mtu` |

**Verified** from forge, with DF set, after a forge reboot *and* after an
`ifreload -a` on pve:

```
frame 1500 → 192.168.16.1  PASS
frame 9000 → 192.168.16.1  PASS
```

Since that path is forge → `dsw1 1/1/51` → `dsw1 1/1/49` → Rose, a 9000-byte
frame arriving intact proves the switch port is still `mtu 9216` even though it
was repointed away from the recorded `to-gb10` config.

`192.168.31.252` fails at 9000 and passes at 1500. That is the microdns
*container* on Rose, whose veth is 1500 — a container property, not a fabric
one, and not on the path a booting node takes.

**vmbr0 / lan0 stay at 1500 on purpose.** Only the g16 chain is jumbo.

> **The trap, recorded because it cost a cycle here.** Setting the port MTU
> from an `up` hook on the bridge does not survive. `up` fires only on
> bring-up, so the next `ifreload -a` leaves `vmbr1` at 9000 and silently drops
> `mlx100g0` back to 1500 — after which jumbo frames vanish while 1500-byte
> traffic still works perfectly. `mlx100g0` needs its **own stanza** with its
> own `mtu 9000` so ifupdown2 owns it. Re-verified by running `ifreload -a` and
> re-testing.

pve forces 100G with autoneg off and the link came up, so link settings are
settled in practice.

### SR-IOV was chosen and is blocked; the bridge is what shipped

Enabling even a single VF fails:

```
mlx5_core 0000:85:00.0: not enough MMIO resources for SR-IOV
mlx5_core 0000:85:00.0: mlx5_sriov_enable: pci_enable_sriov failed : -12
```

The topology says why:

```
00:06.0  cap x16, linked x8  → RTX 5060 Ti (passed to ai.g8.lo)  window 16704M
80:1d.0  cap x4,  linked x4  → ConnectX-5                        window   128M
```

The card is behind a **PCH root port whose LinkCap is x4**, so it is
architecturally x4 and no other PCH slot improves it. The only x16-capable
port holds the GPU. That one slot is both why the window is 128 MB and why the
ceiling is 31.5 Gb/s. Inside that window the two PFs take 32 MB + 16 MB each,
and the VF aperture must be contiguous and aligned — with `NUM_OF_VFS 8` and
`VF_LOG_BAR_SIZE 1` it does not fit anywhere in what is left.

Two levers, both needing one reboot of the hypervisor:

- **`pci=realloc`** on the pve cmdline — Linux discards firmware's BAR layout
  and repacks that bridge's window. The window is 64-bit prefetchable above
  4 GB, so there is room to grow into.
- **`mstconfig -d 85:00.0 set NUM_OF_VFS=4`** (or 2) — shrinks the aperture the
  kernel has to find. `mstflint` is installed on pve.

Neither is done. **What shipped instead is `vmbr1`, a plain Linux bridge over
`mlx100g0` with a virtio NIC (8 queues) into forge** — no reboot, reversible,
and it preserves the shareability that SR-IOV was chosen for. Since the slot
caps everything at 31.5 Gb/s anyway, SR-IOV would buy latency and host CPU
rather than headroom. **Measure the bridge before spending a reboot on it.**

## Status update, 2026-09-30

What this page's *not done* list says has since changed:

- **Nodes boot from forge.** stormbootx claims `boothost/<name>` on forge's
  engine and attaches the machine's own clone over NVMe/TCP (`:4420`);
  `boothost/C2NR0Q2` and `boothost/pvetest1` are there (11.56). See
  [BOOT.md](BOOT.md).
- **Builds write goldens into forge.** stormcentral's component and stage
  builds write each golden straight into a volume on forge's engine and seal
  it (stormcentral#128); releases are composed on it.
- **Auth:** forge's engine still answers without a token: it runs a stormblock
  from before closed-by-default (v17), which has no `require_auth` at all;
  the build scripts send one when they have it (#89).
- **Its replacement** is planned as a stormcos instance on pve with pve's SAS
  drives passed through under stormraid (#187, top of this page).

## What is done (2026-09-02)

1. ~~SR-IOV VFs~~ — blocked, see above. `vmbr1` bridge over `mlx100g0` instead.
2. **VM 2060 created** from the Fedora 43 cloud image, disks and both legs as
   above, `onboot 1`.
3. **DNS registered.** `forge.g8.lo` → `192.168.8.151`, `forge.g16.lo` →
   `192.168.31.202`, both with PTRs.
4. **`stormblock` + `sbregistry` installed** from dev's pinned copies, units
   repointed from `/build/serve` to `/srv`, both `active`, listening on
   `:4420`, `:9090` and `:5100`.
5. **Golden copied and verified** — `sha256 d906c0e4…`, identical to dev's copy
   and to the hash `docs/BOOT.md` records for the namespace read back over
   NVMe/TCP.

## What was not done (2026-09-02; see the update above)

- **Nothing has booted from forge.**
- **The existing boot media is stale.** It carries
  `rd.stormblock.portal=192.168.8.150` — dev — baked into its command line, and
  dev no longer serves. The media must be rebuilt against `192.168.31.202`
  before it will boot. See [BOOT.md](BOOT.md).
- **The namespace has not been read back over the wire from forge.** The golden
  is verified identical on disk (`d906c0e4…`, checked on both hosts), but the
  NVMe/TCP read-back that `BOOT.md` records was done against dev.
- **Builds do not yet push here.** The golden on forge was copied by hand once.
  The registry accepts pushes over `/v2/` from dev today; nothing in the build
  drives it yet, so the copy step this VM exists to remove is still there.
  *(Since 2026-09-26: stormcentral builds every golden and seals it on forge;
  no hand copy.)*
- **No throughput measurement.** Every peer on g16 is either a Rose container
  with no key access or a powered-off blade, so there is nothing to `iperf3`
  against. 31.5 Gb/s remains a slot calculation, not a measurement — and the
  SR-IOV-versus-bridge question should not be settled until it is.
- **The crate / container / artifact role is not started.** `/srv/cache` is an
  empty 1.2 TB filesystem.

## Notes for whoever rebuilds this

**Use PVE's `ipconfig0`/`ipconfig1`, not a hand-written cloud-init v2 network
snippet.** Two attempts at a snippet failed and the reason is worth keeping:
the Fedora cloud image comes up as **`eth0`**, not `ens18`. A block keyed
`mgmt0` with a `name: "en*"` match reads as a *rename request*, cloud-init
cannot rename without a `macaddress` match, and the profile it writes then
binds `interface-name=mgmt0` — an interface that does not exist — while
NetworkManager's default DHCP profile quietly wins. Keying it `ens18` failed
for the plainer reason that there is no `ens18`.

**Binaries under `/srv` need an SELinux label.** They land `var_t` and systemd
refuses to exec them with `203/EXEC Permission denied`. The fix is persistent,
not a `chcon`:

```bash
semanage fcontext -a -t bin_t "/srv/serve/bin(/.*)?"
restorecon -Rv /srv/serve/bin
```

**`eth1` DHCPs on g16 once** on a fresh boot before cloud-init applies the
static, and microdns auto-registers the lease. The first time this left a stale
`forge.g16.lo` → `192.168.30.1` beside the real record; the second time — after
re-creating the NIC for jumbo gave it a new MAC — the DHCP registration
*replaced* the manual record outright.

The fix is a **DHCP reservation** pinning the leg's MAC to its static address,
so the transient lease registers the right thing instead of a wrong one:

```bash
curl -X POST http://192.168.31.252:8080/api/v1/dhcp/reservations \
  -H 'Content-Type: application/json' \
  -d '{"mac":"bc:24:11:bd:13:68","ip":"192.168.31.202","hostname":"forge","mtu":9000}'
```

It also hands out MTU 9000, so a DHCP path agrees with the static one. **Any
change to forge's `net1` regenerates the MAC unless one is given explicitly —
update the reservation when that happens.**

## Open

- **Crate and container destination.** "Destination for crates, containers etc"
  is agreed as a role; *what serves them* is not chosen. Candidates: a crates.io
  mirror/`sparse` cache, and either `sbregistry` growing an OCI distribution
  face or a separate registry alongside it.
- **Wiring the build to the push.** The mechanism exists and is verified
  reachable; what does not exist yet is the build actually doing it — dev still
  produces `stormcos-sno-10.20.img` locally and it was copied here once by
  hand. ~~NFS export~~ was considered and is wrong: it reintroduces the staging
  step. Nothing is copied into a filesystem.
  *(Since 2026-09-26: done by stormcentral, see above.)*
- **`test-lvm-thin` naming** — see above.
