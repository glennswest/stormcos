# Manifests for bringing a node up

Applied with `oc apply -f` against a node's apiserver. In the repo rather than
written by hand each time, because a test you retype is a test that quietly
changes between runs.

| file | what it proves |
|---|---|
| `pod-hello.json` | a pod runs at all: scheduled, image resolved from a golden, spawned through stormpump's ring |
| `pod-shared-netns.json` | its containers **share** a network namespace — one listens on `127.0.0.1:8080` and the other connects to it, which only works if they are in the same netns rather than two that merely match |

`pod-shared-netns.json` is written so the answer is visible in `oc get pod`
rather than only in a log. The client exits 7 when the connection fails, and
`restartPolicy: Never` keeps that visible instead of restarting it away — so
**Running** means shared and **Failed** means not. Both containers merely being
up proves nothing: a refused connection leaves the shell running too, which is
what the first version of this test could not tell apart.

| file | what it proves |
|---|---|
| `sqlite-three-namespaces.json` | a database and a client as two tiers of one pod, a data volume on the database only, and **three namespaces of the same pod not cross-pollinating** |

The sqlite test is two-tier on purpose, because that is what a pod is for.

The `db` container runs `busybox httpd` with a CGI script that shells out to
`sqlite3` — a REST server in an image that is 4 MB of tools plus one static
binary. **It alone mounts the data volume.** The `client` container has no
volume at all and reaches the database at `http://127.0.0.1:8080`, which works
only because the two share a network namespace. That is the property under
test: not "two processes opened the same file", but "a client talked to a
database over localhost".

Each of the three namespaces runs the *identical* pod from the *same* golden —
same pod name, same container names — and writes a value unique to itself
(`one-only`, `two-only`, `three-only`). The client then reads the whole table
back and requires it to contain **exactly** its own value. Anything else means
the three shared storage, and it exits 9 and the pod goes `Failed` rather than
looking fine.

Both containers write to stdout, which lands in
`/var/log/pods/<ns>_sqlite-app_<uid>/<container>/0.log`.

**The PVC is a stormblock volume.** It is declared with
`storageClassName: stormblock`, the cluster's default class, which the kubelet
provisions itself (since 11.36): a CoW clone of a sealed blank on the node's
engine, attached over ublk. There is no CSI driver on the node, by design. See
`docs/STORAGE.md` and `docs/CLUSTER.md`.

`busybox` needs no registry: it ships as a golden, so the image resolves to a
mounted filesystem on the node.

## Scripts

