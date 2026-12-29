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
  - `storage-user` (#241, #557): get, list, watch, create, update and delete, no destroy: what a caller on another node needs on an engine (read, create, clone, attach, and remove what it created) with its own ServiceAccount bearer, which that engine reviews (stormblock#382). The engine reviews a delete as `delete` only on an object whose recorded creator is the caller, and as `destroy` (storage-admin only) on anything else, objects from before stormblock#422 included. No engine token is shared across nodes (owner, 2026-10-09). vmimages' ServiceAccount holds it: vmimages sends this node's engine the node token and every other node's engine its SA bearer (`[kube] tokenFile = /data/stormcert/vmimages.token`, vmcloud-image-operator#47); on a joined worker that token is the cluster-issued one (stormcluster's `service_tokens.accounts`, #241).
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
  deleting a set is a person's write, so `storage-admin`. So is making a
  RaidBench, which overwrites the drives it names (#856): the controller only
  reads it and writes its results.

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
  - the registry: golden seals and deletes, images/build and the pallet verbs (#905). Its own `kube-system/registry` token, bound to `stormcos:registry-engine` (`95-registry.yaml`), which allows only those (`destroy` on fstemplates, volumes, images, pallets and goldens; `create` on goldens), not storage-admin. The 12.95 audit run found it the last caller on the node token.
  Each now has its own `kube-system` token from tier-0, bound to
  `storage-admin` (`88-storage-identities.yaml`, #296), and the engine
  reviews such bearers against the node's apiserver as `kube-system/stormblock`
  (`STORMBLOCK_KUBE_API`, `_CA`, `_TOKEN_FILE` in `00-stormblock`). Once a
  node shows they use them, the line is dropped and the gate enforces (#368).
- **Drives cannot be formatted through Kubernetes** on a node yet: the
  release ships no `Drive`/`DriveOperation` CRDs, and stormdrive runs with
  `controller = false` (#369).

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
- **sectionsystems** (#227, on every node once the registry places its
  image): `0.0.0.0:9103`, read-only status (`/api/v1/status`) and `/healthz`; its
  stormd on `0.0.0.0:9203`. It reads goldens through read-only engine exports
  with the node's engine token, and posts an Event on its Node as
  `kube-system/sectionsystems` (get nodes, create events in `default`,
  `96-sectionsystems.yaml`); it never acts on what it finds. Its unit: host
  network and host PIDs (it reads each process's binary through the host's
  `/proc`), the engine token, `/dev` (read-only exports), `/sys` read-only,
  the release and tier-0 read-only.
- **9099, vmimages** (#320): TLS from its node-CA serving pair (`vmimages`,
  the node's name and address and loopback). Every call but health is
  authenticated (a bearer by TokenReview, or a node-CA client certificate
  whose CN is the user) and then authorised by SubjectAccessReview on
  `storm.io` `cloudimages`/`cloudimageplacements`. The console presents
  `stormconsole-client`, granted those kinds by `89-vmimages-console.yaml`, so
  there is no shared token; it does so once its registry config has
  `[vmimages] ca_file/cert_file/key_file` (console >= d04adc0, stormconsole#55;
  an older console refuses those keys at start). Until a release carries that
  console, vmimages' config keeps `allowAnonymous = true`, so plain and
  credential-less callers are still served; dropping it is
  vmcloud-image-operator#16.
- **80, the stormlb router** (#363): the router's certificate
  (`router`: `*.storm1.g8.lo`, the node's name and address) is minted into
  tier-0, but the router serves it only once its config turns `[router.tls]`
  on (stormlb#21); until then `:80` is plain. Routes to an https backend
  (stormdrive) are verified against the node CA (`backend_ca_file`).
  The console's ingress route carries `storm.io/backend-protocol: https`
  (#200): the console serves TLS on `:9094` with the `stormconsole-serving`
  pair, and the apiserver golden ships with `stormconsole@>=golden-stormconsole-6a826c80c4c0`.
- **stormlb's identity** (#395): `storm-lb/stormlb`, ClusterRole
  `stormcos:stormlb` (`85-stormlb.yaml`): list HTTPRoutes, ReferenceGrants,
  Services, Endpoints and EndpointSlices, patch HTTPRoutes' status, nothing
  else. Its token is `/data/stormcert/stormlb.token`.
- **stormipmi's identity** (#380): `storm-ipmi/stormipmi`, ClusterRole
  `stormcos:stormipmi` (`86-stormipmi.yaml`): its four kinds and their status
  (no delete), its CRDs by name, Nodes get/patch, Events; Role
  `stormcos:stormipmi-lease` (its kube-system Lease) and
  `stormcos:stormipmi-secrets`, Secrets get/create in `metal` only, the
  namespace its hosts default to. It reads no Secret elsewhere, so not
  kube-system's bootstrap tokens (#1026). Its token is
  `/data/stormcert/stormipmi.token`.
- **RuntimeClasses** `realtime-soft` and `realtime-hard` (#1477,
  `48-runtimeclasses.yaml`, handler = name) are served by the apiserver golden;
  the isolation they promise is stormpump#295, not this repo.
- **9111, stormlb metrics** (stormlb#12, #367; 9104 until stormlb#30, which
  gave 9104 back to stormblock-csi): `/metrics`, plain HTTP, read-only, no
  token, on the node's address and loopback. stormfw's default policy still
  names 9104 for it (stormfw#20).
- **9109, stormlb's VIP API** (stormlb#16): loopback only
  (`127.0.0.1:9109` since stormlb e8dee08, golden-stormlb-2d03e5032e58; it was
  9103, sectionsystems' port, stormlb#30); stormcluster drives the cluster API
  VIP through it (its default URL = stormcluster#110).
- **stormrdp** (sno, #69): RDP on `0.0.0.0:3389`, the RD gateway on
  `0.0.0.0:8443` (TLS), admin on loopback `9101`, and its stormd on
  `0.0.0.0:9201` (stormd#32), as every service's stormd.
- **9109, stormfn** (#636, not started yet: its golden is not a service
  until the registry switch): the functions activator, plain HTTP, `/healthz`.
  It talks to the apiserver as `kube-system/stormfn` (`98-stormfn.yaml`,
  stormfn's own RBAC): its CRDs, Functions and Revisions, namespaces, and
  **get/create/patch on Secrets in every namespace** for each function's
  source token (stormfn#33). That is the broadest grant a node service holds
  after the control plane; its token is tier-0 `stormfn.token` (0600).

## Inventory: C2NR0Q2 on 11.50, 2026-09-27

Measured from stormcentral.g8.lo with a TCP connect scan of every port, then
an anonymous request to each open one: TLS handshake, `GET /`, `GET /metrics`,
and for stormd `GET /api/v1/processes` and `/api/v1/logs`.

| port | what | TLS | anonymous gets | who calls it | gap |
|---|---|---|---|---|---|
| 22 | sshd (the `sshd` boot unit in the fedora root, #521) | ssh | nothing (key only) | people, stormcentral | — |
| 6443 | apiserver | yes, node CA (`CN=<node>.cluster.local`) | `/metrics`, and on `sno` everything (anonymous is cluster-admin) | control plane, kubelet, services, sc; stormcentral's checks as `CN=stormcentral, O=stormcentral:checks` from forge's CA, bound to ClusterRole `stormcentral:checks` (99-stormcentral-checks.yaml) once `client-ca.crt` carries forge's CA: written by `stormcert-forge-trust`, which adds it only while it holds forge's current CRL, and no node fetches that CRL yet (#572); and, on forge/build nodes, as `CN=stormcentral, O=stormcentral:forge` from the node's own CA (stormcentral#1676), allowed to `create`/`get` CSRs for its renewal, and `storage-admin` on the engine (99-stormcentral-forge.yaml, stormblock#731), and in `storm-block` `get`/`update`/`patch` on the engine's revoked-client list `stormblock-revoked-clients` plus `create` on configmaps, its only namespaced grant (#1723, stormblock#773). The engine's ServiceAccount `stormblock` may only `get` that one ConfigMap (88-storage-identities.yaml): without it the read is 403 and every named forge client fails closed with 401. stormcert signs that group only by two seeded Policies: exactly CN stormcentral, no SANs, 720 h, the first via the install's bootstrap token (#1553) | #76, rustkube#90, #572 |
| 2379 | fastetcd client | **mutual TLS** from #146 (node CA; not on 11.50) | nothing without a client pair from the node CA | the apiserver (`apiserver-etcd-client`), the console (`stormconsole-etcd`), stormcluster (`stormcluster-etcd`, its client: stormcluster#26) | — |
| 2381 | fastetcd metrics (#242; not on 11.50) | **no** | `/metrics` only, read-only (WAL fsync, checkpoint, group-commit times); no client API | stormcentral's probes, the node's scraper | fastetcd serves metrics without TLS; same class as 10257/10259 |
| 2380 | fastetcd peer | **mutual TLS** since #350 (`stormcert-agent peer`: serverAuth + clientAuth, node CA, or the adopted cluster certificate and anchors after a join) | raft, on the node's address | other members (stormcluster joins with `peer_scheme = "https"`) | — |
| 9090 | storage engine | **both, while callers move** (#374): node-CA pair `stormblock.crt` in tier-0, `tls_mode = "optional"`; plain until the pair exists; forge's CA and CRL from tier-0 make CN stormcentral admin over TLS once both are there (#497, stormcert#124) | nothing (401): token, or a node-CA client certificate over TLS | over https with the node CA: PID 1's probe and engine keeper, the registry, the kubelet, stormvm, stormcert's forge-trust, boot-ok (#1546), the node scraper's `stormblock` job and check-metrics (#374, 11-26), and in the registry since 11-24 stormstorage, console, stormdrive, stormcluster, stormupdate and stormipmi. Still plain on 14.09, measured 11-26 by `caller, route`: vmimages' address-derived URL (~2.5/s, vmcloud-image-operator#103), sectionsystems (no `[engine]` in its registry config, so its default http), a poller on 127.0.0.1 reading arrays, health, slabs and volumes every ~6 s (not yet named), and kernel-optional.sh (busybox wget; needs a body on `stormpump --request`, stormpump#334) | stormblock#107 (token, done); #374: `required` once `stormblock_mgmt_plain_requests_total` stops moving past boot. Until then a plain caller's token crosses in the clear, as it always has. The URLs the engine hands out stay `http` until `required`. |
| 9089 | storage engine, boot port (#374, stormblock#524) | **no, for good**: pre-boot firmware has no TLS (owner's option A) | health, a boothost's intent, claim, command, install report; anything else 404 | stormbootx (>= v0.36.0), the initramfs | what a claim answers crosses in the clear (install-config, forge's CA and bootstrap token, host secret), and a claim takes no credential: keep the boot network to the machines it boots. The one exception to #81's rule that carries secrets. |
| 10250 | kubelet | yes, **self-signed** (`rcgen`), not the node CA | nothing (401) | apiserver, metrics | fixed (#81): the apiserver image mints `kubelet-serving` from the node CA and the kubelet serves it (`--tls-cert-file`). A first boot where the kubelet starts before the mint can still get the self-signed fallback until its next restart |
| 10257, 10259 | controller-manager, scheduler metrics and health | **yes**: node-CA serving pairs, `--tls-cert-file` (#384) | `/healthz`, `/readyz`, `/livez` open; `/metrics` only for a bearer the apiserver's TokenReview accepts and SubjectAccessReview allows (`get /metrics`) | ironprom with `kube-system/ironprom` (`system:monitoring`, 95-ironprom.yaml); stormd's liveness probe on loopback `https://…/healthz` (#78) | closed (rustkube#90, #384) |
| 9098 | stormcert cluster tier | **yes**: the node CA (`--tier0`, one CA per node: stormcert#49, #289); the certificate names the node's address (#148) | anonymous: `/healthz`, `/readyz`, trust and federation bundles; everything else needs a client certificate from the node CA or an enrolment token; `/metrics` a client certificate | nodes asking for certificates; stormcluster's join enrolments. It is also the apiserver's external CSR signer (#286): as User `stormcert:csr-signer` (`84-csr-signer.yaml`: read/watch CSRs, write approval and status, `approve`/`sign` on four signers only (SQLair's `storm.io/sqlair-serving` since #1764); and, for its NodeCertificateAuthority (#1736, stormcert#205), `create` on CRDs, `get`/`update`/`patch` on `nodecertificateauthorities.storm.io` only, and `get`/`create`/`update`/`patch` on `storm.io` `nodecertificateauthorities`) it signs `kube-apiserver-client`, `kube-apiserver-client-kubelet` and `kubelet-serving` CSRs with the node CA; the controller-manager leaves those to it. Kubelet CSRs need a Policy, which cannot be seeded yet (stormcert#129), so they wait for a person; a `kube-apiserver-client` CSR someone approved is signed for at most a day Revocation (#481, stormcert#61): the apiserver loads the node CA's CRL (`crl/root.crl`, beside forge-trust's `client.crl`, which follows it while forge's CRL is not in use), so `POST /api/v1/revocations` (stormcluster's split) is enforced and answers 201 (`apiserver-enforces = true`) | closed (stormcert#9) |
| 9082, 9085 | stormd of stormcert, kubelet (fastetcd, controller-manager and scheduler have none since #559, so 9081, 9083 and 9084 are gone) | **no** | **`/api/v1/processes`, `/api/v1/logs`**, and the unauthenticated POST start/stop/restart of every process | stormconsole, people | #371 (stormd#32 done, not turned on: a missing pair stops stormd at start, and stormcert's stormd mints it, stormd#71) |
| 9192, 9194–9196, 9199, 180, 8269 | stormd of stormdrive, stormconsole, stormvm, cadvisor, vmimages, stormlb, stormimds | **no** | the same: processes, logs, start/stop/restart | stormconsole, people | #371 |
| 9092 | stormdrive | **yes** from stormdrive 0.21 + #352: a node-CA serving pair; plain HTTP answers health only | health; everything else needs a node-CA client certificate, a bearer allowed by storage-viewer/storage-admin, or the node admin token (`allow_anonymous` stays on until the console moves, stormconsole#49) | stormconsole, ironprom (client pair), the router (verifies it), people | stormconsole#49, then drop `allow_anonymous` |
| 9106 | stormoptions | **no** | `/healthz`, `/metrics`, `/api/v1/options` (read-only) | stormconsole, people | #371 (its stormd), stormcos-options |
| 9094 | stormconsole | **no** | the whole console, including its actions (pod delete) | people | TLS: stormconsole#48; login: stormconsole#15; its per-node admin token (`console-admin.token`) is minted, the config line waits on #200 |
| 9096 | cadvisor | **yes**: TLS with the node-CA pair `cadvisor.crt`, and review auth (TokenReview with `cadvisor.token`, then a SAR for `get nodes/metrics`, `96-cadvisor.yaml`). `/healthz` stays anonymous. Its readers: the apiserver as `cadvisor-scraper`, ironprom with `ironprom.token`, the route `cadvisor.storm1.<zone>` over https (#143) | `/metrics`, `/api/...` | ironprom, the apiserver (metrics.k8s.io), stormcentral's test Job | #143 (cadvisor#27 done) |
| 9099 | vmimages | TLS, with plain HTTP for health only and, until `allowAnonymous` goes, the API too (above) | its API | stormconsole, its test container, people | #320 (registry line), vmcloud-image-operator#16 |
| 9087 | stormupdate, aggregated `update.storm.io` (#1637, stormupdate#80) | **yes**: node-CA pair `stormupdate.crt` naming `stormupdate.storm-update.svc`; nothing is served until it exists | only through the apiserver's aggregator: a node-CA client certificate with CN `front-proxy-client` (`[aggregated] allowed_names`), then the caller it names is asked of the apiserver by SubjectAccessReview (`get`/`list` `releases.update.storm.io`) | the apiserver (the APIService `v1alpha1.update.storm.io`, Service `storm-update/stormupdate` 443, `caBundle` kept by `apiservice-cabundle`) | off until stormupdate's registry config has `[aggregated]` |
| 8090 | CloudID (#1841), on forge1 only, once its manifest is applied | **no**: the EC2 metadata protocol is plain HTTP | a host's own name, public SSH keys and cloud-config, by the address it asks from; templates change only from the node itself (cloudid 27387b5) | hosts of every network, through the router's 169.254.169.254 rule | no stormfw rule names it, so it is open to all |
| 80 | stormlb router | **no** | routed hosts | anyone (ingress) | #363, stormlb#21 |
| 9962 | Cilium agent metrics | loopback only since #482 (stormcos-cilium#10) | `/metrics` | the node's scraper | — |
| 9963, 9965 | Cilium operator, Hubble metrics | **mutual TLS** since #482; pairs minted in tier-0 (#327), the Secrets wait on stormcert#89, so the listeners wait | `/metrics` | ironprom with its node-CA client pair | #327 |
| 4240 | Cilium health | **no** (no TLS in 1.20.2); limited to the node network by a stormcos nftables table (owner, stormcos-cilium#22) once stormpump#147 applies it | health | Cilium | #327 |
| 4244 | Hubble peer | **mutual TLS** since #482; waits for `hubble-server-certs`, so hubble-relay (plain to peers) has no peers until then | Hubble API | hubble-relay | #327 |
| 5100 | registry | **yes**: TLS with the node-CA pair `registry.crt` (#355). Auth is on, with nothing anonymous but `/healthz`, `/readyz` and discovery; the auth file is made once by `05-registry-auth`. The engine token is admin (the kubelet, PID 1); stormcentral's account comes from install-config (`registryAccounts[]`, stormpump#253); node certificates (`system:node:*`) may pull, which is how cluster peers pull (stormcluster#127); cluster users are checked by TokenReview. Through the apiserver's aggregator (`image.openshift.io`, #1557), `X-Remote-User`/`X-Remote-Group` are believed only from a node-CA client certificate with CN `front-proxy-client` (`SBREGISTRY_REQUESTHEADER_ALLOWED_NAMES`), and that user is checked by SubjectAccessReview | nodes, the kubelet, stormcentral, vmimages, stormupdate, minismbd, cluster peers, the apiserver (APIService `v1.image.openshift.io` → Service `storm-registry/registry`, each node's own EndpointSlice) | #355 (stormblock-registry#55, #253) |
| 9093, 9097 | stormstorage, stormipmi | — | not listening (#139) | — | stormstorage#6 when back |

stormimds (8169) answers only on the link-local address VMs use, by design.
The ironprom scraper (#64, `:9091`) is not on the node yet.

**stormd's own APIs over TLS (#371) are built and off.** `STORMD_API_TLS=1`
at build time puts the node pair and the client CAs (node CA, forge CA) into
stormcert's and the kubelet's `[api]`. It stays off because stormd exits at
start on a missing pair and the pair is minted under stormcert's stormd
(stormd#71), and because the console needs `[node_tls]` in the registry first
(the master's step). `deploy/test/stormd-tls.sh` runs a first boot with it on.

## Serving pairs dialled from off the node name every node name (#1553, #1740)

Some node-CA serving pairs are dialled from off the node: the apiserver (6443), the engine (9090), stormdrive, stormd, the registry (5100), vmimages, cadvisor (9096) and the router. Their stormcert-agent one-shot passes `--node-names`. With it, each pair names the hostname, its FQDN, every global address and what DNS calls each address (stormcert >= `ded09cf`, stormcert#218). That last part covers a two-port node's other name, such as `forge1.g16.lo`, the PTR of .203. They are found again at each renew. Without the flag, the registry's pair named only the short hostname, and `https://forge1-p2.g16.lo:5100` failed TLS. The registry also keeps `registry.storm-registry.svc`, which the aggregator verifies it by (#1557). A pair whose names change is re-issued at the next boot. The apiserver stage checks that all eight pass the flag. It also mints a pair with the image's agent, and checks that it names the build VM's hostname, its address and, where the VM has one, the address's PTR.

## SQLair's serving certificates: one operator, Service names only (#1764)

sqlair-operator files a CSR per `SqlAirInstance` with signerName
`storm.io/sqlair-serving`, for `<instance>.<namespace>.svc` and
`<instance>.<namespace>.svc.cluster.local`. stormcert signs it with the node CA,
the root every pod already trusts as its ServiceAccount `ca.crt`. That makes a
loose policy dangerous: a pod would accept any certificate from it, the
apiserver's names included. So the seeded Policy `sqlair-operator-serving`
(`deploy/stormcert/stormcert-server.toml`, stormcert#220) admits:

- **one requester**, `system:serviceaccount:kube-system:sqlair-operator`. Any
  other ServiceAccount in `kube-system`, whose group it shares, is denied;
- **two-label Service names only**, for the CN and every DNS SAN, each matched
  whole (`allow.dnsPattern`). A deeper name (`a.b.ns.svc`) or a name outside
  `.svc` is denied;
- **never** `kubernetes.default.svc` or `kubernetes.default.svc.cluster.local`
  (`allow.dnsExclude`);
- **serverAuth only**, with no IP SANs, for 720 h at most.

rustkube's controller-manager signs only the `kubernetes.io/*` names it
implements, so nothing else signs these CSRs. The signer's RBAC names the
signer (`84-csr-signer.yaml`). `deploy/test/sqlair-signer.sh` runs all of this on
a real rustkube with real ServiceAccount tokens in the apiserver stage.

## ktest's fleet issuer: `.g16.lo` nodes only (#1826)

ktest's coordinator signs its own nodes' certificates from forge1's node CA,
through stormcert's delegated route (`:9098`
`/api/v1/delegations/ktest-fleet/certificates`, stormcert#223). The node CA also
signs the apiserver, so the seeded Policy `ktest-fleet`
(`deploy/stormcert/stormcert-server.toml`) and stormcert admit only:

- **one caller**, a client certificate with exactly CN `ktest-fleet-issuer` and
  O `ktest:fleet-issuer`. An admin is refused too;
- **two shapes:** a forge client `ktest:<node>` (no O, no SAN, clientAuth), and a
  serving certificate for exactly `<node>.g16.lo` and `ktest.g8.lo` (serverAuth).
  30 days, never a CA. Never a `.g8.lo` node: that suffix would cover
  stormcentral and every host on the main LAN (owner, 2026-12);
- **revoking what it issued**, and nothing else. A revoked name is retired until
  an admin releases it.

`<node>` is any single label, so the issuer can also name forge1's own hosts
(`forge1.g16.lo`). Its key is as sensitive as that.

`ktest-fleet-issuer-bootstrap` lets a stormcert admin file the issuer's pair for
30 days. It is scoped to that one CN, because a matching policy's deny wins and it
would otherwise refuse every other client pair an admin files.

Every node carries both policies. They do nothing on a node whose CA has signed no
issuer pair, which is every node but forge1. `deploy/test/ktest-fleet-policy.sh`
runs all of this on the image's stormcert. Making the pair: [FORGE.md](FORGE.md).

## SSH host keys: each node its own (#1485)

No golden carries an ssh host key; fedora-base removes whatever its packages make. On its first start, the `sshd` unit (`deploy/node/sshd-unit.sh`) makes the node's ed25519, ecdsa and rsa (3072) keys in control-data at `/srv/ssh-host` (0700, private keys 0600) and hands them to sshd with `-h`. They are kept across reboots, updates and keep-data reinstalls; a fresh install makes new ones. With no control-data volume they are made in `/run`, last that boot only, and the unit says so. Before this change every node presented the same keys from the fedora golden, so the first release with this change shows each node's new key once (a `known_hosts` mismatch for clients that pinned the old one; stormcentral's own ssh does not pin). `deploy/test/sshd-hostkeys.sh` tests it.

**#1739: the key that stayed.** forge1 still had `/etc/ssh/ssh_host_ed25519_key`, the build VM's (`root@sc-build-4b8dbb0a43`), after #1485. sshd no longer served it, but the private key was on every node installed from that image. The cause was fedora-base, which is built once and reused. The newest one, `golden-fedora-base-247cb4fee033` (stormcos `2cfc6618a987`, 2026-11-16), predates #1485's removal, and every `fedora` golden is a clone of it. #1485's check looked only at the `fedora` of a stage test, which builds its own fresh fedora-base. Three changes close it:
- The `fedora` recipe removes any host key its base carries, and says so.
- `build-goldens.sh`'s `seal` refuses any golden that still has one. It exits, so a caller under `||` cannot go on (`deploy/test/seal-hostkeys.sh`).
- The stage test checks every staged golden.

On the node, the `sshd` unit removes any `/etc/ssh/ssh_host_*` at every start and names each one by fingerprint. If the root will not let a key go, it says so as a WARNING. A client that pinned the old shared key should drop it, since that key was the same on every node.

## The node host firewall (stormfw, #558, #877)

The policy is a `HostFirewallPolicy`. stormfw renders it into the network backend's cluster-wide policy, and a boot-time eBPF program holds it until the backend enforces. The apiserver image ships the CRD, the default policy and stormfw's identity. The default policy is in **audit**: it guards engine 9090, registry 5100, cilium-health 4240 and envoy 9964 to nodes, metrics 9096/9104 to the cluster, and VM migration 49152–49215 to nodes, and it counts what enforce would drop without dropping anything. sshd 22 stays unguarded until a site names its admin network in the policy. During audit, Cilium nodes run no host firewall (owner, 2026-11-10, #877 (B)): Cilium's audit mode is cluster-wide and would stop every pod NetworkPolicy, so Cilium gets `enable-host-firewall` only in the release that moves the default policy to enforce. The evidence for enforce comes from flowsdn's per-policy counters (flowsdn#402) and stormfw's boot-window counters, on both flavours. stormfw runs on every node as boot.d `58-stormfw`, a host task from its own image (`/p/stormfw`), started before the network backend (#877).

**The management and admin networks (#1663, stormfw#14).** On 14.08 every would-be drop on pvetest1/3 came from stormcentral, at 192.168.8.170: the engine 9090, the registry 5100 and the metrics 9096/9104. The node knew no management network, so all of it counted as outside, and enforce would cut stormcentral off. A site names them in install-config as `firewall.mgmtCidrs` and `firewall.adminCidrs`, lists of IPv4 CIDRs. stormpump applies them as `STORMFW_MGMT_CIDR` / `STORMFW_ADMIN_CIDR` in `/state/config/env.d/stormfw`; an operator may also write that file. `deploy/node/stormfw.sh` passes the valid entries to `stormfw run`. A bare address is taken as `/32`. Anything else is said on the unit's log and left out, because stormfw refuses a value it cannot parse and the node would have no firewall. The start line names both networks. The management network may reach only 9090, 5100, 9096 and 9104. The admin network is sshd's source; without one, sshd stays unguarded, so no site is locked out. The default stays in audit until the counters read audit=0 on pve with these set.

## SCTP loads on first use (#1512)

The modules image carries `sctp.ko` (from Fedora's signed `kernel-modules-extra`), and nothing blacklists it. That differs from Fedora's default and matches upstream Kubernetes, where SCTP Services are GA (flowsdn#457). The kernel loads SCTP the first time anything opens an SCTP socket, any pod included; a node that nothing asks never loads it. The exposure is a protocol stack with its own CVE history, loadable by any pod. To refuse it, put `blacklist sctp` back in the stormpump image's `etc/modprobe.d/stormcos.conf` (the master's B on #1512; A, loading it only where an SCTP Service exists, would need stormpump and flowsdn work).

## What an attacker on the node's network gets today

- **The datastore,** on a release older than #146: fastetcd on `:2379`,
  plaintext and unauthenticated, every Secret and ServiceAccount token
  readable and writable. Since #146 the client port needs a node-CA client
  pair; the peer port `:2380` is mutual TLS too since #350.
- **Every process:** each stormd API stops, starts and restarts its processes,
  the apiserver's included, and serves their logs (#371).
- **Cluster-admin:** on `sno` (every release today, as stormcentral stages
  `PROFILE=sno`), the apiserver treats anonymous requests as cluster-admin (#76).
- **The console,** with its actions.

These four are the priority; the others are read-only exposure.
