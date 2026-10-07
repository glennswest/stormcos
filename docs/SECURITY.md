# Security on a node

**The rule (owner, 2026-09-25, #81).** Every listening API on a node is TLS
with a stormcert-issued certificate. Every client verifies it against the
node CA and authenticates, with a client certificate or a token. Nothing
answers anonymously except health probes on a separate port.

`deploy/test/check-security.sh` checks the rule from off the node and exits 1
on any listener that breaks it:

```bash
NODE=192.168.30.2 deploy/test/check-security.sh
```

## Storage: only admins change it (#250)

Owner, 2026-10-03: "we need to make sure we have a security model that non
admins cant format drives etc." One model across stormdrive, stormraid,
stormblock and the console:

- **Two roles ship in the release** (`deploy/manifests/47-storage-rbac.yaml`):
  - `storage-admin`: every verb on `storage.storm.io`;
  - `storage-viewer`: get, list and watch on it.
  - Neither aggregates into admin, edit or view, so a namespace admin is not a
    storage admin. Grant them by name with a ClusterRoleBinding.
- **Every storage kind lives in `storage.storm.io`:** drives and drive
  operations (stormdrive#45), RAID sets (stormraid#8), slabs, volumes and
  forge mode (stormblock#274).
- **What counts as destructive:** format, sanitize, wipe, partition; RAID
  create, destroy and replace; slab destroy; forge on and off. Each is either
  an object write the apiserver authorises, or a component call the component
  checks with a SubjectAccessReview against that group. A token is never
  trusted for existing.
- **The engine's node-local admin token** stays root-only on the node. The
  shared engine token that services mount covers only ordinary operations
  (stormblock#274).
- **The console** shows destructive actions only when the user's
  SelfSubjectAccessReview allows them. It confirms each one by naming the
  drive, and acts as the user (stormconsole#82).
- **Audit:** every destructive act records who, what and which drive, set or
  slab.

- **Controllers** write only their own kinds, never delete: stormraid's
  RaidSet controller runs as `kube-system/stormraid` with stormraid's
  `stormraid-controller` role (`94-stormraid.yaml`, #293): status, finalizers,
  and adopting a set it finds on its drives. Creating, growing, replacing or
  deleting a set is a person's write, so `storage-admin`.

`deploy/test/storage-rbac.sh` checks the two roles, that neither aggregates,
that each controller role reaches only its own kinds and never deletes, and
that no other role in the release can write `storage.storm.io`.

**Not yet true on a node:**
- An `sno` image still makes anonymous requests cluster-admin (#76 step 2),
  which includes storage-admin.
- **The engine's gate runs in audit mode** (`STORMBLOCK_ADMIN_GATE=audit` in
  the `00-stormblock` unit, #296). The node token still passes destructive
  verbs, and each such call is logged in the engine's `audit.log` as
  `allowed-audit-only`. Those callers are the node's own storage services, and
  each has to move before the gate can enforce:
  - stormcluster: forge on/off, stormcluster#27;
  - stormstorage: arrays, stormstorage#47;
  - stormdrive: slab format and drive close, stormdrive#46.
  #296 gives them the admin token or a storage-admin identity, and gives the
  engine its Kubernetes review. The line is then dropped, and the gate enforces.
- **A blade in maintenance** (baremetalservices#25) can wipe disks with no
  identity at all.
- **A DriveOperation** is refused for everyone until the apiserver stamps who
  created it (rustkube#210). That is safe, but drives cannot yet be formatted
  through Kubernetes.

## Latest run: C2NR0Q2 on 11.51, 2026-09-27

`check-security.sh`: 36 open ports, 35 break the rule (only 22 passes).
Changes since the 11.50 table below:

- **5100 (registry), 9093 and 9193 (stormstorage) are back.** All three are
  plaintext, and the registry serves `/metrics` and stormstorage serves `/`
  anonymously.
- **4245 (hubble-relay, gRPC) is new.** It is plaintext, and hostNetwork by
  design (`75-hubble-relay.yaml`).
- **4222 is open and unidentified.** It answers no HTTP, and nothing in the
  platform's repos names the port. It is listed as a gap until its owner is
  found.

## In the image spec since, not yet measured on a node

- **9102, stormcluster:** TLS only since stormcluster#5; plain HTTP on the
  same port answers `/healthz` alone. Its serving pair (`stormcluster-serving`,
  the node's name and address) and its client pair (`stormcluster-client`, CN
  `stormcluster:<node>`, O `stormcluster:nodes`, for pushing its record to
  other nodes) are minted by the apiserver golden (#279). Apart from
  `/healthz`, a reader needs a client certificate from the node CA or the
  token, and writing the record needs the group `stormcluster:nodes` or the
  token. Until stormcert#37, nodes on different CAs (after one adopts the
  cluster CA) do not verify each other. The console
  reads it with its own pair, `stormconsole-client` (CN `stormconsole`, no
  group, minted by the apiserver golden, #294), at `https://127.0.0.1:9102`
  (stormconsole#89). stormcluster also announces on the stormcast multicast
  group, `239.255.42.1:5514/udp`, and its stormd is on `0.0.0.0:9202`.
- **sectionsystems** (#227, not in a release yet: its unit waits on #259):
  `0.0.0.0:9103`, read-only status (`/api/v1/status`) and `/healthz`; its
  stormd on `0.0.0.0:9203`. It reads goldens through read-only engine exports
  with the node's engine token, and posts an Event on its Node as
  `kube-system/sectionsystems` (get nodes, create events in `default`,
  `96-sectionsystems.yaml`); it never acts on what it finds.
- **stormrdp** (sno, #69): RDP on `0.0.0.0:3389`, the RD gateway on
  `0.0.0.0:8443` (TLS), admin on loopback `9101`, and its stormd on
  `0.0.0.0:9201` (stormd#32), as every service's stormd.

## Inventory: C2NR0Q2 on 11.50, 2026-09-27

Measured from stormcentral.g8.lo with a TCP connect scan of every port, then
an anonymous request to each open one: TLS handshake, `GET /`, `GET /metrics`,
and for stormd `GET /api/v1/processes` and `/api/v1/logs`.

| port | what | TLS | anonymous gets | who calls it | gap |
|---|---|---|---|---|---|
| 22 | sshd (fedora login container) | ssh | nothing (key only) | people, stormcentral | — |
| 6443 | apiserver | yes, node CA (`CN=<node>.cluster.local`) | `/metrics`, and on `sno` everything (anonymous is cluster-admin) | control plane, kubelet, services, sc | #76, rustkube#90 |
| 2379 | fastetcd client | **mutual TLS** from #146 (node CA; not on 11.50) | nothing without a client pair from the node CA | the apiserver (`apiserver-etcd-client`), the console (`stormconsole-etcd`), stormcluster (`stormcluster-etcd`, its client: stormcluster#26) | — (peer :2380 still plaintext) |
| 2381 | fastetcd metrics (#242; not on 11.50) | **no** | `/metrics` only, read-only (WAL fsync, checkpoint, group-commit times); no client API | stormcentral's probes, the node's scraper | fastetcd serves metrics without TLS; same class as 10257/10259 |
| 2380 | fastetcd peer | **no** | raft, on the node's address | other members | fastetcd#23 (peer TLS flags discarded) |
| 9090 | storage engine | **no** | nothing (401, bearer required) | registry, kubelet, stormstorage, console, stormdrive, stormvm | stormblock#107 (token, done); TLS: stormblock#203 |
| 10250 | kubelet | yes, **self-signed** (`rcgen`), not the node CA | nothing (401) | apiserver, metrics | fixed in source (#81): the apiserver golden mints `kubelet-serving` from the node CA and the kubelet serves it; not yet in a release. A first boot can still race to the fallback (rustkube-node#89, stormd#31) |
| 10257, 10259 | controller-manager, scheduler metrics and health | **yes**: node-CA serving pairs, `--tls-cert-file` (#384) | `/healthz`, `/readyz`, `/livez` open; `/metrics` only for a bearer the apiserver's TokenReview accepts and SubjectAccessReview allows (`get /metrics`) | ironprom with `kube-system/ironprom` (`system:monitoring`, 95-ironprom.yaml); stormd's liveness probe on loopback `https://…/healthz` (#78) | closed (rustkube#90, #384) |
| 9098 | stormcert cluster tier | **yes**: the node CA (`--tier0`, one CA per node: stormcert#49, #289); the certificate names the node's address (#148) | anonymous: `/healthz`, `/readyz`, trust and federation bundles; everything else needs a client certificate from the node CA or an enrolment token; `/metrics` a client certificate | nodes asking for certificates; stormcluster's join enrolments | closed (stormcert#9) |
| 9081–9085 | stormd of fastetcd, apiserver, controller-manager, scheduler, kubelet | **no** | **`/api/v1/processes`, `/api/v1/logs`**, and the unauthenticated POST start/stop/restart of every process | stormconsole, people | stormd#32 |
| 9192, 9194–9196, 9199, 180, 8269 | stormd of stormdrive, stormconsole, stormvm, cadvisor, vmimages, stormlb, stormimds | **no** | the same: processes, logs, start/stop/restart | stormconsole, people | stormd#32 |
| 9092 | stormdrive | **yes** from stormdrive 0.21 + #352: a node-CA serving pair; plain HTTP answers health only | health; everything else needs a node-CA client certificate, a bearer allowed by storage-viewer/storage-admin, or the node admin token (`allow_anonymous` stays on until the console moves, stormconsole#49) | stormconsole, ironprom (client pair), the router (verifies it), people | stormconsole#49, then drop `allow_anonymous` |
| 9094 | stormconsole | **no** | the whole console, including its actions (pod delete) | people | TLS: stormconsole#48; login: stormconsole#15 |
| 9096 | cadvisor | **no** | `/metrics` | scrapers | cadvisor#4, #143 |
| 9099 | vmimages | **no** | its API | the kubelet, people | vmcloud-image-operator#16 |
| 80 | stormlb router | **no** | routed hosts | anyone (ingress) | stormlb#14 |
| 9962, 9963, 9965 | Cilium agent, operator, Hubble metrics | **no** | `/metrics` | scrapers | stormcos-cilium#10 |
| 4240, 4244 | Cilium health, Hubble peer | **no** | health / Hubble API | Cilium | stormcos-cilium#10 |
| 5100 | registry | — | not listening (#135) | nodes, test runner | stormblock-registry#55 |
| 9093, 9097 | stormstorage, stormipmi | — | not listening (#139) | — | stormstorage#6 when back |

stormimds (8169) answers only on the link-local address VMs use, by design.
The ironprom scraper (#64, `:9091`) is not on the node yet.

## What an attacker on the node's network gets today

- **The datastore:** fastetcd on `:2379`, plaintext and unauthenticated. Every
  Secret and ServiceAccount token, readable and writable.
- **Every process:** each stormd API stops, starts and restarts its processes,
  the apiserver's included, and serves their logs.
- **Cluster-admin:** on `sno` (every release today, as stormcentral stages
  `PROFILE=sno`), the apiserver treats anonymous requests as cluster-admin (#76).
- **The console,** with its actions.

These four are the priority; the others are read-only exposure.