| file | what it proves |
|---|---|
| `check-sc-login.sh` | the fedora login's `/etc/profile.d/sc.sh` (#60), extracted from `build-goldens.sh`: no config without a token, a malformed token refused, context `node` written 0600 when the token exists, and an existing config never rewritten. Runs anywhere: `sc-build deploy/test/check-sc-login.sh` |
| `stage-build.sh` | goldens build the way stormcentral stages them (it plays the platform's `@@NEED` mounts in its own user namespace, no root), then each staged golden is checked: units, mounts, start lines, certificate mints, manifests, build-manifest rows. `ONLY=`, `PROFILE=sno\|storage\|bastion`, `EDITION=cilium\|flowsdn`, `KERNEL=` choose what (#58, #184) |
| `service-configs.sh` | stormconsole's and stormstorage's configs name the engine token in the table each one reads (#94) |
| `check-metrics.sh` | every metrics endpoint a node should serve answers with Prometheus samples; gaps name their issue (#64, docs/METRICS.md). A report on a node: run it with `SC_BUILD_NO_ISSUE=1` (#281) |
| `ironprom-node.sh` | ironprom accepts the node's scrape config, and (with `NODE`) the jobs that serve today are up through it (#64) |
| `boot-ok.sh` | `deploy/node/boot-ok.sh` marks the booted pallet successful after the health gate, against a stand-in engine; six cases (#130) |
| `timesync.sh` | `deploy/node/timesync.sh` against a stub busybox: the build-date floor, the DHCP-then-fixed servers, the RTC written back on each ntpd hook (#213) |
| `user-words.sh` | the user-facing docs (README overview, CLUSTER, storage-story, INSTALL-CONFIG, NETWORK-TYPE, presentation) say image/container, never golden/CoW outside code spans (#253) |
| `storage-rbac.sh` | the `storage-admin` / `storage-viewer` ClusterRoles: admin owns `storage.storm.io`, viewer reads it, neither aggregates, no other role in the release writes it except a named node controller over its own kinds, with no delete (#250, #293) |
| `leader-replicas.py` | a Deployment that elects a leader has one replica until rustkube-node#320, and the snapshot-controller's lease outlasts a slow write (#1687) |
| `cert-plane.sh` | the certificate plane's config in the stormpump root is the apiserver image's, and the kube-* pods are the same from this recipe's images and from rustkube's own (#1665); stage-build.sh runs it on the staged images |
| `cni-dhcp-lease.sh` | a pod on network-operator's `dhcp` VLAN gets, renews and releases a lease through the node's dhcp daemon, as root in a KVM guest; without the daemon it fails as #913 says |
| `stormpump-bin.sh` | the stormpump root from a mounted `stormpump-bin` golden and from stormpump's own recipe are the same root, bad trees are refused, and the root boots in KVM as PID 1 (#1667) |
| `volume-owners.sh` | every service's volumes name it and its project as owner, a missing or wrong owner is refused, and a new component gets one (#1455) |
| `coredns-probes.sh` | CoreDNS's probes (#377), run by stage-build.sh on a staged coredns golden when SC_TOOLS gives a real apiserver: the shipped Corefile off privileged ports; /health 200 and /ready 503 with no apiserver, both 200 once synced and DNS answering, /health 200 across a reload. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build 'ONLY="coredns rustkube-apiserver" deploy/test/stage-build.sh'` |
| `node-cpu.sh` | what uses a node's CPU, from off the node: `NODE=<ip>` (#1834). Exit 1 over 90% for 30 min or with a deleted pod's process still busy |
| `node-cpu-view.sh` | `node-cpu.sh` and check-metrics.sh's CPU lines against a stand-in scraper: pvetest1's case, a healthy node, no answer |
| `check-metrics-nic.sh` | check-metrics.sh's NIC MTU line against a stand-in cadvisor (#637): 9000 ok, 1500 MISSING under `EXPECT_MTU=9000`, no `machine_nic_mtu_bytes` MISSING [cadvisor#29]. `sc-build deploy/test/check-metrics-nic.sh` |
| `stormfw-rbac.sh` | stormfw's CRD, default policy and role on a real rustkube (#877): the default policy reads back whole through the CRD; stormfw's token lists policies, reads the backend CRD, creates, replaces and deletes the Cilium policy, patches status; spec writes, secrets and other ConfigMaps 403. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormfw-rbac.sh` |
| `stormipmi-rbac.sh` | stormipmi's identity on a real rustkube (#380): its token works its BareMetalHosts, BMCDiscoveries, MachineBoots, NodeThermals and their status, patches its own CRDs and Nodes, writes Events and renews its kube-system Lease; it creates and reads a BMC Secret in `metal`. It may not delete, list Secrets, or read one outside `metal` (kube-system's bootstrap token 403, #1026). `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormipmi-rbac.sh` |
| `builder-rbac.sh` | The builder role's project on a real rustkube (#1029): group `stormcentral:builds` makes build VMs, claims, secrets and config maps in `storm-build` and reads Nodes, and nothing else. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/builder-rbac.sh` |
| `cadvisor-rbac.sh` | cadvisor's review identities on a real rustkube (#143): cadvisor's token makes TokenReviews and SubjectAccessReviews and nothing else; ironprom and the apiserver's scraper get `nodes/metrics`, an unbound ServiceAccount does not. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/cadvisor-rbac.sh` |
| `console-users-rbac.sh` | The console's identity and sign-in path on a real rustkube (#802): as `kube-system/stormconsole` it seeds and replaces `storm-users/admin-password`, reads `admin` and mints its token; admin (cluster-admin) makes a `storage-admin` user, who signs in too. The console's own token may not read other Secrets, mint kube-system tokens, make or delete users, or bind roles. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/console-users-rbac.sh` |
| `migrationpolicy-crd.sh` | KubeVirt's MigrationPolicy on a real rustkube (#1038): the post-copy policy kept whole, a mistyped field refused, an unknown field kept, a MigrationPolicyList; the kubelet's identity lists them. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/migrationpolicy-crd.sh` |
| `storage-classes.sh` | The default classes on a real rustkube (#1032): `stormblock` allows expansion (a bound claim grows, does not shrink; a class without the flag refuses the same grow), and `stormblock` is the default VolumeSnapshotClass for `stormblock.storm.io`. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/storage-classes.sh` |
| `stormdrive-crds.sh` | stormdrive's CRDs and role on a real rustkube (#683, #1005): `storage.storm.io/v1` serves drives, driveoperations, drivepolicies and shelves; stormdrive creates a Shelf and patches its bays, keeps a Drive's `status.pages` and `status.link`; a DriveOperation with `op: details` is accepted and an unknown op refused; stormdrive may not create one. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormdrive-crds.sh` |
| `stormoptions-rbac.sh` | stormoptions' role on a real rustkube (#638): get, create and patch on every kind a catalog entry may apply (claims included), stormgit's objects made as stormoptions, a claim's delete refused. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormoptions-rbac.sh` |
| `stormraid-crds.sh` | stormraid's CRDs and roles on a real rustkube (#856): a RaidSet's `spec.scrubRequest`, `spec.pi` and `status.lastScrub` and a RaidBench's results survive pruning; only storage-admin makes or deletes a RaidBench, the controller reads it and writes its status. `SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormraid-crds.sh` |
| `slab-fits.sh` | every data golden image.toml puts in `[data_slab]` fits its size: the slab reserves a blank's full size in slots (#122) |
| `log-volumes.sh` | the log volumes' sizes and grow policies, the bad specs refused, and a nearly full 64 MiB ext4 grown to 1 GiB while mounted (#1842) |
| `stormd-log-limits.sh` | run by the apiserver stage: the golden's stormd keeps 3 finished runs under each config's own limits (#1842) |
| `cmdline-fits.sh` | the kernel command line, as compose writes it for each edition, fits in 2047 bytes; each data/logs mount is one a manifest registers; the stormpump root links pallets/data/logs to p/d/l (#236) |
| `engine-token.sh` | every release script sends the engine's bearer token, against a stand-in engine that requires it (#89) |
| `named-client-policies.sh` | the apiserver golden's `stormcert` with its seeded `[[policy]]` entries (#1709, #1712, stormcert#188), run by stage-build.sh: stormcentral renews its own pair beside the named-client policy; `forge-client:<name>` issues with several scope O, no SAN, chained; a wider O, a SAN, 721h and a bad name are refused; stormcentral lists and revokes only that policy's certificates (its own pair, revocations, policies, signers, a release: 403 or nothing revoked), the serial lands in root's CRL and the name is retired |
| `ktest-fleet-policy.sh` | the apiserver golden's `stormcert` with every seeded policy but SQLair's (#1826, stormcert#223), run by stage-build.sh: an admin gets the issuer's pair for 30 days and a wider one is refused, other admin requests untouched; the issuer signs `ktest:<node>` and `<node>.g16.lo` pairs, chained, and renews; `.g8.lo` names, another namespace, `seal`, an O or another node's CSR are 400; anyone else is 403; it revokes only its own, in root's CRL, the name retired. Shares `stormcert-policies.lib.sh` with `named-client-policies.sh` |
| `mint-guard.sh` | the apiserver golden's `stormcert-agent` under `STORMCERT_MINT_GUARD` (#1711, stormcert#190), run by stage-build.sh: a local-only boot with an empty tier-0 is refused with nothing created; install boots and a diskless machine's claimed boot (local-disk `none`) mint; forge1's fallback (diskless, own data half `failed`, stormcert#197) is refused; an upgrade (an install that adopted the data half, stormcert#196) is refused on an empty tier-0; a local or upgrade boot with tier-0 present keeps the node CA and SA key. The CA escrow (#1726, stormcert#205), set up as the unit sets it: an install writes escrow.json with no key in the clear; tier-0 erased, then a local boot gives `CA restored from escrow` with the same CA, CA key and SA key; escrow gone too gives the refusal. `deploy/test/mint-guard.sh <stormcert-agent>` |
| `esp-fat.sh` | the release ESP's FAT type matches its cluster count (64 MiB → FAT16 at 4K sectors) and a mismatch is refused (#188) |
| `kernel-move.sh` | `compose-release.py` refuses a kernel change from the previous release unless `--kernel` names it (#56) |
| `pallet-label.sh` | a kernel pallet is labelled with the kernel it packs, and a disagreeing spec label is refused (#57) |
| `build-farm.sh` | `deploy/build-farm/buildvm.sh`'s objects, offline (#144) |
| `check-security.sh` | from off the node (`NODE=`): every listener is TLS and nothing but health answers anonymously; exits 1 on a gap (#81, docs/SECURITY.md) |
| `storage-tolerations.sh` | every Deployment, DaemonSet and StatefulSet in `deploy/manifests/` tolerates the storage taint `node-role.kubernetes.io/storage:NoSchedule`; known exceptions name their issue (#316) |
| `locked-builds.sh` | every `cargo build` in `build-goldens.sh` is `--locked` (#181) |
| `only-guards.sh` | every golden built inside `build-goldens.sh`'s control-plane block is named in its `wanted_any` guard, so `ONLY=<that golden>` alone stages it (#216) |
| `ublk-orphans.sh` | `deploy/ublk-orphans.sh` against a fake `/sys` and `/proc`: a ublk device no process holds is named with its `ublk del` command; a served one is not (#125) |
| `image-pins.sh` | every line of `deploy/pinned-images.txt` is a digest with its upstream record: `upstream=`, `commit=`, `built-by=`, `notes=` (#447) |
| `upstream-watch.sh` | a report: is a traced member (cloud-hypervisor, the cilium images, busybox, qemu) behind its upstream's newest release; exit 1 names each one (#447). Run with `SC_BUILD_NO_ISSUE=1` |
| `check-boot-starts.py` | every `start` line in stormpump's boot.d names goldens the profile's image spec mounts; run by `stage-build.sh` on the staged stormpump (#77) |

## A reinstall keeps the node's identity (#44)

`identity-survives.sh record <node> <state.json>` before installing a release
over a node the ordinary way (not a wipe), and `compare <node> <state.json>`
after. It uses the node's APIs only and checks four things: the node CA's
sha256 fingerprint (`kube-root-ca.crt`); a ServiceAccount token minted before
still passing TokenReview (the signing key; tokens last 24 h); a hand-written
ConfigMap in fastetcd's data volume; and the engine reporting a `system` and a
`data` slab (with `STORMBLOCK_API_TOKEN`). It prints the fingerprints to paste
into the issue. `identity-survives-test.sh` checks the script against a
stand-in apiserver: a kept identity passes; a re-minted CA, a new signing key,
a lost control and one slab each fail.

## A large fastetcd database survives a reboot (#523)

`fastetcd-large-db.sh fill <node> [MB]` gives a node a large fastetcd store
before a reboot (default 320 MiB in use): random ~900 KiB ConfigMaps in
namespace `fastetcd-large-523` through the node's apiserver, until fastetcd's
own `etcd_mvcc_db_total_size_in_use_in_bytes` on `:2381/metrics` reaches it.
They are live keys, so no defrag reclaims them. `size` prints the store's
numbers, and `clean` deletes the namespace. After the reboot, pass if the boot
shows one `fastetcd starting`, its `startup: listening` phases, startup-probe
failures well under 600, and no kill. On pve that is an install step
(stormcentral#1169), because the VMs exist only during an install.
`fastetcd-large-db-test.sh` checks the script against a stand-in.
