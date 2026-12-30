# Changelog

## [Unreleased]

### 2026-12-30
- **test:** `deploy/test/node-cpu.sh` says from off a node what uses its CPU (#1834): the node's total, each pod and service, leftovers of deleted pods, and refused API calls that loop. `check-metrics.sh` reports node CPU, unnamed node services and a missing CPU alert.
- **feat:** a service's volumes are born claimed (#1455, stormblock#670): each service's own clone, `-data`, `-logs`, `-backup`, `-state` and `-escrow` in `image.toml` names its service and project as `owner`, so the Volumes view no longer reads `unclaimed` for them. Shared goldens and pinned images name none. `check-image-spec.py` rule 9 derives each owner from `projects.toml`, so a new service cannot be missed.

### 2026-12-29
- **fix:** the CNI dhcp daemon's pod is in `storm-node` (#913, #1020). It was mapped to `storm-cni-dhcp`, a project no release creates. Every stormpump stage now runs `projects.sh`, which catches it.
- **feat:** the kubelet's mirror-namespace map is the stormpump root's (#1666): `/usr/share/stormcos/kubelet/mirror-namespaces.json`, bound read-only at `/etc/kubernetes`. rustkube-node's image can then be built in its own repo without it (rustkube-node#480).
- **build:** the stormpump root takes PID 1 and stormport from the `stormpump-bin` golden (#1667, stormpump#330) instead of compiling them. Where it is not mounted yet, stormpump's own recipe makes the same tree, so there is one recipe. Its key is their content, so a stormpump commit that changes neither program is not a new root.
  - Both are now static musl on x86_64 too (they were glibc). The root carries no libc, loader or library.
- **test:** `stormpump-bin.sh`: bad trees refused, the same root both ways, and that root booted in KVM as PID 1 (#1667).
- **test:** `cni-dhcp-lease.sh` gives a pod on a `dhcp` VLAN a real lease through the node's dhcp daemon, in a KVM guest: lease, renewal, release, and a restart of the daemon (#913).
- **docs:** SPEED.md has the SMR machines after stormblock#723 (#942): the Dell's flow-over is three times as fast, its install is not shorter, and it loses 90 s of every boot before the kernel (stormcentral#2609).
- **test:** `scripts/check-registry-names.sh` checks that a node's registry verifies on `:5100` under each of its DNS names against the node's CA (#1740).
- **fix:** the snapshot-controller runs one replica with a longer lease (#1687). Two on one node both led under the node's name (rustkube-node#320) and ended each other: on the Dell each exited every one to three minutes, on installs that passed. The crash loop that failed 14.09 and 14.13 was stormblock#760 on top: the restart could not clone the image (fixed in the engine since 14.16).
- **feat:** the certificate plane's config is the stormpump root's (#1665 step 2). boot.d's `stormcert` runs `stormcert.toml` and `stormcert-server.toml` from `/usr/share/stormcos/stormcert`, bound read-only over the apiserver image's `/etc/stormd`. A new mint now rebuilds the root, not only the apiserver. The source moved out of `build-goldens.sh` into `deploy/stormcert/`; the apiserver image's own copy is unchanged, byte for byte.
- **feat:** the stormpump stage makes the kube-apiserver, controller-manager and scheduler pods from `$STAGE_IN/rustkube-*` when they are mounted (#1665 step 4, stormcentral#1859), from this recipe's images or rustkube's own, with the profile's flags (anonymous admin on sno, cadvisor over TLS) put on here.
- **fix:** stormcert's logs no longer fill their volume (#1842). forge1's `/var/log/stormd` was full, and stormcert lost its log lines for hours.
  - `stormcert.toml` had no log limits: it is made from `config.toml` before they were added. Every stormd config in an image now has them, and keeps the last 3 finished runs per process (was 5).
  - `rustkube-apiserver-logs` (stormcert's too) and `rustkube-node-logs` are 1 GiB. Every other `-logs` volume stays 64 MiB, with a policy to grow to 1 GiB in place.
  - The kubelet's cap on one service's logs is 768 MiB (was 40), and never over 75 % of the volume.
  - A blank image's digest carries its size. Every blank had the same one, so stormcentral called the 1 GiB volumes unchanged and kept the 64 MiB images (stormcentral#2596).
- **feat:** every service's data volume grows itself as it fills (#1049): 64 MiB to 4 GiB in 1 GiB steps, `ironprom-data` to 32 GiB, `registry-data` to 1 TiB. The engine does it at 80 % used and grows the mounted ext4 too, which needs stormblock#883; the stormpump golden requires an engine with it. `check-image-spec.py` refuses a service data volume with no policy.
- **check:** `check-image-spec.py` rule 8 refuses a broken grow policy, or a log volume with none.
- **feat:** ktest's fleet issuer (#1826, stormcert#223, ktest#48). The apiserver golden's `stormcert-server.toml` seeds `ktest-fleet` (nodes under `.g16.lo` only, 30 days, issue and revoke) and `ktest-fleet-issuer-bootstrap` (an admin files the issuer's own pair). Making that pair on forge1 is an admin's step (FORGE.md).
- **test:** `deploy/test/ktest-fleet-policy.sh` runs both on the golden's stormcert; the stage pins their exact scope. `named-client-policies.sh` now runs beside them (`stormcert-policies.lib.sh`).
- **docs:** ADMIN-LOGIN.md: sign-in is on nodes since 14.06; what is left is the `admin` password on test installs (stormcentral#1222) and stormdrive's `admin_gate` (#802).
- **docs:** FORGE.md and BOOT.md: forge1 is the forge and the old VM is gone; what is left of #187, and what a release must carry before forge1 takes it (stormblock#880, registry 0.102.0).

### 2026-12-20
- **fix:** RBAC for stormblock's revoked-client list, `storm-block/stormblock-revoked-clients` (#1723, stormblock#773). forge1's engine reported `HTTP 403 ... not allowed to get configmaps`, so every named forge client failed closed with 401.
  - The engine's ServiceAccount `stormblock` (storm-block and kube-system) may `get` that one ConfigMap (88-storage-identities.yaml, as stormblock `b648b2bb`). A missing list reads as 404, which the engine takes as empty.
  - stormcentral's forge identity (`O=stormcentral:forge`) may `get`, `update` and `patch` it, and `create` configmaps in storm-block (its first revoke makes the list; `create` cannot be limited by name). It gets no list, watch or delete (99-stormcentral-forge.yaml).
- **test:** `deploy/test/revoked-clients-rbac.sh` runs both grants and their limits on a real rustkube. The apiserver stage pins both Roles' exact scope.

### 2026-12-19
- **feat:** stormcert signs SQLair's serving CSRs (#1764, sqlair-operator#2, stormcert#220).
  - The apiserver golden's `stormcert-server.toml` maps `storm.io/sqlair-serving` to the node CA (`root`), the CA every pod trusts as its ServiceAccount `ca.crt`.
  - It seeds Policy `sqlair-operator-serving`: only `kube-system/sqlair-operator`; only `<name>.<ns>.svc[.cluster.local]` in the CN and SANs; never `kubernetes.default.svc*`; serverAuth; 720 h at most.
  - `84-csr-signer.yaml` lets `stormcert:csr-signer` approve and sign that signer.
  - Needs stormcert >= `1ee0126`. An older one stops on the policy's unknown keys, which the stage would catch.
- **test:** `deploy/test/sqlair-signer.sh` runs on a real rustkube, with the golden's stormcert, agent, config and RBAC, and real ServiceAccount tokens. The operator's CSR is signed, chained to the node CA. Another ServiceAccount, the apiserver's names, a deeper name, a name outside `.svc`, and clientAuth are each denied. The apiserver stage runs it when a fastetcd is at hand. `named-client-policies.sh` now skips the SQLair policy, which it cannot test.
- **feat:** `cni-bin` is marked disposable on the kernel command line, as `rd.stormblock.derived=cni-bin` (#1766, stormcos's half of stormblock#241). With a stormblock initramfs that has #241, the node checks the `cni-bin` clone against its sealed golden before any export and reseeds it if it differs. Each repair is logged and counted in `/api/v1/health` as `derived_reseeds`. An older initramfs ignores the word. The network agents copy their plugins in again at every start, so a reboot of a node on its own disk, after an agent ran, counts one reseed for `cni-bin`; for that volume the count is not a corruption alarm. The line grows by 30 bytes.
- **check:** `check-image-spec.py` rule 7 refuses a disposable volume whose writes matter: a `[data_slab]` volume, a blank, state, `-data` or log volume. It also refuses one that some boot would not find (no golden makes it, or only one edition has it), and a repeated name or word. `deploy/test/derived-volumes.sh` covers each case and both editions' composed lines.
- **fix:** The registry's `:5100` serving pair now passes `--node-names` (#1740, stormcert#218). It used to name only the short hostname, so `https://forge1-p2.g16.lo:5100` failed TLS. It now names the node's FQDN, every global address and, with stormcert >= `ded09cf`, what DNS calls each address, so a two-port node's other name (`forge1.g16.lo`) verifies too. It keeps `registry.storm-registry.svc`. vmimages', cadvisor's and the router's pairs, also dialled from off the node, get the flag too. Each pair is re-issued at the next boot because its names change.
- **test:** The apiserver stage asserts `--node-names` on all eight pairs dialled from off the node. It now also checks that a pair minted with the image's agent names the build VM address's PTR, where the VM has one (#1740).

### 2026-12-18
- **security:** Build-VM ssh host keys no longer reach nodes (#1739). forge1 still had the build VM's `/etc/ssh/ssh_host_ed25519_key` after #1485. Every `fedora` golden clones a fedora-base built before #1485 removed host keys (`golden-fedora-base-247cb4fee033`, stormcos 2cfc6618a987), so that one private key was on every node.
  - The `fedora` recipe now removes any host key its base carries.
  - `seal` refuses any golden that still has one. It exits rather than returns, so a caller under `||` cannot go on.
  - The `sshd` unit removes any `/etc/ssh/ssh_host_*` at every start and names each by fingerprint. A read-only root is reported as a WARNING.
- **test:** `sshd-hostkeys.sh` gains image keys in `/etc/ssh`: they must be removed, named, never handed to sshd, and the node's own keys kept. It also covers the read-only case. A new `seal-hostkeys.sh` runs `build-goldens.sh`'s own `seal()`: a golden with keys must stop the build even under `||`, and a clean one must be sealed. The stage test now checks every staged golden for host keys, not only `fedora` (#1739).
- **feat:** The CNI `dhcp` IPAM daemon now runs on every node (#913, network-operator#32). It is boot.d `64-cni-dhcp`, a host task that runs `/opt/cni/bin/dhcp daemon` from the cni-bin volume (containernetworking/plugins v1.9.1, already shipped) on `/run/cni/dhcp.sock`. A NetworkAttachmentDefinition with `"ipam": {"type": "dhcp"}`, which is what network-operator's `dhcp` VLANs render, no longer leaves its pod waiting on `dial unix /run/cni/dhcp.sock`. It is a host task, not a container. It needs the host's `/run`, where the kubelet's plugins dial the socket. It also needs the host's PIDs, because a pod's netns is `/proc/<pid>/ns/net`, and root. It waits, saying so once, until cni-bin's `dhcp` is there. On a restart it removes the socket a killed daemon left behind.
- **test:** `deploy/test/cni-dhcp.sh` runs the shipped script with the image's busybox and the pinned, sha256-checked `dhcp`. With no `dhcp` it waits, says so once, and stays up. Once `dhcp` appears, the daemon's RPC endpoint answers on the socket. After a `kill -9`, a restart serves again; without the stale-socket removal it fails with `address already in use`. The stormpump stage runs it and checks that `64-cni-dhcp` is an untiered plain host task.

### 2026-12-16
- **fix:** `84-csr-signer.yaml` gives `User stormcert:csr-signer` what stormcert's NodeCertificateAuthority publisher needs (#1736, stormcert#205). That is `create` on CRDs, and `get`, `update` and `patch` on `nodecertificateauthorities.storm.io` alone. On `storm.io` `nodecertificateauthorities` (and `/status`) it gets `get`, `create`, `update` and `patch`. On 14.17 the server got 403 on every try, so the CRD was never registered and `oc get nodeca` was empty on every node. The escrow itself was working. The stage now fails without these rights (`forge-signer-check.py --nodeca`). It also checks that CRD `get`/`update` is limited to that one name, and that the role cannot delete, escalate or bind. `deploy/test/nodeca-rbac.sh` runs stormcert's own sequence on a real rustkube as `User stormcert:csr-signer`, using its client certificate. It GETs the CRD (404, not 403), POSTs it, then PUTs it. It then POSTs, GETs and PUTs the node's object. Reading or updating another CRD, deleting either object, and listing CRDs are all refused.

### 2026-12-05
- **test:** The stormblock stage now requires an engine that keeps the install's syslog collector (stormblock#804). C2NR0Q2 forwarded nothing after its first local reboot: nothing claimed, no install-config, no `stormpump.syslog=`, so logcast and stormpump sent only to the multicast group. pve nodes are claimed every boot (#1729).
- **feat:** The CA escrow (#1726, stormcert#205). A new 16M `stormcert-escrow` volume in the data half keeps an install's copy, never `stormcert-data`. It is an optional mount at `/d/stormcert-escrow`, bound only into the `stormcert` container. That unit sets `STORMCERT_ESCROW=/data/stormcert-escrow` for every tier-0 one-shot and for the server's `--escrow` (`/metrics`). Without a TPM it sets `STORMCERT_ESCROW_KEY=/system-data/stormcert/escrow.key`, off both volumes. When tier-0 is erased or damaged, it comes back as the same CA (`CA restored from escrow`). With no usable copy the mint guard refuses as before. On a system pair the escrow is mirrored like every data volume. Keeping it on a different drive on other multi-drive nodes is stormblock#803.
- **test:** `mint-guard.sh` gains the restore cases, run on the shipped agent. An install writes the escrow with no key in the clear. Erasing tier-0 then gives a local boot `CA restored from escrow` with the same CA, CA key and SA key, and the old serving pair still verifies. With the escrow gone too, the boot is refused and nothing is made. The stage now fails when the escrow is named anywhere in stormpump outside the mount list and the stormcert unit, when more than one unit binds it, when a line naming it erases, wipes or formats, or when the engine golden names it at all (the erase word lays `stormcert-data` only). The server must take `--escrow` (#1726).
- **security:** Removed #1710's `stormcos:credential-seal` grant, which gave `O=stormcentral:scope:seal` `destroy` on volumes. The `sc-cred-*` scheme it served is retired: stormcentral files only `CN=forge-client:<name>` since stormcentral#2054, and a seal is the engine's `seal` review on `forge-clients` (#1709). The stage checks and the real-apiserver test now refuse any binding of `stormcentral:scope:seal` or `stormcentral:credential`, and check that a seal-scope `sc-cred` certificate is denied (#1710).

### 2026-12-04
- **change:** Releases no longer carry `irondirectory` or `dirop`, the optional AD add-on (owner, 2026-12-04). Its image is made from fastetcd's and does not rebuild (irondirectory#90). Every wave since 12-01 was refused for it (irondirectory#92), which held fastetcd at the 886314 pair. The member, `[[slab.golden]]` and carried lines are gone from `image.toml`. The stage check now refuses them in the spec and in stormpump's `/etc/stormblock/carried`. The stage steps stay so irondirectory can rebuild after StormKernel. stormoptions' catalog entry is stormcos-options#37 (#1724).

### 2026-12-03 (later)
- **fix:** The stormupdate unit binds PID 1's `/run/stormpump` read-only (`sturun`), ahead of its read-write `health.d` and `requests` binds. stormupdate's golden gate can then prove a component with no stormd of its own (the registry's direct `10-registry` spec) back from `assets.json` and `health.json` after a `requests/restart`. Stage check added (#1719, stormupdate#85).

### 2026-12-03
- **test:** `mint-guard.sh` adds forge1's own 12-03 path: a boot from the appliance while the machine's own data half is `failed` (stormblock's `local-disk.json`) is refused on an empty tier-0. A diskless machine (`none`) still mints. Each record now sits in its own directory, with its report beside it as on a node (#1711, stormcert#197).
- **fix:** A stormcert that does not compile now stops the rustkube-apiserver stage. The build was `( cargo build ) && for … cp`, which `set -e` does not cover, so stormcert d148c6f's compile error (rcgen 0.14, stormcert#199) went on to seal an apiserver with no stormcert-agent, stormcert or stormcertctl. Only mint-guard.sh, finding no agent to run, caught it (#1711).
- **test:** `deploy/test/mint-guard.sh` adds the upgrade cases. An install whose `installed` report adopted the node's data half is refused on an empty tier-0, and keeps the CA and SA key on a full one, so the apiserver stage needs a stormcert with #196 (#1711).
- **fix:** The seeded stormcentral stormcert policies each carry `matches.subjectPattern`, so the renewal policy and the named-client policy no longer deny each other's requests, stormcentral's own renewal included (#1712). The named-client policy now refuses an over-long lifetime and delegates revocation of its own certificates to stormcentral (`delegate.revoke`, stormcert#188). The apiserver stage runs the shipped stormcert on these policies: `deploy/test/named-client-policies.sh` (#1709).
- **fix:** The `stormcert` unit sets `STORMCERT_MINT_GUARD=/run/stormblock/handover.json`, so a tier-0 found empty on a local boot of an installed disk is refused rather than read as a new node and minted a new CA. forge1's 12-03 cold power-on had voided every client certificate this way. Stage check added; it takes effect with stormcert#190, and the empty volume itself is stormblock#775 (#1711).
- **test:** The rustkube-apiserver stage now runs the agent it ships against stormblock-shaped handover records (`deploy/test/mint-guard.sh`). A local-only boot with an empty tier-0 must be refused with nothing created. Install and claimed boots must mint. A local boot with tier-0 present must keep the node CA and SA key. So an apiserver golden staged from a stormcert without the guard is refused (#1711).

### 2026-12-02
- **feat:** Bind `stormcentral:scope:seal` to only `destroy` on `storage.storm.io` volumes for named forge credentials; leave `stormcentral:credential` without a role, and test the RBAC grant with real certificate identities (#1710).
- **fix:** Refresh the storage RBAC test for stormdrive's HostBusAdapter and CardOperation status rights and the exact shipped service-writer scopes, so legitimate scoped roles pass while new grants remain guarded (#1556).

### 2026-12-01
- **feat:** Define forge1 named-client certificate policy and separate read/map/seal scope bindings, while keeping the issuer's storage-admin identity unchanged (#1709). Point the engine at the node-CA CRL for stormblock#772; add image, RBAC and CRL-reload checks. Runtime scope and revocation proof waits for stormcert#188 and stormblock#772.
- **docs:** Remove an unverified Talos sequencing conclusion from the 2026-10-13 research note (#1699).

### 2026-11-29
- **docs:** Record the all-Rust control container target, current tool inventory and cutover proof for #1698.
- **docs:** Assign Rust control implementation to stormshell-admin and retain StormCOS image integration ownership.
- **docs:** Record the nonadmin app base as the parent image for the Rust admin control root.

### 2026-11-28
- **test:** `stormipmi-rbac.sh` makes its bootstrap token's secret at run time instead of committing a literal one, so the secret scan no longer flags it (#1697, stormcentral#1679).

### 2026-11-27
- **feat:** the install-config's bootstrap tokens reach the apiserver (#1555, stormpump#320, stormpump#340, #1553). Both manifests.d copies (the apiserver golden and the stormpump root) link `05-bootstrap-tokens.yaml` to `/state/config/bootstrap-tokens.yaml`, PID 1's kube-system bootstrap-token Secrets. rustkube then signs `kube-public/cluster-info` for each token, which a forge/build node's stormcentral enrols by. With no live token the link dangles and is skipped. Stage checks cover both links. While sno's anonymous admin stands (#1026, #76), anonymous can read these Secrets, but it could already create its own token or approve its own CSR (#901).
- **feat:** stormipmi's own identity (#380, #76 step 2): `86-stormipmi.yaml` adds the ServiceAccount `storm-ipmi/stormipmi`. ClusterRole `stormcos:stormipmi` covers its four kinds and their status (no delete), its CRDs by name, Nodes get/patch and Events. Roles cover its kube-system Lease, and Secrets get/create in `metal` only, the namespace its hosts default to (also made here). The apiserver golden mints `/data/stormcert/stormipmi.token`. stormipmi keeps calling anonymously until its registry config names the token (`[kube] tokenFile`). Tests: `deploy/test/stormipmi-rbac.sh` on a real rustkube, and a stage check.
- **feat:** the serving pairs stormcentral dials from off the node name every name and global address the node has (#1553, stormcert#173, stormblock#662). `stormcert-init` (the apiserver's :6443), `stormcert-serving-stormblock` (:9090), `-stormdrive` (:9092) and `-stormd` add `--node-names`: the hostname, its FQDN and every global address, found again at each renew. A caller on a second uplink (forge1's .203, server8's .114) or by FQDN (`forge1.g16.lo`) now passes the name check. Stage check: the four units carry it, and the image's own agent mints a pair with it that names the build VM's hostname and address. `kube-public/cluster-info` stays anonymous through rustkube's own `system:bootstrap-signer-clusterinfo` Role (rustkube#388).

### 2026-11-26
- **feat:** the apiserver applies the stormpump root's cluster manifests (#1665 step 1b). `kube-apiserver.yaml` mounts `/usr/share/stormcos/kubernetes/manifests.d` read-only over `/etc/kubernetes/manifests.d`. The apiserver golden ships with golden-stormpump-ca2ea2f50108 or later, the first root to carry them. The root now names the minimum versions its manifests imply (snapshot-controller, stormblock, coredns, stormconsole, registry, cadvisor), as the apiserver golden did. docs/STATIC-PODS.md describes it.
- **feat:** the cluster manifests are also in the stormpump root, stormcos's content golden (#1665, #1659 option A), at `/usr/share/stormcos/kubernetes/manifests.d`. Step 1 of the control plane's move.
  - One function, `lay_cluster_manifests`, lays them for the apiserver golden (unchanged: 94 entries, links and contents compared byte for byte against the old code) and for the root. In the root, `network/` sits inside manifests.d and the links name `/etc/kubernetes/manifests.d/network/…`; the applier reads only files directly in the dir, so a subdirectory is never applied.
  - The root's key now includes the manifests' hash, so a manifests-only commit rebuilds it.
  - Nothing reads the root's copy yet. Step 1b mounts it over the apiserver's `/etc/kubernetes/manifests.d` once a stormpump carrying it has shipped.
  - Stage check: every manifest is in the root, or linked through `/pallets/cilium` or `/pallets/flowsdn` into the root's own `network/`.
- **feat:** stormcos's content golden is the stormpump root (#1659, option A, decided by the master). The first piece is fastetcd's static pod: fastetcd#257's golden no longer carries it.
  - The stormpump stage generates `etc/kubernetes/static/etcd.json|.env` into its root from the fastetcd golden at `$STAGE_IN/fastetcd`, using `gen-static-pod.py`'s new `<out dir>` argument. Without that input it writes nothing.
  - `static-pod.sh` takes the root's copy first, then the member golden's, and logs which one it used.
  - Tests: `static-pods.sh` checks that the copy written into the root equals the golden's own byte for byte, and that the read-only input is untouched; `static-pod-placer.sh` checks that the root's copy wins and that a member with none still gets its pod.
  - stormcentral#1859 mounts the input. docs/goldens.md describes the content golden.
- **fix:** two of stormcos's own engine callers move to TLS (#374, stormblock#203). The node scraper's `stormblock` job (`ironprom-node.yml`) now uses `scheme: https` with the node CA; the engine's pair names 127.0.0.1, checked on pvetest2. check-metrics now probes `https://<node>:9090`.
  - Measured on 14.09 (pvetest2/3), `increase(stormblock_mgmt_plain_requests_total[30m])` by `caller, route` is still about 3 per second, so `tls_mode = "required"` waits.
  - vmimages' address-derived `http://<InternalIP>:9090` is the bulk of it (vmcloud-image-operator#103). Then sectionsystems' default engine URL (a registry line, the master's), a 127.0.0.1 poller reading arrays, health, slabs and volumes not yet named, and kernel-optional's busybox wget, which needs `stormpump --request --data` (stormpump#334).
- **fix:** metrics at every level, re-measured on 14.09 (#64). check-metrics reported 4 missing on pvetest2 (14.09-flowsdn); 3 were stormcos's own.
  - stormlb's metrics are on **:9111** since stormlb#30 (9104 is stormblock-csi's). The node scraper's `stormlb` job (`deploy/metrics/ironprom-node.yml`) and check-metrics still read 9104, so the job was `up 0` on every node. Both now read 9111.
  - cadvisor answers 401 off the node, so check-metrics found no per-container series and no NIC MTU, while the node scraper had them: 59 containers, and 16 NICs incl. eth0 at 9000. When cadvisor is guarded, those two lines now read the scraper's copy.
  - The flavour is now found from the agent's own series in the scraper (`flowsdn_build_info` / `cilium_controllers_failing`). It used to be cadvisor's `cilium_host` NIC, read directly; that read got 401, and 14.09's cilium nodes show no such NIC, so every node was taken for flowsdn.
  - The console's `/metrics` is https, and takes a credential once authentication is on (stormconsole#41). It is now probed there and reported `guarded`; `CONSOLE_TOKEN` reads it.
  - stormfw#20: the firewall's default `metrics` rule and `--mgmt-cidr` still name 9104.
- **feat:** the node firewall takes the site's management and admin networks (#1663, stormfw#14). On 14.08, every would-be drop on pvetest1/3 was stormcentral at 192.168.8.170 (engine 9090, registry 5100, metrics 9096/9104), so enforce would have cut it off.
  - `deploy/node/stormfw.sh` passes `STORMFW_MGMT_CIDR` / `STORMFW_ADMIN_CIDR` from `env.d/stormfw` to `stormfw run`, valid IPv4 entries only, with a bare address taken as /32. Every other entry is said and left out, and an empty list is unset: stormfw refuses a value it cannot parse, which would leave the node with no firewall at all. The start line names both networks.
  - The install-config fields are `firewall.mgmtCidrs` / `firewall.adminCidrs` (docs/INSTALL-CONFIG.md, docs/SECURITY.md). The apply is stormpump#332, the schema storminstall#52, and stormcentral#1853 makes test installs set stormcentral's network.
  - Test: stage-build runs the wrapper under the golden's busybox with no networks, a mixed good/bad management list, and an admin network.
- **fix:** #1652's boot units actually run (#1662, P0). 14.08 was tombstoned on both flavours: `stale-nodes` failed on every node with `/bin/bash: /mnt/flavour-cleanup: No such file or directory`.
  - Cause: both units were `domain task`, and stormpump binds `mount` lines only into a container (engine.rs: a task's spawn takes no mounts). The task chrooted into the fedora root, so its `/mnt` was that root's own empty directory. `flavour-cleanup` and `stale-nodes` are now containers on the fedora root, as `ssh-keys` is.
  - Once its work is done, or there is none, the script now sleeps instead of exiting, as boot-ok does. stormpump restarts anything that exits, an exit 0 included, so a clean exit would have been a restart loop. The test sets `FLC_ONESHOT=1` to get exit 0.
  - Gate: `bootd-exec.py` (stage) fails a task spec with mount lines, and checks that a script an interpreter runs (`bash /mnt/x`, `busybox sh /mnt/x`) is present through its spec's mounts in the golden behind the mount's volume. It fails 14.08's units. `flavour-cleanup.sh` adds the case run as PID 1 runs it: no work to do, and it stays up.
- **fix:** the engine may read and write its Golden objects (#1655). `82-stormblock-crds.yaml` is re-copied from stormblock's `deploy/crds.yaml` at 42c6455. That adds the cluster-scoped `goldens.storage.storm.io` CRD and `goldens`/`goldens/status` on `stormcos:stormblock-objects`, bound to `storm-block/stormblock` (and its kube-system hand-over twin). 14.07's kube publisher got 403 listing Goldens on every pass. Test: `stormblock-objects.sh` lists Goldens and patches one's status as `storm-block/stormblock`, and a storage-viewer may not.
- **fix:** a flavour change under kept data clears the other pod network's objects (#1652, P0).
  - C2NR0Q2's kept data half held Cilium's DaemonSet, Deployments and config from an older cilium install. rustkube's applier never pruned them: they were not in its inventory, or no longer said Reconcile. So on 14.07-flowsdn the kubelet pulled Cilium's images and the node never got Ready. forge1 has the same kind of kept data half.
  - New boot.d `45-flavour-cleanup` (deploy/node/flavour-cleanup.sh) runs once the apiserver answers, on masters. It is a task on the fedora root that uses plain REST via `curl`, with the node-admin token and CA. On a flowsdn node it deletes the paths of every Cilium-only document, except the CRDs; the build lists those paths with `flavour-cleanup-list.py`, so the node needs no YAML parser. On a cilium node it deletes flowsdn's agent, operator, config and RBAC by name. It does nothing with both or neither image, and is idempotent.
  - On an SNO, `stale-nodes` (the same script, `nodes`) also deletes the Node objects of the machine's earlier installs under other hostnames. server8 on 14.07-flowsdn had two Nodes with overlapping pod CIDRs, which flowsdn refused. It acts only once a Node of the machine's own name exists, so the live Node is never at risk.
  - Test: `deploy/test/flavour-cleanup.sh` on a real rustkube, plus stage checks: the list matches the manifests, and the unit is as shipped.
- **feat:** projects, release 2 (#1452, #1240, docs/PROJECTS.md).
  - 16 node-service ServiceAccounts lose their kube-system twins, along with every kube-system subject beside them.
  - The five that stormcluster still hands to joining workers stay until its `[service_tokens]` settings name projects: stormblock, stormcluster, stormdrive, stormstorage and vmimages. The token and Lease grants those settings need are in the projects already, so the master's edits can come in any order.
  - `stormcert-cabundle` is minted in `storm-cert`.
  - The tests use the project identities. New: `deploy/test/kube-system-identities.py`, which fails on any other node-service identity left in kube-system.
- **test:** `deploy/test/node-wedge-collect.sh` (#1237): what a wedged node looks like from inside, collected by a person over ssh before a reinstall wipes it. It is read-only and every read is bounded. It collects memory and pressure, the mount table (counts, the most repeated points, peer groups, the largest namespaces), the kernel log's OOM, hung-task, mount and ublk lines, D-state processes and their stacks, whether the engine is alive, the nfsop/nextnfs mounts under `/var/lib/kubelet`, and the apiserver's last lines.

### 2026-11-25
- **feat:** the node writes `stormgit/stormgit-tls`, the cluster-CA serving pair for `stormgit.stormgit.svc` (#1542, stormgit#80). The apiserver golden mints `stormgit.crt` (SANs `stormgit.stormgit.svc[.cluster.local]`) and the token of `kube-system/stormgit-certs` (`98-stormgit-certs.yaml`). `stormgit-secret` (`k8s-secret --wait-for-namespace`, stormcert#179) writes the Secret once the option's namespace and Role exist (stormcos-options#32 ships the Role in the option's catalog entry); renew refreshes it. Stage checks cover the pair, the process and the flag.
- **feat:** the node registry's `image.openshift.io/v1` through the cluster API (#1557, part 2; stormblock-registry#235, #255): `oc adm top images|imagestreams`, `oc adm prune images`.
  - `96-registry-openshift-images.yaml` adds the Service `storm-registry/registry` (no selector, `https` 5100, `internalTrafficPolicy: Local`) and the APIService `v1.image.openshift.io`, which is EnsureExists. Its `caBundle` is kept by `apiservice-cabundle` (#1637).
  - Both `registry` ServiceAccounts may keep EndpointSlices in `storm-registry` and `get` nodes (their address).
  - `10-registry` sets `SBREGISTRY_PUBLISH_SERVICE=storm-registry/registry`, so each node's registry keeps `registry-<node>`.
  - The apiserver golden ships with registry >= `golden-registry-374dc3b30b16` (v0.92.0).
  - Test: `aggregated-apis.sh` covers both APIServices.
- **feat:** stormupdate's `update.storm.io/v1alpha1` Releases through the cluster API (#1637, stormupdate#80, sc#184: `sc adm release info`).
  - `99-stormupdate-api.yaml` adds the Service `storm-update/stormupdate` (no selector; https 443 → 9087; `internalTrafficPolicy: Local`; stormupdate's Lease holder writes its Endpoints) and the APIService `v1alpha1.update.storm.io`. The APIService is EnsureExists, so a re-apply never clears its `caBundle`.
  - stormupdate gets SubjectAccessReview `create` and Endpoints in `storm-update` from a reconciled role. Its verbatim `deploy/rbac.yaml` copy in `99-stormupdate.yaml` is at 25d3753.
  - The apiserver golden mints stormupdate's serving pair (`stormupdate.crt`, naming `stormupdate.storm-update.svc`).
  - New in the apiserver golden: `apiservice-cabundle` (`stormcert-agent k8s-cabundle`, stormcert#178) keeps the `caBundle` of `v1alpha1.update.storm.io` and `v1.image.openshift.io` (#1557) set to the node CA. It runs as `kube-system/stormcert-cabundle`, which may get and patch only those two APIServices (`95-apiservice-cabundle.yaml`).
  - stormupdate serves only once its registry config has `[aggregated]`.
  - Test: `deploy/test/aggregated-apis.sh` on a real rustkube, plus stage checks.
- **feat(security):** the apiserver has a front-proxy identity for API aggregation, and the node registry trusts it (#1557, part 1 of `image.openshift.io` through the cluster API, stormblock-registry#235). The apiserver golden mints `front-proxy-client` (a node-CA client pair, CN `front-proxy-client`, no group). The apiserver waits for that pair and runs with `--proxy-client-cert-file`/`-key-file`, `--requestheader-client-ca-file ca.crt` and `--requestheader-allowed-names front-proxy-client`. The registry's serving pair also names `registry.storm-registry.svc`, and `10-registry` sets `SBREGISTRY_REQUESTHEADER_ALLOWED_NAMES=front-proxy-client`. Using the node CA adds no trust, because `--client-ca-file` already accepts it. Still to come: the Service, the APIService and the RBAC, after stormcert#178 (the `caBundle`) and stormblock-registry#255 (the registry's EndpointSlice). Stage checks cover the flags, the pair, the SAN and the registry's environment.
- **fix:** stormlb may read OpenShift Routes and write their status (#1632, stormlb#48, for #1491). `stormcos:stormlb` in `85-stormlb.yaml` gains `list` on `route.openshift.io` routes and `patch` on `routes/status`, so the router can admit `openshift-monitoring/prometheus-k8s` for `oc adm top persistentvolumeclaims`. The status write also needs rustkube#396. Test: `stormlb-rbac.sh` checks both rights and still refuses other Route writes.
- **feat:** OpenShift's node-configuration kinds on the cluster (#1490, sc#151). `99-machineconfig.yaml` ships the cluster-scoped `machineconfiguration.openshift.io/v1` MachineConfigPool (`mcp`) and MachineConfig (`mc`) CRDs with OpenShift's printer columns, and `stormcos:machineconfig-writer` for stormupdate's identities. stormupdate writes the pools and a rendered config per release (stormupdate#70). Test: `deploy/test/machineconfig.sh` on a real rustkube runs stormupdate's writes, `oc get` Tables, a refusal and the prune's choice.
- **fix:** the node registry can check a cluster user's token (#1627, stormblock-registry#188). `95-registry.yaml` binds rustkube's `system:auth-delegator` to both `registry` ServiceAccounts, so its TokenReview and SubjectAccessReview are allowed and `podman login` with `sc whoami -t` no longer gets 503. `registry-images-rbac.sh` checks both reviews, and the existing refusals stand.
- **fix:** the engine can publish its NodeInstall object (#1624, stormblock#623). `82-stormblock-crds.yaml` is re-copied from stormblock's `deploy/crds.yaml` at bc116c4: the cluster-scoped `nodeinstalls.storage.storm.io` CRD, and `nodeinstalls` and `nodeinstalls/status` on `stormcos:stormblock-objects`, still bound to kube-system/ and storm-block/stormblock. Test: `stormblock-objects.sh` on a real rustkube publishes a NodeInstall as storm-block/stormblock.
- **feat(security):** the node registry serves :5100 over TLS with auth on (#355, stormblock-registry#55):
  - the apiserver image mints its node-CA serving pair (`registry.crt`), and `10-registry` sets `SBREGISTRY_TLS_CERT`/`_KEY` and `SBREGISTRY_TLS_CLIENT_CA` (cluster peers' node certificates, stormcluster#127);
  - a new `05-registry-auth` task makes the auth file once, with nothing anonymous and install-config's accounts, which PID 1 never creates (stormpump#253);
  - the kubelet uses `--registry https://127.0.0.1:5100 --registry-ca`, and PID 1's catalog probe is https.
  Tests: `deploy/test/registry-auth.sh` under the golden's busybox, plus stage checks.
  stormpump and rustkube-node ship with `registry@>=golden-registry-8ba6d9542049` (v0.91.1), which starts before its pair exists (stormblock-registry#253).
- **test:** the apiserver stage checks every minted tier-0 `*.token` holds exactly the token's bytes, with no trailing newline (#1626). kube 0.99 clients (vmimages, stormfw) refuse a newline-ended token_file, which tombstoned 13.00. The fix is stormcert#177, and this check ships with the apiserver stage that carries it.
- **docs:** #996 verified: 13.00 composed with `system slab 10.0 GiB` on a 58 GiB disk (image.toml at e2ad08b), the first release since 12.97.
- **feat(security):** cadvisor over TLS with review auth by default (#143, cadvisor#27). `CADVISOR_TLS` now defaults to 1, so the apiserver reads :9096 over https as `cadvisor-scraper` and `cadvisor.storm1.<zone>` is routed again over https. ironprom's cadvisor job uses https with `ironprom.token`, and check-metrics probes https. It ships together with the cadvisor image built from its TLS registry argv. The apiserver ships with cadvisor >= `golden-cadvisor-eeeac97e921e` (its registry entry probes both APIs with the scraper token, `stats` on `/healthz/collecting`).
- **fix:** the release blocker (#996). The system slab gets an explicit `[slab] size = "10G"` instead of `rest`. As `rest` it was what the 48 GiB release disk had left. When the data slab grew 16G -> 21G that fell from 6.4 GiB (12.97) to 1022 MiB, and every compose since 11-22 was refused at cilium (719 slots of 1 MiB, its real mapped extents; the pinned template is not oversized). The slot budget is recorded in image.toml. `slab-fits.sh` now fails on a `rest` system slab or a disk over the pve VMs' 64 GiB (about 57 GiB now). The zero mapped-bytes count that kept compose from growing the slab is stormcentral#1731.

### 2026-11-24
- **docs:** INSTALL-CONFIG.md documents install-config's per-machine `realtime:` section (#1477, stormpump#295): the cpu lists, `confineIrqs` and `rtRuntime`, where they apply, and what wins over them. The console install-token row now says it is done (#256).
- **feat(image):** rtbench in the image (#1477, stormpump#252): cyclictest and stress-ng, the real-time measurement's image. It's a system1 member and slab golden, carried and mounted by no node; a pod of `image: rtbench` is rooted at `/pallets/rtbench`. Built by `ONLY=rtbench` (registered `--kind special`). Stage check.
- **docs:** #320 shipped: the master applied the console's `[vmimages]` block (https, node CA, `stormconsole-client`). The proof is vmimages loading stormcos's `/data/stormcert/vmimages.crt` on a node.
- **docs:** CLUSTER.md's `Image` row says each node's "copy", not "golden", where users read (#1561, user-words).
- **docs:** #82 status. install-config is applied live on every test install (keys accepted on first boot and after a reboot; tokens used). The storminstall-ISO path is verified link by link (stormbootx#79, stormblock#275) but not yet on one node. It waits on an install from storminstall media.
- **docs:** #256 shipped: the master set stormconsole's `[api] install_token_file` to the token the console unit already binds. The proof is the console's start line `install_token_file read: the install token signs in as …` on a node.
- **docs:** #215 (LoadBalancer pool) verified live and closed: the install check's `LoadBalancer pool` step gave a Service an address from the site pool in 0.5 s and fetched it from off the node in 2.0 s, on a pve VM at 12.97 and on a blade at 12.94.

### 2026-11-23
- **test:** the nightly secret sweep's four findings (#1559, stormcentral#1679) were all fixtures, and are no longer committed as secret-shaped strings. `check-sc-login.sh` makes its fake JWTs at run time. `check-secrets.py`'s self-test assembles its JWT and computes the empty-input sha256. No allowlist was added.
- **feat(security):** zero-touch forge onboarding, part 2 (#1553). The apiserver golden's `stormcert-server.toml` seeds stormcert's `stormcentral-forge-first` and `-renew` Policies (stormcert#171/#129). They sign exactly `CN=stormcentral, O=stormcentral:forge`, no SANs, 720 h, first through the install's bootstrap group, then over mTLS. `99-stormcentral-forge.yaml` also binds that group to `storage-admin`, which the engine reviews by SubjectAccessReview (stormblock#731). Tests: the real-apiserver RBAC test covers the engine reviews; the stage check runs the image's stormcert with its config and asserts both Policies were seeded. The serving SANs (FQDN, every address) wait on stormcert#173.
- **feat(security):** zero-touch forge onboarding, part 1 (#1553, stormcentral#1676). `99-stormcentral-forge.yaml` binds group `stormcentral:forge` to `create` and `get` on CSRs, the renewal path over mTLS, and nothing else. `deploy/test/stormcentral-forge-rbac.sh` checks that on a real rustkube, by SubjectAccessReview and a real mTLS create and read; stage check. The engine admin binding waits on stormblock#731.
- **feat:** one stormd per release, phase 2 (#1551, #822). `stormd` is a system1 member (its input image, picked by compose, stormcentral#1628), with a slab clone, mounted optionally at `/p/stormd`. The 18 boot.d units that run `/stormd` bind it read-only and optionally at `/.stormd`. Nothing reads it until phase 3. Stage check; `docs/STORMD-SHARED.md` says where each phase stands.
- **perf:** the modules golden no longer carries `lib/modules/<kver>/vmlinuz` (#824, 18 MiB). It is the boot blob byte for byte, and stormcentral makes that blob from the kernel-rpms golden (stormcentral#1572). Stage check: no vmlinuz in modules.
- **docs:** #497 (forge-CA admin on the engine) shipped: stormcert#124 and stormcentral#807 are closed. The engine config was already in the stormblock image; the proof is the engine taking up forge's CRL on a node.

### 2026-11-22
- **feat:** the stormimds unit binds `/state/config/ssh` read-only at the same path, so a VM whose record names no keys gets install-config's `sshKey` as its default (stormimds#14, stormpump#165). Nothing else of `/state` reaches it; stage check (#256).
- **fix(security):** boot-ok marks the pallet over TLS (#1546, #374): its three engine calls go through `/sbin/init --request` (stormpump#318), https to `127.0.0.1:9090` verified against `/data/stormcert/ca.crt` alone, with the node token. busybox's wget, which cannot verify a CA, is used only while the node has no CA yet, and that is said. `deploy/test/boot-ok.sh` gains four cases against a TLS stand-in (marked with the node CA, a listed 404 told apart, a refused token unmarked, another CA never marks); the stormpump stage runs them with the golden's own `sbin/init` and fails if it has no `--request`.

### 2026-11-21
- **feat(manifests):** `82-stormdrive-crds.yaml` re-copied from stormdrive a634602, v0.58.0 (#1545, part 2): Drive's `spec.spreadSpectrum` (an enum) and `status.link.ssc` (stormdrive#164), and `status.firmwareAvailable`, what the release's firmware manifest offers a drive (stormdrive#80). `deploy/test/stormdrive-crds.sh` checks the enum and reads them back on a real rustkube. Part 1, the firmware pallet, waits on the images being recorded (operations #23, reopened).
- **feat(security):** SCTP loads on first use (#1512, the master's B): the stormpump image no longer blacklists `sctp`, so an SCTP socket, a pod's included, loads the carried `sctp.ko` as on upstream Kubernetes, and flowsdn's SCTP Services (flowsdn#457) work. Stage checks: no blacklist in stormpump; `sctp.ko` and its `net-pf-*-proto-132` alias in the modules image. SECURITY.md says what it exposes and how to refuse it. SECURITY.md's stormfw paragraph says it is on the node (#877).
- **docs:** #49 (sectionsystems verifies the node against its manifest): stormcos's part is #227's node unit, shipped today; the proof is a verification Event on a node.
- **feat:** sectionsystems on every node (#227), merged again with room for it: the data slab grows 20G → 21G (the master's A on #227: the slab was full for any new service's `-data`; thin, so it costs nothing until written). Its members, its boot.d unit (host network, shared pid, engine token, `/dev`, `/sys` ro, the release ro, tier-0 ro), `start sectionsystems` on every profile, its identity and token. stormpump ships with `sectionsystems@>=golden-sectionsystems-0fdad5fc3dd1` and stormlb ≥ 2d03e5032e58.
- **feat:** `94-stormraid-crds.yaml` re-copied from stormraid v0.33.0 (c374b35, #1543, stormraid#81): a RaidBench can bench a set in service (`spec.set`, `mode`, `maxIoPercent`, `scratchDevice`, with `drives` no longer required), and its `status.set` and each result's `members[]` are kept. RaidSet unchanged. `deploy/test/stormraid-crds.sh` writes and reads back a set bench and its status on a real rustkube.
- **feat:** #877 part 2, stormfw on the node (stormcos#558): the stormfw image member (system1, `/p/stormfw`), boot.d `58-stormfw`, a host task rooted in it that starts before the network backend, and `deploy/node/stormfw.sh` (node network from the uplink, pods 10.0.0.0/8, a loopback kubeconfig with `tokenFile: /data/stormcert/stormfw.token`, `stormfw run --mode audit`). The stormpump golden ships with `stormfw@>=golden-stormfw-33daf7d3340d` (stormfw d2a1318). Stage check runs the wrapper under the golden's busybox.

### 2026-11-20
- **fix:** `99-networkport-crds.yaml` re-copied from stormpump f704929: NetworkPort conditions declare `lastTransitionTime`, so the Applied condition keeps its timestamp (#1515, stormpump#308, finding cf33fae68b27). `stormport-rbac.sh` asserts it survives a status patch.
- **feat:** the modules golden carries `sctp.ko` (#1512, flowsdn#457), taken alone from Fedora's signed `kernel-modules-extra`, which is now fetched with the kernel by every source. The stormpump golden blacklists it from alias loading, as Fedora ships it, so a pod's SCTP socket does not load it; explicit loading is the owner's decision on #1512. Stage checks for both.
- **docs:** refreshed from the code since 11-13: README and CLAUDE.md status (composed to 12.97, 12.74 newest published), SECURITY.md (console https route, stormlb identity, RuntimeClasses), SECRETS.md (`stormlb.token`), PROJECTS.md (`storm-lb`).

### 2026-11-19
- **fix:** review findings (#1495).
  - c2e38020c9c3: `scripts/add-component.py` adds a component's mounts to `[mounts] list` instead of the retired kernel command line, and its unit template carries the health.d, tier-0 and engine-token mounts every service has. `scripts/test-add-component.py` passes 37/37 (it had failed since #613).
  - 95b91d6f2eb8: `kernel-optional.sh` ignores TOML comments, so `optional = [] # gpu` asks for nothing; two test cases.
  - cf33fae68b27 (NetworkPort conditions lose lastTransitionTime) is stormpump's CRD, copied verbatim here: filed stormpump#308, re-copy on its fix.
- **perf:** 60-cilium-agent.yaml re-copied from stormcos-cilium 89cdb54 (#1481, stormcos-cilium#58): the agent starts a detached sequential read of clang and the BPF sources before its first compile (24–55 s on spinning disks), then runs as before. A measurement on an X9 decides whether it stays.
- **feat:** one stormd per release, phase 1 (#822, decided A): every stormd-based golden built here gains an empty `/.stormd` mount point (stage check); `docs/STORMD-SHARED.md` is the contract. Filed stormcentral#1628 (service images, compose member, the link) and rustkube-node#465 (bind it into pods).
- **feat:** stormlb's own identity (#395, #76 step 2): `85-stormlb.yaml` adds the ServiceAccount `storm-lb/stormlb` and ClusterRole `stormcos:stormlb`, exactly the router's polls (list HTTPRoutes, ReferenceGrants, Services, Endpoints, EndpointSlices; patch HTTPRoutes' status). The apiserver golden mints `/data/stormcert/stormlb.token`. Tests: `deploy/test/stormlb-rbac.sh` on a real rustkube, and a stage check.
- **feat:** network-operator carried, not started, for the VLAN option (#1475, network-operator#27, stormcos-options#23), as nfsop, smbop and dirop are. Nothing in boot.d, no data or logs volumes.
- **fix(security):** the console's ingress route goes to an https backend (`storm.io/backend-protocol: https`, #200). The apiserver golden ships with `stormconsole@>=golden-stormconsole-6a826c80c4c0`, the first stormconsole built after the registry turned on sign-in and TLS ([api] users namespace, admin password, auth token, the stormconsole-serving pair). A stage check covers the route.
- **feat:** RuntimeClasses `realtime-soft` and `realtime-hard` (`48-runtimeclasses.yaml`, handler = name) in the apiserver golden (#1477, stormpump#252). Test: `deploy/test/runtimeclasses.sh` on a real rustkube.
- **feat:** the stormpump golden builds for `GOLDEN_ARCH=aarch64` (#1489, first of the aarch64 special goldens): stormpump and stormport static aarch64-musl (rust-lld, stormpump's `linux-arm`), busybox from Fedora's signed aarch64 RPM (signature checked), and no x86_64 loader or libraries. The stage check asserts static aarch64 ELF and runs stormport through qemu-user.
- **feat:** 94-stormraid-crds.yaml re-copied from stormraid v0.32.0 (aed2c42): RaidSet `spec.role` (`node-data`, the node's data set; stormraid#96, stormblock#623), so the apiserver keeps it instead of pruning it (#1488). Test: stormraid-crds.sh keeps a node-data RaidSet's role.
- **fix:** the registry golden's provenance reads `stormblock-registry@<full commit>:<digest>`, not `registry@<short>` (#1474, stormcentral-compliance-operations#196). The build records each component's full commit beside the short one; a stage check enforces the form.
- **fix:** compose-release.py reuses an ESP volume only when it is sealed with content in it (#1486, finding b1f023b660ea). An unsealed remnant of an interrupted build is withdrawn, deleted and rebuilt, and a build that fails partway deletes its own volume. Before sealing, the source must have a `.EFI` loader, every file must read back byte-identical from the FAT, and `fsck.fat -n` must pass. Test: `deploy/test/esp-reuse.py`.
- **fix(security):** no ssh host keys in any golden (#1485, finding e59ffd125534). Each node's sshd unit makes its own ed25519/ecdsa/rsa keys on first start in control-data (`/srv/ssh-host`) and keeps them; with no control-data they last one boot. Findings 162f8cb1bd56 and dd10224337bf were already fixed by #968: sshd mounts `/data/stormcert` and shares the host PID namespace. Tests: `deploy/test/sshd-hostkeys.sh` and a fedora stage check. docs/SECURITY.md.
- **feat:** stormcert-renew is a stormd helper (`helper = true`, #1483, stormd#80): its mirror pod shows it as its own container (rustkube-node#378). It is the only helper; a stage check enforces that.
- **test:** stage-build.sh `INPUTS` names platform inputs the caller placed beforehand (fedora's `sc`). Start-line checks accept #810's `after=` tier.
- **perf:** fedora (the control container) no longer copies stormblock, sbregistry and stormdrive. They are links to the node's own images, mounted read-only and optional in the fedora, sshd and console-tty units. hwdata's oui/iab lists are dropped (#823). sc stays a copy, since its image is not carried. Stage checks for the links, the mounts and hwdata.
- **perf:** modules golden pruned (#824):
  - firmware for hardware no fleet machine has (dpaa2, netronome, nxp, liquidio, vxge, rtl_bt, ti, atmel) moves to the optional misc image;
  - so do sensor (iio), touchscreen, USB gadget, DSA, CAN and kheaders modules (modsplit.py);
  - System.map is no longer carried (the kernel-rpms golden keeps it).
  vmlinuz's duplicate waits on stormcentral#1572. Stage checks for each.
- **perf:** cni-bin's upstream static plugins are stripped after the pinned tgz's sha256 is checked, and `.PROVENANCE` says so. flowsdn's golden carries one real libssl and libcrypto (lib64 a link to usr/lib64, `.so.3` the RPM's link) instead of three copies. Stage checks for both (#825; estimated 26 + 5 MiB off a compressed ISO, docs/ISO-SIZE.md).
- **feat:** boot.d start tiers (#810, stormpump#212). stormblock goes `first=` its hand-over. The rustkube-apiserver task gets an `api healthz` line, and 14 services start `after=rustkube-apiserver`. The control plane and what a node needs without an apiserver (ssh, console, the NIC pin, RAID, stormupdate) are untiered. There is a stage check; SPEED.md updated.
- **fix:** compose-release.py finds the composed volume's NVMe namespace by its subsystem NQN as well as its nsid, and refuses an export with no nsid (#1469, finding ddc62177b282). nsid alone could match the machine's own NVMe drive or another target's namespace, and the compose would write a slab over it. `deploy/test/compose-attach.py` covers both on a fake /sys/block.
- **feat:** `fastetcd-data` is 2 GiB and `fastetcd-backup` 6 GiB, and the image's data partition goes from 16 to 20 GiB (#523, owner's A). The 1 GiB volume stopped the store at about 240 MiB in use, under the 320 MiB #523's proof needs. The volumes are thin. A node that keeps its data half keeps its old volume, which can be grown day 2. STORAGE.md and goldens.md updated.
- **feat:** the node's ironprom scrapes stormraid at `127.0.0.1:9470` as job `stormraid` (#1466, stormraid#80), so the RAID integrity counters trend for ironprom#53's rules and the console. check-metrics has a row for it, judged by `up`; METRICS.md updated.
- **feat:** stormraid's CRDs are re-copied verbatim at 83b7e19 (#1017, stormraid#80, #37). RaidSet keeps `spec.scrubEvery`, `spec.writeCache`, `status.integrity`, `members[].integrity` and `status.conditions` (BitRot); this also covers #1015. stormraid-crds.sh checks they survive on a real rustkube. Release note: `stormraid daemon` now scrubs one pass every 7 days by default.
- **feat:** the node registry learns its cluster (#842, stormblock-registry#159). `10-registry` binds `/state/cluster/registry` (stormcluster's `cluster-peers.json`, stormcluster#28) read-only at `/etc/cluster` and sets `SBREGISTRY_CLUSTER_PEERS_FILE`. There is a stage check. A worker's registry reaching the cluster's API is stormcluster#124.
- **feat:** LoadBalancer Services on the flowsdn flavor (#385, flowsdn#475). The flowsdn pallet carries a fixed `FlowsdnL2AnnouncementPolicy` (`62-`) and a link to the site's `lb-pool-flowsdn.yaml` (`61-`), which stormpump writes from install-config (stormpump#256). There is a stage check. INSTALL-CONFIG.md updated.
- **feat:** node-service identities in their projects, release 1 of 2 (#1240). Every node service's ServiceAccount also exists in `storm-<component>`, its token is minted from that identity, and every binding names both the old and the new subject. The kube-system ones stay one release. `storm-fw`, `storm-fn` and `storm-sectionsystems` are added (26 projects). The tests create the projects first (`deploy/test/projects-ns.py`). PROJECTS.md describes both releases.
- **feat:** the registry sends its own identity on the engine's admin verbs (#905, stormblock-registry#142): seals, deletes of its templates and goldens, images/build and the pallet verbs. A new role, `stormcos:registry-engine`, allows only those (`destroy` on fstemplates, volumes, images, pallets and goldens; `create` on goldens), not storage-admin. 10-registry sets `SBREGISTRY_STORMBLOCK_ADMIN_TOKEN_FILE`. registry-images-rbac.sh checks the role on a real rustkube. This unblocks #368.
- **feat:** stormdrive's `HostBusAdapter` and `CardOperation` kinds (#1242, stormdrive#166). `82-stormdrive-crds.yaml` is re-copied verbatim at cdd6451, and the controller role writes HBAs and reads CardOperations. `stormdrive-crds.sh` checks both on a real rustkube, including that a card flash stays a storage-admin's to start.
- **feat:** stormipmi's unit binds `/etc/stormcos/release` read-only, following a release switch (rslave) (#961, stormipmi#106), so it reads the release's own boot-helper rows. The #803 stage check covers the new bind.
- **docs:** #1240: PROJECTS.md lists every node-service identity and the project it moves to, and the code in each component that names `kube-system`, filed per component (stormcluster#120, stormupdate#49, stormfw#6, stormcentral#1524).
- **feat:** the kubelet binds `/state/config/backup` read-only at `/etc/stormcos/backup` (#1027), where install-config's `backupStores` credentials land: per-node and backups-only, revocable per node (owner's B). INSTALL-CONFIG.md documents the field. stormblock#693, stormpump#254 and stormcentral#1522 do the rest.
- **docs:** #191 closed: nodes take their name from reverse DNS (stormblock#560 in 12.75+). Seen on pvetest1 12.95 (Node `pvetest1`) and forge1 12.96 (`forge1-p2`, the reservation of the NIC it boots from).
- **feat:** one project per node service (#1020, owner: option A). `deploy/node/projects.toml` holds the rule (`storm-` plus the name without a leading `storm`; kube-system for the control plane and the kubelet). `08-projects.yaml` carries the 23 Namespaces it gives, and the kubelet's golden carries `mirror-namespaces.json` (rustkube-node#418). `deploy/test/projects.sh` keeps them in step. See docs/PROJECTS.md.
- **feat:** the core `modules` golden carries `scsi_debug.ko` (#850), for stormraid's `pi-scsi-debug` and `bringup-scsi-debug` tests. It comes from Fedora's signed `kernel-modules-internal`, from which only that module is taken, and `kernel-rpms` keeps the package. Stage checks cover both.
- **feat:** `82-stormblock-crds.yaml` is re-copied at stormblock 9f0493a3 (#1049, stormblock#690). Volume now has `spec.grow` and the `Used%` column. stormblock-objects.sh checks on a real rustkube that a grow policy and the engine's `VolumeFilling` condition are kept.
- **docs:** #1021: ironprom grows `ironprom-data` for 90 days itself (ironprom#64). METRICS.md says how, and which registry flags turn it on. No unit change is needed: it already binds the node CA and the engine token.
- **feat:** the node mints the console's `:9094` serving pair, `stormconsole-serving` (#200), covering the node's name and address and loopback. It is used once the console's config turns sign-in on, which waits on stormpump#242 and stormconsole#372. There is a stage check.
- **feat:** a new manifest, `82-stormblock-crds.yaml` (#1050, stormblock#655), copied verbatim from stormblock's file. It carries stormblock's Volume and Replication CRDs and binds `kube-system/stormblock` to write them, so `sc get volumes` lists every node's volumes and a storage-admin's `spec.sizeBytes` patch grows one. Checked by `stormblock-objects.sh` on a real rustkube. CLUSTER.md and STORAGE.md updated.
- **docs:** #1021: the owner chose B, growing `ironprom-data` on the node as `registry-data` is. ironprom grows its own volume (ironprom#64, filed), with retention by size as the guard (ironprom#58).
- **feat:** a new manifest, `84-drivepolicy-ssd-fast.yaml` (#1039). Its DrivePolicy has stormdrive enroll an SSD beside a spinning system drive as an empty `fast` data slab. It names no node (stormdrive#162) and is EnsureExists. stormdrive's CRDs are re-copied at e474224. stormdrive-crds.sh applies the policy on a real rustkube.
- **feat:** stormcluster may issue `kube-system/vm-migration`'s token (#1047). That lets a worker's join hand over the kubelet's live-migration credential (stormcluster#118, #682). worker-tokens-rbac.sh checks it on a real rustkube.
- **feat:** the fast tier for the X9 blades (#1039, stormblock#672). A new StorageClass, `stormblock-fast` (`tier: fast`), puts a claim on the blades' SSD. stormdrive's CRDs are re-copied at v0.54.0, so DrivePolicy takes `tier: fast` and `drives.systemDrive`. Checked on a real rustkube in storage-classes.sh and stormdrive-crds.sh. STORAGE-LAYOUT.md has the rule. The blades' DrivePolicy waits on stormdrive#162.
- **feat:** live migration's credential for the cluster stormstorage (#682, stormstorage#117). A new `kube-system/vm-migration` may only create and update `vmmigrations`. Its token is minted to `/data/stormcert/vm-migration.token` and is the kubelet's `--stormstorage-token-file`. `kube-system/stormstorage` is now a `stormcos:token-reviewer`, so the leader can review the kubelet's bearer. Checked by `vm-migration-rbac.sh` on a real rustkube and by stage checks. MOBILITY.md and SECRETS.md updated.
- **feat:** the console's role may get/list/watch `networkports` (#959, stormconsole#336), as stormconsole's own rbac file has it. A port's setting is changed as the signed-in user. console-users-rbac.sh checks both on a real rustkube; NIC.md updated.
- **feat:** check-metrics (#64, #1045) reads a flowsdn node's network level. Its agent answers on the network job's target, `127.0.0.1:9962` (flowsdn#420). The check wants the job up, `flowsdn_build_info` present, and controllers failing and unreachable nodes at 0. ironprom-node.yml and METRICS.md say so.
- **feat:** the kubelet's live-migration TLS (#682): `--migration-tls-cert/-key/-ca` are the kubelet-serving pair and `ca.crt`, which a join makes the cluster-issued node certificate and anchors. There is a stage check. `--stormstorage` comes from env.d (stormcluster#89). MOBILITY.md updated.
- **fix:** check-metrics (#64) asks the node's own ironprom: a loopback-only or token-guarded level is ok when its job is `up` there. Network levels follow the node's flavour, and on cilium `cilium_controllers_failing` and `cilium_unreachable_nodes` must be 0 (stormcos-cilium#8). The NIC MTU line printed cadvisor's timestamp instead of the MTU. flowsdn's missing metrics are flowsdn#420. METRICS.md updated.
- **docs:** #1021: ironprom's growth measured on 12.95 (90–200 MB a day, ~33k series), so 15 days overflows the 512M `ironprom-data`. Filed ironprom#58 (retention by size). The 90-day sizing is asked of the owner.
- **docs:** #959: NIC.md says where things stand. stormcos's part shipped under #960; the console's networkports rule waits on stormconsole#336.
- **docs:** STORAGE-LAYOUT.md records where the layout stands (#902). Every piece is shipped except the console's choices (stormconsole#328, P2). pvetest3 is laid on 4 drives, and forge1 on 3 because of sdb (stormblock#626). The redundancy boots, from each drive in turn and degraded, are stormcentral#1479.
- **feat:** the registry's `Image` CRD (`registry.storm.io/v1`, `95-registry-image-crd.yaml`, from stormblock-registry) and the registry's own apiserver identity, `kube-system/registry` (`95-registry.yaml`: Images and their status, no delete; also bound to rustkube's `system:registry`). Its token is minted into tier-0, and `10-registry` points the registry at the node's apiserver with it, sharing the node's hostname (#1043, stormblock-registry#187). Stage checks; `deploy/test/registry-images-rbac.sh` on real rustkube.
- **docs:** a blank's size is the image's share (#1042). A node that needs more grows the volume day 2 through the engine's Volume object (`spec.sizeBytes`, stormblock v24.26.0). `registry-data`'s 4 GiB is grown for a sync by the registry (stormblock-registry#194, #193), or by hand meanwhile. STORAGE.md, FORGE.md and goldens.md updated.
- **docs:** #1042 shipped: the registry's own grow is stormblock-registry v0.70.0 (registry golden 5c2df491fc6d); no stormcos change. Proven on forge1 by `/healthz` on :5100 saying `persist: ok` and `registry-data: ok`.

### 2026-11-18
- **feat:** KubeVirt's `MigrationPolicy` CRD (`migrations.kubevirt.io/v1alpha1`, `90-migrationpolicy-crd.yaml`), so a policy can allow a live migration to switch to post-copy (#1038, rustkube-node#397, stormvm#132). Stage check; `deploy/test/migrationpolicy-crd.sh` on real rustkube.
- **feat:** the default StorageClass `stormblock` allows volume expansion (online: the engine grows the volume, the kubelet its filesystem), and a default VolumeSnapshotClass `stormblock` for `stormblock.storm.io` (`92-volumesnapshotclass.yaml`) (#1032, rustkube-node#379). Stage check; `deploy/test/storage-classes.sh` on real rustkube.
- **docs:** FORGE.md: a node mirrors another forge whole, day 2 (registry v0.63.0: `PUT /v1/replication`, `kind: "*"`, `POST /v1/sync`), with the steps for forge1 (#187).
- **feat:** stormcluster may get and list `virtualmachineinstances` (#1030), so the builder role (stormcluster#115, #1029) counts every VM on the node against the build slots. Read only; stage check; `builder-rbac.sh` checks it on real rustkube.
- **feat:** the builder role's project (#1029): `97-storm-build.yaml` makes `storm-build`, and gives stormcentral's build identity (group `stormcentral:builds`) build VMs, claims, secrets and config maps there, plus reading Nodes. New docs/BUILDER.md: the role on the Node (`node-role.kubernetes.io/builder`, a `storm.io/builder` capacity annotation), drain, who does which part. `deploy/test/builder-rbac.sh` on real rustkube; stage check.
- **feat:** `oc` and `kubectl` in the control container, as relative links to `sc` in `/usr/local/bin` (#1025). Stage check. sc speaking as the name it was run by is sc#44.
- **docs:** FORGE.md: forge1 is the second forge (#187, 11-18); stale rows closed (#364, stormcentral#416, #225); the registry's day-2 mirror policy is stormblock-registry#175.
- **feat:** ironprom on every node (#1019): image members `ironprom`, `ironprom-logs` (system1) and `ironprom-data` (512M, data1, the data slab), their mounts, the stormpump unit and start line (host network, tier-0 and the engine's token read-only, health.d), the blanks, and ironprom in the staged service list. Stage check; METRICS.md.
- **fix:** the initramfs log goes to `$TMPDIR` (#1018). In stage mode `$BUILD/tmp` does not exist, so a stage that built an initramfs failed before the build ran, with no log.
- **feat:** end-to-end T10 PI on tri-mode HBAs (#1016): `options mpi3mr prot_mask=0x77 prot_guard_mask=1` in the image's modprobe.d, so a type-1 drive behind a Broadcom 95xx/96xx gets `integrity/format = T10-DIF-TYPE1-CRC`. The stage checks the line and that this kernel's mpi3mr is in the core golden with both parameters. New `docs/HARDWARE.md`: the controller class for PI (mpt3sas/HBA330 is DIF-only) and the sysfs checks.
- **fix:** stormdrive's CRDs and role re-copied from stormdrive v0.51.0 (d1e1de1; #683, #1005). The copy was v0.31.0's. It adds the Shelf kind (`position`, `through`, `status.bays`), DriveOperation `op: details`, and Drive's `status.format`, `status.pages`, `spec.linkRate`, `status.link`, and the Link and Rate columns. stormdrive's role gets `shelves` and `shelves/status`. Stage check, storage-rbac and the new `deploy/test/stormdrive-crds.sh` (real rustkube) cover it.

### 2026-11-17
- **feat:** the console's apiserver identity (#802, #76 step 2): `89-stormconsole.yaml` ships stormconsole's own role (`kube-system/stormconsole`, ClusterRole `stormcos:stormconsole`, and in `storm-users` the Roles for password Secrets and signing users in: `serviceaccounts` get, `serviceaccounts/token` create), and the apiserver image mints its token to `/data/stormcert/stormconsole.token`. Used once the console's registry config names it (with #200). Stage check; `deploy/test/console-users-rbac.sh` runs the sign-in path on a real rustkube.
- **docs:** ADMIN-LOGIN.md: every piece's state, the console's identity and its registry lines; SECRETS.md lists `stormconsole.token`.

### 2026-11-16
- **fix:** #916 fedora-base stages again; every platform stage had failed since 11-10. The platform stages Fedora 45 (Bodhi's current, the owner's regenerate-on-release rule), and two things refused it:
  - **Inodes:** the platform's volume has one inode per 16 KiB, so 384M gave 32768, and the control container's tree needs about 34500. fedora-base now asks for 768M and fedora's clone for 832M (both thin).
  - **The release check:** `fedora_release_only` refused every package with another dist tag, but Fedora 45 legitimately carries older ones (`jsoncpp-1.9.6-3.fc44`). It now refuses only a *newer* release, which is what #685 guarded against.
  - **Logging and checks:** the recipe prints the release, the target's inodes and space, and the tree's file count. stage-build checks the file count against the inodes the requested size gives, since its plain directory never runs out.
- **fix:** #995 (P0): 12.89 accepted no ssh key on first boot. Its stormpump's `sshd` unit bound the empty kept `control-data` `/root` over a fedora golden cloned from the *older* fedora-base, whose sshd reads `~/.ssh/authorized_keys`, so every baked key was hidden. The spec now binds control-data at `/srv`, and `sshd-unit` moves `root/` and `maint/` onto `/root` and `/maint` only when the golden's sshd reads keys from `/etc/ssh/stormcos_authorized_keys`; otherwise it keeps the image's `/root` and says so. Stage checks: no spec mount over `/root`, and sshd-unit checks the golden before it binds.
- **feat:** #968 the control container replaces the old Fedora login as the ssh landing (owner, 2026-11-15: "a maint / control container"; every release). The golden names stay `fedora-base`/`fedora`.
  - **Packages:** fedora-base's list is the contract's: drive tools (lsscsi, sg3_utils, smartmontools, nvme-cli), ipmitool, usbutils, mstflint (mstfwmanager, mstconfig, mstfwreset), python3, xz, glibc-minimal-langpack. It has no dnf5 (the build fails if a package manager is in the tree), installs no docs, strips manuals and locales, and keeps licences. Its size is printed (326 MiB before).
  - **The `sshd` unit:** `share pid`, the host's `/dev` (sshd-unit mounts a devpts of its own), the module tree at `/usr/lib/modules`, logs and tier-0 read-only, and `/root` and `/maint` from a new 1G `control-data` blank on the data slab. The new `[mounts] optional` list in image.toml makes that mount `?control-data`, so a release without the blank still boots and lets you in.
  - **Keys:** sshd reads keys from `/etc/ssh/stormcos_authorized_keys` and install-config's file, never a kept `~/.ssh`. The ssh-keys reporter reads the new path, falling back to the old one.
  - **`sc`:** `sc.sh` rewrites a config it wrote (marker line) when the node-admin token changes.
  - **Checks:** stage-build checks every tool, the absence of dnf, docs and translations, that python3 runs in its own root, the size under half of 326 MiB, the unit's binds and the blank. `check-sc-login.sh` has 6 cases.
  - **Not yet:** Broadcom sas3flash/storcli wait on compliance-operations#252 (the P16 zip carries no licence).
  - **Docs:** docs/CONTROL.md, BOOT.md and goldens.md.
  - **fix:** fedora-base and fips-base pass dnf Fedora's metalink as well as the redirector. Four stages in a row failed with "All mirrors were tried": metadata came from a current mirror and packages from a lagging one, and dnf had no other to try.
  - **Size accepted** (master, 2026-11-16): 226 MiB. The recipe prints the five largest packages at every build, and stage-build fails over 240 MiB.

### 2026-11-14
- **feat:** #960 stormport and NetworkPort on every node (stormpump#236, #959): `stormport` in the stormpump image at `/usr/lib/stormport` (its own root: binary, libraries, bind targets), boot.d `62-stormport` (container, host network, `/run/stormpump` ro then `ports.d` rw, tier-0 ro, `--listen 127.0.0.1:9112`); `99-networkport-crds.yaml` and `99-stormport.yaml` copied from stormpump's `deploy/` verbatim but for the addon label; `stormcert-sa-stormport` mints `/data/stormcert/stormport.token`; ironprom `stormport` job; check-metrics and METRICS.md rows. Stage checks the unit's binds, runs the shipped binary from its root (/healthz, FEC/link/counter series) and the token; `deploy/test/stormport-rbac.sh` checks the role and schema on a real rustkube. `stormcentral:checks` may list networkports (stormcentral#1397).
- **docs:** #881 work plan: the owner's corrected answer (small boot helpers carried in every release, baremetalservices on demand); filed stormcentral#1398 (compose carries them) and stormipmi#106 (serve the carried volume, no forge); #881 held after both.
- **docs:** #959 NIC.md: runtime NIC settings, state and counters, who builds what (stormpump#236 NetworkPort CRD + metrics, stormconsole#336 Network page + graphs, stormcentral#1397 testhost nic); stormcos copies the CRD and adds RBAC, token, ironprom job after stormpump#236.
- **feat:** #958 one node setting for each host port's FEC: `/etc/stormcos/port-fec.toml` in the stormpump image (`fec_by_speed = { 25000 = "rs" }`, `[port]` exceptions), read by stormpump's runtime pin (stormpump#235; owner chose A, the OS owns the host port). kernel-requirements add `ETHTOOL_NETLINK`, `MLX5_CORE`, `MLX5_CORE_EN`; stage checks the file parses and that `mlx5_core` is in the core modules. BOOT.md "Each host port's FEC".

### 2026-11-13
- **docs:** #958 work plan: runtime FEC fix waits on the owner (forge1 is a cilium node, so flowsdn#409's monitor would not run there; stormpump recommended).

### 2026-11-13
- **docs:** refreshed from the code since 2026-11-06: goldens.md (cloud-hypervisor's `CLOUDHV.fd`, #930), BOOT.md (RoCE softdep and requirements, #914), BOOT-TIMING.md (`apiserver-listening` restart window, #904), STORAGE.md (`node-logs` recipe, #647), CLUSTER.md (worker tokens, stormstorage Service, VIP in the certificate, Cluster CRD, forge-trust verbs; "What is missing" brought to what stormcentral#360 showed and to the carried stormblock-csi images), CLAUDE.md's status header.

### 2026-11-13
- **docs:** #458 work plan: stormcos's API health part seen live on 12.78.14 (console reads health.json); held after the services' own API declarations.

### 2026-11-12
- **docs:** #881 owner chose fetch-on-demand for boot helpers; stormd#73 and stormipmi#103 filed, #881 held after them (work plan).

### 2026-11-11
- **docs:** #666 closed: the aarch64 kernel set (golden-*-09971dc84255) and its initramfs are sealed by stormcentral (stormcentral#1153) from this recipe's GOLDEN_ARCH=aarch64 path.

### 2026-11-10
- **feat:** #227 sectionsystems on every node (branch `wip/227-sectionsystems` until the registry places its image): image members `sectionsystems`, `-data`, `-logs`; a boot.d unit with host network and PIDs, the engine token, `/dev`, `/sys` and the release read-only, tier-0 read-only at `/data/stormcert` and `/etc/stormcert`; `start sectionsystems` on every profile; stormpump ships with stormlb >= `golden-stormlb-2d03e5032e58`, whose VIP API left sectionsystems' port 9103 (stormlb#30). A stage check covers the unit, the start line and the pairing. Docs: SECURITY, CLUSTER, goldens.
- **fix:** #933 stormoptions' role covers the stormblock-csi catalog entry's kinds (stormcos-options#16): get/create/patch on `apps/daemonsets`, `storage.k8s.io/csidrivers` and `storageclasses`, `admissionregistration.k8s.io/mutatingwebhookconfigurations` and `snapshot.storage.k8s.io/volumesnapshotclasses`, no delete. Observing the entry's node DaemonSet was a 403 on every reconcile tick (12.78.2), and enabling it could never apply. stormoptions-rbac.sh checks all 17 kinds stormoptions applies and makes each of the entry's objects as stormoptions.
- **docs:** #54 closed: a host-network pod gets its own identity from the node's metadata service (its pod token, forwarded by stormimds and reviewed by the kubelet), shown by stormimds#19's `node` suite on both pvetest machines (12.78.1); nothing in stormcos changed.
- **fix:** #935 stormoptions' role holds `bind` on `clusterroles`/`roles`, where the escalation check looks for it, instead of on the bindings: every catalog entry's ClusterRoleBinding (nextnfs' `nfsop`) was refused for granting rules stormoptions does not hold. stormoptions-rbac.sh now makes a ClusterRole and a Role with such rules and a binding to each, as stormoptions.
- **fix:** #930 the cloud-hypervisor golden carries its UEFI firmware `CLOUDHV.fd` (edk2 `ch-1e1b96f126`, the release cloud-hypervisor v53.0's own tests use), pinned in upstream-pins.txt and refused at any other sha256, at `/pallets/cloud-hypervisor/CLOUDHV.fd` where stormvm's `--kernel` names it; UEFI guests on cloud-hypervisor exited "Cannot open kernel file" without it. A stage check covers it.
- **docs:** #93 SCALE.md: 256 TiB ext4 is clean in the engine at stormblock v24.1.1 (files into a clone, fsck before and after; stormblock#512 fixed). 1 PiB in the engine stays unmeasured: past the engine's 40 min on directory-backed drives, filed as #927. `tools/pb-scale` gains `FS_BACKING` for the fs engine.
- **feat:** #922 the release carries irondirectory and dirop, its operator, like nextnfs/nfsop: optional system1 members, in `carried` (not mounted at boot), nothing in boot.d. stormoptions starts dirop when the irondirectory option is enabled. The stage check covers both.
- **chore:** #647's switch to `node-logs` moved to branch `wip/647-node-logs` until the registry has `node-logs` (a required member with no golden would not compose, and a stormpump staged from main meanwhile would bind directories of a volume no release has). Main keeps only the `node-logs` blank's recipe, so it can be staged first.
- **fix:** #916 fedora-base and fips-base name their two repositories with `--repofrompath` and use only those (`--repo`), as the kernel fetch does. A reposdir of their own still lost to the platform stage host's repositories under `--use-host-config` (fc45 again at 2abd1df).
- **fix:** #685/#916 fedora-base and fips-base's repo file names the release itself (`fedora-44`, `updates-released-f44`, the release's key) instead of `$releasever`, with an empty `varsdir`: the platform's stage host still substituted its own release (fc45) from a vars file of its own.
- **fix:** #914 drops CONFIG_CIFS_SMB_DIRECT from kernel-requirements: Fedora 44's 7.3.3 kernel leaves it unset, so requiring it refused every kernel stage after ea4099f.
- **feat:** #914 RoCE on the ConnectX-3: mlx4_core's softdep also loads mlx4_ib, ib_uverbs and rdma_ucm (only where the card is), kernel-requirements gain the verbs, rdma_cm and SMB Direct options, and the stage checks the verbs modules are in the core image.
- **fix:** #685 fedora-base and fips-base install from Fedora's own `fedora` + `updates` repositories for `FEDORA_RELEASE`, verified with its key, not the build host's repo files (a stage on a box whose repos pointed elsewhere installed fc45 under release 43 and ran out of inodes), and refuse a package from another release. `FEDORA_RELEASE` 43 → 44: the kernel's, qemu's and passt's release and the build VMs', which irondirectory needs, since it links fips-base's glibc and OpenSSL on the box.
- **fix:** #904 the apiserver gate `apiserver-listening` gets a 30 s restart window. stormd's sleep stops at 60 s (stormd#67), so it was restarted every minute and stopped after ten, reading as an apiserver that never listened. The 12.74.6-flowsdn install failed on something else: one short NVMe/TCP read in the flow-over was never retried, so the disk was left unbootable and the install never reported (stormblock#574).
- **docs:** #902 docs/STORAGE-LAYOUT.md, the install-time storage layout (owner 2026-11-10): every drive formatted first, the ESP and system mirrored across the drives, the rest one stormraid set at parity 1; install-config `storage:` and the order of the steps, with each piece's owner.
- **docs:** #877 decided (B): Cilium nodes run no host firewall during stormfw's audit phase (Cilium's audit mode is cluster-wide and would stop every pod NetworkPolicy); SECURITY.md says so.

### 2026-11-07
- **feat:** #377 CoreDNS gets upstream's probes: liveness on :8080 `/health` (200 across a reload since stormcoredns#6, 395e2a4) and readiness on :8181 `/ready` (503 until the kubernetes plugin has synced). The apiserver golden ships with coredns >= golden-coredns-fce7aecdebe1. deploy/test/coredns-probes.sh runs the staged binary on the shipped Corefile against a real rustkube: not ready with no apiserver but alive, ready once synced and answering, /health 200 throughout a reload.
- **feat:** #374 step 4, callers set in this repo move to the engine over https against the node CA: PID 1's `api` line (`ca=/data/stormcert/ca.crt`, stormpump#200), the registry unit (`SBREGISTRY_STORMBLOCK_URL=https://…`, `SBREGISTRY_STORMBLOCK_CA_FILE`, tier-0 bound read-only), the kubelet (`--stormblock https://127.0.0.1:9090 --stormblock-ca`), stormvm (`STORMBLOCK_URL`, stormvm >= golden-stormvm-0c64dda8e77b) and stormcert forge-trust (`engine-ca-file`). Each golden ships with stormblock >= golden-stormblock-9e36b0662d66 (the engine's TLS config); stormpump with registry >= v0.55.0. Stage checks: no boot.d unit reaches the engine in plain.
- **feat:** #637 check-metrics.sh reports each NIC's MTU from cadvisor's `machine_nic_mtu_bytes` (cadvisor#29) and, with `EXPECT_MTU=9000`, fails while no NIC runs at it; `LEVELS=` probes one level. METRICS.md row; deploy/test/check-metrics-nic.sh against a stand-in.
- **feat:** #877 part 1, stormfw's cluster half (stormcos#558, stormfw#1 at c54e8c3): the HostFirewallPolicy CRD, the default policy in audit (EnsureExists, no admin network, so sshd stays unguarded), stormfw's ServiceAccount and role (policies and their status, the backends' cluster-wide policies, CRD and node reads, kube-system/cilium-config only), and `stormfw.token` minted per node. Nothing acts on them until stormfw is on the node. deploy/test/stormfw-rbac.sh on a real rustkube.
- **feat:** #143 step 2 built behind `CADVISOR_TLS` (off): when on, the apiserver reads every node's cadvisor over https against the node CA as kube-system/cadvisor-scraper (`--cadvisor-scheme/-ca-file/-token-file`), and cadvisor's route is back (`deploy/cadvisor-tls/85-cadvisor-route.yaml`, backend over https). The stage checks both positions. It turns on in the release whose cadvisor argv turns TLS and review on (the master's registry line).
- **feat:** #143 step 1, cadvisor's review identities (owner (A), cadvisor#27): the apiserver image mints `cadvisor.token` (kube-system/cadvisor, bound to system:auth-delegator), `cadvisor-scraper.token` (the apiserver's metrics reader) and a :9096 serving pair from the node CA; `96-cadvisor.yaml` grants `get nodes/metrics` to ironprom and cadvisor-scraper. Nothing reads them yet: TLS and review auth turn on in one release with the scrapers (step 2). deploy/test/cadvisor-rbac.sh on a real rustkube; stage check.
- **fix:** #638 stormoptions' role may get, create and patch PersistentVolumeClaims, a kind its catalog applies (stormgit's 20Gi `stormgit-data`, stormcos-options#15); without it enabling stormgit failed on a 403. No delete: an option's claim outlives it. deploy/test/stormoptions-rbac.sh checks every applied kind on a real rustkube.
- **feat:** #241 stormcluster may issue kube-system/vmimages' token for a joined worker (87's tokens Role), so vmimages' placements on other nodes' engines carry a token the cluster's review accepts. worker-tokens-rbac.sh checks it on a real rustkube: issued, reviewed as vmimages, storage-user's verbs allowed, `destroy` refused. Registry lines for the master: vmimages `[kube] tokenFile`, stormcluster `service_tokens.accounts`.
- **feat:** #391 cadvisor's unit binds the host's `/run` read-only at `/hostrun`, so cadvisor reads the kubelet's workload identity records (`/run/rustkube/workloads`, rustkube-node#84) and pods' series carry `io.kubernetes.*` labels (cadvisor#3). Stage check added; METRICS.md row.
- **docs:** #13 closed as decided (owner, 2026-10-09, network-operator#30): network-operator stays standalone, for other rustkube clusters, and is not coming into the image. CLUSTER.md no longer lists it as missing, on the join path, as the reconciler of the cluster's network, or as a user of NetworkAttachmentDefinitions; the network ships as release manifests (Cilium or flowsdn).
- **feat:** #856 stormraid v0.24.0's CRDs and controller role (stormraid#71): RaidBench kind, RaidSet `spec.scrubRequest` + `status.lastScrub`, and `spec.pi` (#598); the controller reads RaidBenches and writes their status only. storage-admin already covers RaidBench through its `*`. deploy/test/stormraid-crds.sh checks it on a real rustkube.
- **docs:** #191 the node-name fix is stormblock#560 (v23.25.1, closed); #191 waits for a release carrying it, then closes on pvetest1 + forge1 named from DNS. Nothing in stormcos.
- **feat:** #841 stormcluster may patch claims and read PVs and CSIStorageCapacities, for a drain's claim moves (stormcluster#104); Cluster CRD re-copied at stormcluster 4218823 (`status.operation.progress`). Checked on a real rustkube (worker-tokens-rbac.sh, cluster-crd.sh).
- **docs:** #806 claim movement decided (master, option A: the built-in claim itself moves). MOBILITY.md names the parts filed: rustkube-node#338/#339, stormstorage#106, stormcluster#104, stormcos_qa#84, stormblock#426.
- **docs:** #362 closed: the API VIP answers over TLS verified against the node CA on pvetest1 + pvetest2 (stormcentral#360).
- **docs:** #806 docs/MOBILITY.md: the five mobility tests (container, VM live and cold, claim across RAID sets, container + claim), what is built and what is missing for each, and their order.
- **docs:** #38 closed: fleet lifecycle through cluster.storm.io verified by stormcentral#360's multi-node test on both flavours.
- **feat:** #840 stormcluster may get and list apps/daemonsets, for a join's pod-network check (stormcluster#103); checked on a real rustkube in worker-tokens-rbac.sh.
- **feat:** #838 stormcluster may issue kube-system's stormblock, stormcluster, stormdrive and stormstorage tokens (`serviceaccounts/token` create, those names only, a kube-system Role) for a joined worker (stormcluster#99, stormblock#557 option A); deploy/test/worker-tokens-rbac.sh on a real rustkube. CLUSTER.md.
- **fix:** #837 `stormcos:forge-trust` holds `get` and `settrust` on `forge`, not `update`: stormblock v23.22.3 reviews `PUT /api/v1/forge/trust` as `settrust` (stormblock#555). storage-rbac.sh counts `settrust` as a write that only this role may name; `deploy/test/forge-trust-rbac.sh` checks the role on a real rustkube.

### 2026-11-06
- **fix:** #833 `81-cluster-storm-io-crd.yaml` copied again from stormcluster at 9037636: `Cluster` declares `spec.endpoint` and `spec.forge`, so a `Cluster` posted before stormcluster has applied its own schema keeps them (stormcluster#92). `deploy/test/cluster-crd.sh` writes one to a real rustkube; the stage checks the copy.
- **feat:** #490 `[forge]` on the stormcert server of every SNO, now that its start needs no apiserver (stormcert#135) and nodes are told the apiserver's CA apart from the forge CA (stormcert#136). The stage runs the server on it with no apiserver.
- **feat:** #354 the cluster's stormstorage at one address: `88-stormstorage-service.yaml` (a selectorless Service, the leader's rights on its Endpoints, ClusterMember reads), a `stormstorage-etcd` client pair, `start stormstorage roles=sno,master`. `deploy/test/stormstorage-service.sh` runs them against a real rustkube.
- **feat:** #362 `stormcert-init` puts `CLUSTER_VIP` in the apiserver certificate's names, only when the stormd being staged fills it in `args` (stormd#72). `deploy/test/vip-san.sh` runs the image's own stormd and agent with and without a VIP.
- **fix:** #828 boot-ok no longer logs an ERROR on an install's network boot: the engine lists the clone it reads through its slab, so a 404 on a listed pallet is an ERROR only when this boot's slabs aren't remote. 12.64's first boot on pvetest1 showed it; its reboot from disk logged `marked`.
- **fix:** #828 boot-ok never marks a kernel with no modules, and says why as an ERROR at the start of the boot. A warm reset on forge1 booted the 7.2.15 pallet an earlier install left, under 12.58.5's 7.2.10 modules: no module loaded and Cilium crash-looped on `failed to add veth pair`. The ladder half is stormblock#552, stormuefi#70.
- **fix:** #828 boot-ok reports a 404 on a pallet the engine lists as an ERROR, not "a network boot": across every recorded install it has never marked a pallet (0 marked, 182 404s), which is why tries run out.
- **feat:** #828 `nft_masq` loads at boot; the pod network's modules are kernel requirements and a stage check.
- **feat:** #538 `nvme-fabrics` and `nvme-tcp` load at boot on every node, for stormblock-csi's node plugin; both are kernel requirements.
- **feat:** #826, #820 optional images are carried, not mounted: `[mounts] carried` becomes `/etc/stormblock/carried`. nextnfs, nfsop, rocketsmbd, smbop and stormgit moved off the boot mounts (5 fewer), and stormblock-csi, its operator and five sidecars join with no boot cost.
- **docs:** #817 docs/ISO-SIZE.md: a real full ISO of 12.58 with both flavours is 3.22 GiB, 0.96 GiB with zstd per chunk; a one-service z-stream 25 MiB, 9.7 MiB compressed. Where the bytes are, ranked savings with owners, targets. tools/isosize measures it from forge's sealed volumes and makes real ISOs on a build VM.
- **docs:** #809 a storage node needs no start line: its fact is `[cluster] role`, and `[stormblock] server` has no reader. Serving peers with forge off is stormblock#548.
- **fix:** #809 stormcluster may read PVCs, so an unfinished claim refuses a machine's join (stormcluster#21).
- **docs:** refreshed from the code since 10-30: README status (12.62 tombstoned, no in-place update seen yet), mount propagation rules for in-place updates (#803) and the real-path rule (#814) in STATIC-PODS.md, `STORMD_API_TLS` (#371, off) in SECURITY.md, the engine's `[kernel]` config in goldens.md, CLAUDE.md status line.
- **feat:** #571 `kernel-optional`, a boot task that asks the engine for the images the node manifest's `[kernel] optional` names, and the engine's `[kernel]` config (the enrolled pair on kept data, forge's apiserver CA). Tested against a stand-in engine with the image's busybox.
- **docs:** #805 closed: the 12.58 line has no forge peer by its image versions; test images need 12.61 or later.
- **fix:** #814 12.62 had no control plane: 8bec319 (#803) made `/pallets` `rslave` on stormcert and the kubelet, and `/pallets` is a symlink, so stormpump's propagation check refused both units at every start. Their volumes now name `/p`. `deploy/test/propagation-sources.py` fails the stage on a propagating mount from a link. The stage reads the units' text and could not catch this before.
- **docs:** #572 `stormcert-forge-trust` needs no `--crl-url` (stormcert#124 derives it from the claim); comment corrected.
- **docs:** #804: docs/SPEED.md, where boot, install, container and VM start time goes per machine type on 12.58-12.61, 18 ranked fixes with their issues, targets per machine type; tools/speed/tables.py makes its tables from stormcentral's metrics.
- **feat:** #803 the units for in-place updates (stormupdate#38): the release bound `rshared`, `/etc/stormblock` read-only, readers `rslave` (stormcluster, stormoptions, the kubelet's `/pallets` and `/hostroot`, stormcert's `/pallets`), `runs-from=` on the rootless tasks, a static-pod task waits 5 s after removing its manifest, stormupdate's CRD re-copied. Stage checks.
- **feat:** #802 admin login, stormcos's part: `docs/ADMIN-LOGIN.md` (the contract), `89-storm-users.yaml` (`storm-users/admin` → `cluster-admin`), the console's optional read-only bind of the install's directory, stage checks. Nothing signs in yet.
- **docs:** #568 closed: the `KernelImageAvailable` condition is on a live 12.61-flowsdn Node, no 403.
- **docs:** #665 arm64 port: pallet loader filed as stormuefi#69, table on the hardware page updated.
- **docs:** #660 measured from hardware consoles: most of the kernel phase is serial output at 115200; `loglevel=3` waits on one blade boot.
- **test:** #497 `engine-tls.sh` shows CN stormcentral past the admin gate on a destructive verb, and another forge CN refused.
- **feat:** #486 `stormcert-forge-enroll` on every node: the node's forge client, long-running, kept state dir, idle while there is no forge; system-data bound optionally into the `stormcert` unit; stage check.
- **feat:** #490 the forge server's roles and bearer (`84-forge-signer.yaml`, `kube-system/stormcert-forge`, its token mint), checked by the stage. `[forge]` itself is **not** set: 5f715fc set it and its own stage failed, because stormcert exits at start with no apiserver, before writing the CRL the apiserver waits for. The stage now refuses `[forge]` until stormcert is fixed.
- **feat:** #497 the engine's config names forge's CA and CRL from tier-0 and `tls_admin_subjects = ["stormcentral"]`. Nothing changes on a node until forge's CRL reaches it (stormcert#124); `deploy/test/engine-tls.sh` covers absent files, CN stormcentral, another CN and a revocation.
- **docs:** #646 closed on 12.61's pve numbers (one init container, stale CNI config gone); what's left is on rustkube-node#293 and stormcos-cilium#38.
- **docs:** #596 closed on 12.58's pve numbers; 12.61's new 5 s in the engine handover filed as stormblock#538.
- **docs:** #802 work plan: admin login's components mapped, where the password is minted asked of the owner; nothing built yet.
- **test:** #320 the apiserver stage checks the minted `stormconsole-client` pair as vmimages will read it: a client certificate of the node CA, subject CN stormconsole only, the user `89-vmimages-console.yaml` grants. SECURITY.md's 9099 row brought up to date (no shared token; the callers are the console, the test container and people, not the kubelet).
- **feat:** #371 every stormd unit binds tier-0 at /data/stormcert and /run/stormblock (cadvisor, stormlb, stormvm, stormimds, stormoptions, minismbd were missing one or both), checked by `deploy/test/stormd-units.py`. `STORMD_API_TLS` (off) puts the node pair and client CAs in stormcert's and the kubelet's `[api]`; `deploy/test/stormd-tls.sh` runs a first boot through the golden's own stormd and mints.
- **docs:** #371 status: stormd exits at start on a missing TLS pair, and stormcert's stormd mints that pair, so TLS can't be turned on until stormd#71. SECURITY.md's stormd row names the two ports that still exist (9082, 9085).

### 2026-11-05
- **fix:** #668 hubble-relay and the Cilium L2 policy carried no addon mode, so a flavour switch would never prune them (rustkube#236 prunes Reconcile objects only). Both say Reconcile; `deploy/test/flavour-prune.py`, in the apiserver stage, requires it of every flavour-only object except CRDs.

### 2026-11-04
- **docs:** #374 status: the engine half of step 4 verified on a VM (no node yet); `kube-root-ca.crt` read to be the node CA; what is left named on the issue.
- **feat:** #374 the engine's config names stormcert's pair and the node CA with `tls_mode = "optional"` (plain and TLS on :9090 while callers move) and `boot_listen = "0.0.0.0:9089"` (plain boot verbs). `deploy/test/engine-tls.sh`, in the stormblock stage, runs the golden's binary on the golden's config: starts with no pair, takes one with no restart.
- **docs:** #774 work plan: the N+1 compose and keeping pvetest1 on 12.61 are the master's; state recorded on the issue. No code change.

### 2026-11-03
- **docs:** #661 the kernel-ark request checked before sending: path is `fedora/generic/x86`, x86 only (RHEL does not set it on aarch64), and the upstream number replaced by one from e44431498f5f (BOOT-TIMING.md). Waits on the owner's MR.
- **feat:** #374 the engine's serving pair: `stormcert-serving-stormblock` mints `stormblock.crt`/`.key` in tier-0 (stage check). Nothing uses it yet: the owner chose a plain boot-only port beside TLS on :9090 (stormblock#524, #525, #483, stormbootx#183, stormcentral#1173, one issue per caller).
- **chore:** #767 kernel → 7.2.15-200.fc44: qemu and passt still stage (VM stage ONLY="qemu passt" PASS at 2d33ad1; their recipes read no KERNEL, the wave restages them). No code change.
- **test:** #523 `deploy/test/fastetcd-large-db.sh fill|size|clean <node> [MB]`: fills a node's fastetcd to N MiB in use through its own API (random ConfigMaps, live keys) for the large-DB reboot test; stand-in test `fastetcd-large-db-test.sh` (PASS at 92d11c9). The pve step is stormcentral#1169.
- **feat:** #525 the console's node health page: its unit binds `/run/stormpump` read-only (PID 1's `health.json`), ahead of its read-write `health.d`, and system-data read-only and optional at `/system-data` (API history, stormconsole#121/#123). Stage check covers both and the order. API-HEALTH, SYSTEM-DATA.
- **docs:** #458 stormcert's health.d ENOENT is stormd's: concurrent probes race on one `<file>.tmp` (filed stormd#69).
- **docs:** #545 12.58's boot-log review: every unexplained kind is explained (stormcos_qa 642d156, 13 issues filed).
- **docs:** #600 waits on stormblock#520 (`[fabric] peers_from = "kubernetes"`, the owner's choice) and #374.
- **test:** #271 the forge peer: registry unit comment (sbregistry finds forge from /etc/registry/forge-url, else /run/stormblock/forge/url; no replication.json), stage check that both binds stay and no SBREGISTRY_FORGE*/REPLICATION_FILE overrides them; INSTALL-CONFIG `forge.url` row, FORGE.md.
- **docs:** CLUSTER.md stormfn row says "image", not "golden" (user-words guard).
- **docs:** #668 (flavour switch over kept data): filed rustkube#299 (the applier reads the Reconcile mode only from annotations; 22 stormcos manifests use the upstream label) and flowsdn#388 (its manifests carry no mode). Waits on rustkube#236 + both. No code change here.

### 2026-11-02
- **docs:** `docs/marketing/stormcos-in-depth.pdf` and `.pptx`: the StormCOS In Depth marketing deck (32 slides: thin volumes and copy-on-write, Rust, the kernel, offline first, boot and zeroboot, storage, flowsdn, clusters as day 2, serverless and microVMs)
- **chore:** #695 kernel → 7.2.14-200.fc44: passt still stages (VM stage ONLY=passt PASS at 405e015; its recipe reads no KERNEL, the wave restages it). No code change.

### 2026-10-30
- **docs:** docs refreshed from the code since 10-23: goldens.md `GOLDEN_ARCH` (aarch64 kernel set, #666), CLUSTER.md CSR signers + stormfn identity rows (#286, #636), ENROLLMENT.md where the stormcos half stands (#486/#490), CLAUDE.md status line

### 2026-10-29
- **docs:** #662 mTHP trial planned with #660's A/B installs; hugepage-backed VMs have no pool (stormcos reserves none), a per-machine choice for later
- **feat:** the apiserver refuses revoked node certificates (#481, stormcert#61): `--client-crl-file client.crl,crl/root.crl`, forge-trust `--node-crl` (so an empty node-CA CRL never shadows the real one), stormcert `apiserver-enforces = true`; the stage checks the server writes `crl/root.crl` at start
- **feat:** stormgit (stormfn's git server) carried as an optional image member, mounted at `/p/stormgit`, not started, as nextnfs (#638)
- **docs:** BOOT-TIMING.md: Fedora's kernel builds struct pages single-threaded, measured at 472–481 ms on 64 GiB X9s and 871 ms on 128 GiB server8 (~6.8 ms/GiB); the Fedora request for CONFIG_DEFERRED_STRUCT_PAGE_INIT is drafted on #661
- **docs:** FORGE.md: the new forge is the incoming EPYC machine (owner, 2026-10-28), not a pve VM; it waits on that machine, everything else is in place (#187)
- **docs:** #176 the ServiceAccount pair as cluster material: stormcluster#38 and rustkube#223 are built; the apiserver re-reading the files under a running master is rustkube#298 (CLUSTER.md)
- **feat:** stormcluster's unit binds PID 1's request directory (`/run/stormpump/requests`, stormpump#71), so a release can reboot into stormblock's erase-once ticket (stormblock#291, stormcluster#21); CLUSTER.md says leaving is a reboot (#659)
- **fix:** stormcluster's ClusterRole may patch `nodes/status`, so its KernelImageAvailable condition (stormcluster#47) reaches the Node instead of a 403 every pass (#568)
- **docs:** #668 flavour switch over kept data: the fix is rustkube#236 (prune Reconcile objects whose manifest left manifests.d); stormcos already labels every add-on object
- **feat:** the kernel set builds for aarch64 (#666): `GOLDEN_ARCH=aarch64` fetches Fedora's signed aarch64 kernel (mirrors → archive → Koji, as x86_64) and the firmware, prints `@@ARCH aarch64`, checks `kernel-requirements-aarch64.txt` (the Orion O6N: CIX SoC, ACPI/EFI, SCMI, r8169, NVMe/TCP); other goldens and the initramfs are refused for aarch64 by name; the harness checks every module is an aarch64 ELF
- **feat:** stormcert's external CSR signer is on (#286): `/etc/stormcert-server.toml` signs `kube-apiserver-client` (the test runner's pairs, stormcentral#464), `kube-apiserver-client-kubelet` and `kubelet-serving` with the node CA; `stormcert-signer` identity + `84-csr-signer.yaml`; the controller-manager leaves those signerNames (`--csr-external-signer-names`); stage checks start the server from the golden's own config
- **feat:** stormfn's cluster identity ships in the apiserver golden: `98-stormfn.yaml` (stormfn's RBAC), `stormcert-sa-stormfn` → tier-0 `stormfn.token`, stage check; the image members wait for its service golden (#636)
- **docs:** #250 status: storage-admin model built; engine enforcement (#368) waits on stormcos_qa#79 reading the node's engine audit.log
- **docs:** SCALE.md re-measured on stormblock v23.2.0 (#93): shelf restart 22 min → 3.5 s, formatted floor 129 → 1.2 MiB/PiB, mirror degrades instead of EIO, ext4 to 64 TiB clean in the engine; writing files into a 256 TiB clone corrupts it (stormblock#512)
- **test:** pb-scale pins stormblock v23.2.0, `FS_DRIVE` for drive-size filesystems, fsck before and after the writes, ok only when clean (#93)
- **docs:** #678 kernel set → 7.2.13-200.fc44: passt and qemu need no change; both staged on a build VM at ad83660
- **docs:** #677 kernel set → 7.2.11-200.fc44: gpu, misc and passt need no change; all staged on a build VM at b64f0a1 (kernel from Fedora's updates archive, mirrors had dropped it)

### 2026-10-28
- **perf:** cilium agent's six init containers are one (`cilium-init`, the chart's steps in order): one root clone and mount instead of six, 15–30 s each on server1's SMR disk; copied verbatim from stormcos-cilium@a1801f2 (#664)
- **docs:** #490 forge-side enrolment wiring waits on stormcert#81 (bootstrap token + forge trust to the engine); what stormcos adds after it is on the issue
- **fix:** the `stormcert` unit binds the host's /run/stormblock read-only, so stormcert-forge-trust finds forge's CA in /run/stormblock/forge after a claim (#572 assumed it; the container's own /run had none) and forge-enroll can read forge's trust there; stage check (#486)
- **docs:** #372 closed: the 11.89 VM-probe regression is gone (Dell 12.37 VM in 1.0 s; pve 12.58 in 0.2 s); slow import under flow-over stays stormblock#330
- **docs:** #673 12.57's update-stage timeout is stormupdate's quorum gate reading fastetcd's mTLS :2379 over plain HTTP (stormupdate#19); the update and catalog tokens (#604, #656) worked
- **docs:** #129 verified and closed: fresh 12.58 installs (both flavors) take Fedora 44 from forge (`CloudImage.status.source: forge`), only Fedora by default, and start a VM in 0.2 s
- **docs:** HW-RADXA-ORION-O6N.md: the arm64 port's pieces and their issues, the scope (NVMe, r8169, xHCI in; USB-C not depended on; GPU/NPU later), the owner's first board step; UFS dropped in hardware v1.20 (#665)
- **docs:** #626 12.55 server1 reboot analysed: 10 of its ~17 min are fastetcd's first start, killed by the startup probe mid-repair (fastetcd before 1.36.1 kept :2381 closed while starting); fixed by fastetcd v1.37.0 (quick-repair commits, /livez while starting), which the static pod's probes already fit
- **docs:** #664 the cilium agent's six init containers (a root clone each) fold in stormcos-cilium's render: waits on stormcos-cilium#39
- **feat:** the fastetcd golden ships with a stormpump from golden-stormpump-b954ec5b4ade on (`@@SHIPS_WITH`): its empty `FASTETCD_INITIAL_CLUSTER` default needs the placer that allows it, so compose never pairs it with an older stormpump (#635)
- **test:** the stage check waits for fastetcd's `/readyz` before probing :2379; since fastetcd#176 :2381 answers while the member is still starting (#674)
- **docs:** HW-RADXA-ORION-O6N.md — port research for the Radxa Orion O6N
  (CIX P1/Sky1): UEFI+ACPI boot (PXE/TFTP broken in firmware → UEFI HTTP
  boot or boot-from-NVMe), generic arm64 kernel ≥6.17 suffices headless,
  driver/CONFIG fragment, open hardware-verification items.
- **docs:** #626 status: server1's reboot failure (cilium-agent 0/1) is now stormblock#502 and rustkube-node#293; nothing to change in stormcos
- **docs:** #658 kernel set → 7.2.10-200.fc44: passt needs no change (same fc44 release, its recipe reads no KERNEL); passt 0^20261002.gcba3570-1.fc44 verified staging on a build VM at 4a84e98; the wave restages it for the new n-v-r

### 2026-10-22
- **docs:** #656 stormupdate's catalog token: in the unit it is /etc/stormupdate/install/catalog-token (the bound /state/config/stormupdate); registry line for the master; INSTALL-CONFIG rows; catalog URL file = stormupdate#27
- **docs:** #548 verified on fresh pve installs: every service with `wait_for_files` waits for its stormcert files on first boot instead of exiting and restarting; closed

### 2026-10-21
- **feat:** fastetcd's raft timing settable per node through env.d (`FASTETCD_HEARTBEAT_INTERVAL`, `FASTETCD_ELECTION_TIMEOUT`, defaults 250/1000 as fastetcd's), so an HDD/SMR master can run 1000/5000 until fastetcd#167; backups sized against retention: `FASTETCD_BACKUP_RETAIN=2` and a 3G `fastetcd-backup` (3 copies of a store up to its 1G data volume at the peak; was 4 in 2G) (#648)
- **docs:** #647: lazy attach of the optional servers filed as rustkube-node#294; the -logs volumes' fate asked of the owner (#647)
- **fix:** the qemu golden carries only the modules stormvm uses (`QEMU_MODULES`: the four displays + ui-opengl + ui-spice-core), traced the same way; the rebuilt build VM's full qemu took it to 40 modules / 230 packages / 218 MB, over its 112M (#651)
- **docs:** #637 routed: each NIC's MTU in the boot log (stormpump#184) and as a metric (cadvisor#29); stormcos adds the metrics row after (#637)
- **fix:** last boot's Cilium CNI config no longer survives into the next boot: a `cni-stale-config` one-shot in the rustkube-node golden (stormd's rm applet) removes `/etc/cni/net.d/05-cilium.conflist` before the kubelet starts, so the kubelet waits for the agent to write it when ready instead of sending pods to cilium-cni with no agent (veth 'file exists' ×17, coredns +18 s on pvetest1); stage check runs the applet (#646)
- **feat:** fastetcd's membership from env.d (#635, stormcluster#21): `FASTETCD_NAME`, `FASTETCD_INITIAL_CLUSTER`, `FASTETCD_INITIAL_CLUSTER_STATE` join `FASTETCD_DATA_DIR` in its `env_default` (defaults `default`, empty, `new`: an SNO unchanged), so the static pod's placer fills them; static-pod.sh allows an empty value where the default is empty and `[` `]` for IPv6 peer URLs; placer test (SNO defaults, a join, IPv6) and stage check; STATIC-PODS.md, CLUSTER.md
- **docs:** #626 on 12.40: the cilium golden is refused after a fresh clone of it is deleted; filed stormblock#487 (P0) and stormpump#181 (#626)
- **feat:** stormupdate's update token: the stormupdate unit binds `/state/config/stormupdate` (stormpump#168 writes `update-token` there from install-config) read-only at `/etc/stormupdate/install`; stage check; INSTALL-CONFIG.md. stormupdate reads it once its registry entry sets `[api] update_token_file`; delivery to test machines is stormcentral#1072 (#604)
- **docs:** #497 re-blocked: engine TLS (#374), stormblock#483 (filed: a missing configured TLS file stops the engine) and stormcert#124 come first (#497)
- **docs:** #626 routed: server1's failed 12.37 install (cilium agent 12.5 min late after the reboot) is stormblock clones stalling on I/O (stormblock#475) and late init-container exits (rustkube-node#285, filed); not Cilium's config (#626)
- **feat:** the apiserver's client trust from `stormcert-agent forge-trust` (stormcert#118): a `stormcert-forge-trust` process in the apiserver golden (before the apiserver, after init) keeps forge's CA and writes `client-ca.crt` (node CA, plus forge's CA only while its current CRL is held) and `client.crl` (always present); the apiserver takes `--client-ca-file client-ca.crt --client-crl-file client.crl`. Stage check runs it with no forge and with a seeded forge CA (kept, not trusted without its CRL). forge's CRL URL is not known on a node yet, so forge's certificates stay refused (#572)
- **docs:** goldens.md says how qemu and passt follow a kernel move (stormcentral's stage key carries the n-v-r; the wave restages them; same-release kernels change no package). qemu 10.2.2-1.fc44 and passt 0^20261002 verified staging on a build VM for the 7.2.9-200.fc44 set (#630)
- **docs:** #626 diagnosis in the work plan: the Dell's 12.37 warm claim stall is inside the cilium CNI plugin while the claim's ublk device is added (no code change; root sampling on the node is next) (#626)

### 2026-10-19
- **docs:** CLUSTER.md's snapshot-controller row said golden where users read (user-words, #357's line) (#619)
- **fix:** snapshot-controller never started on 12.36 (CreateContainerError: no Entrypoint): a pinned golden carries no image config, so 93-snapshot-controller.yaml names `/snapshot-controller`; deploy/test/pinned-commands.py fails any container on a pinned image without a command, run by the apiserver stage (#619)

### 2026-10-18
- **chore:** CSI sidecars imported as pinned goldens (fstemplate-img-<digest>-root-raw), digests = pins (#536)
- **feat:** the CSI snapshot controller: 93-snapshot-controller.yaml in the apiserver golden (from deploy/pending), the pinned image as an image member mounted at /pallets/snapshot-controller; stormpump and the apiserver ship with fstemplate-img-d1ab1b095eb8-root-raw; stage checks (#357)
- **feat:** rocketsmbd and smbop (its operator) in the image the same way: optional mounts at /pallets/rocketsmbd and /pallets/smbop, nothing in boot.d, registry `start = false`; stage check covers all four (#390)
- **feat:** nextnfs and nfsop (its operator) in the image, carried, not started: system-slab members mounted optionally at /pallets/nextnfs and /pallets/nfsop (`[mounts] optional`), nothing in boot.d, registry `start = false`; stage check (#140)
- **docs:** OPTIONS.md: how an option's goldens sit in the image; stale rows (#346, stormcentral#81) marked done (#140)
- **fix:** check-image-spec.py knew no `[mounts]` section (#259), so it failed on image.toml and on every `add-component.py --write` (#57)
- **docs:** BOOT.md: stormcentral's compose labels the kernel pallet from its kernel too (#57, stormcentral#219)

### 2026-10-17
- **feat:** #456 stormdrive's unit binds system-data (`/run/stormblock/system-data`) read-write at `/system-data` with stormpump#172's `optional`, so drive history and assets are kept and a diskless boot still starts stormdrive; stage check (also that the golden's own PID 1 knows optional mounts). SYSTEM-DATA.md updated.
- **docs:** #456 SYSTEM-DATA.md: system-data is at `/run/stormblock/system-data` (stormblock#355, absent on diskless boots); who sees it how. Filed stormpump#172 (P0, `mount … optional`, so stormdrive's bind survives a diskless boot); stormpump#138 raised to P0; stormconsole#121 told the path.
- **fix:** #548 first-boot services wait for their stormcert files instead of exiting: registry `wait_for_files` (stormcentral#798) set for stormdrive (+ its serving `.crt`), stormstorage, stormupdate, vmimages and stormlb, beside stormcluster's and stormdrive's from #798; BOOT-TIMING.md lists them. Ships with each service's next golden.
- **docs:** INSTALL-CONFIG.md: `stormupdate.updateToken`, the per-node update bearer delivered at every install, and test machines' install-config from forge (#604; storminstall#21, stormpump#168, stormblock#459).
- **feat:** #536 the five CSI sidecars stormblock-csi runs by golden name are pinned by linux/amd64 child digest with their upstream records (csi-provisioner v5.1.0, csi-attacher v4.8.0, csi-resizer v1.13.2, csi-node-driver-registrar v2.13.0, csi-snapshotter v8.6.0) and registered as optional pinned components; docs/STORAGE-TIERS.md.
- **feat:** #357 snapshot-controller v8.6.0 pinned by its linux/amd64 child digest (`sha256:d1ab1b09…`; the index is `81e79f20…`) with its upstream record, and registered as a pinned component (stormcentral#272). Its manifest (external-snapshotter's own RBAC and Deployment, image `/pallets/snapshot-controller`, control-plane and storage tolerations) waits in `deploy/pending/` until the golden is imported, then ships with the image member, mount and stormpump's ships-with in one commit.
- **docs:** consistency pass #4 (#65): 483 docs in 58 repos since 10-09 checked against the other components' code; 31 issues filed and prioritised, 3 comments; ours are #598 (RaidSet CRD lacks `spec.pi`) and #599 (docs).
- **docs:** refreshed from the code since 10-09: BOOT.md's boot.d table (sshd and ssh-keys units, console-tty1–4, static-pod tasks, 60-stormraid, 65-stormbootx-stick) and the `stormcos.console=shell` gate; SECURITY.md's :22 row; README status.

### 2026-10-17
- **feat:** #256 the registry gets install-config's pull secret: binds `/state/config/registry/` read-only at `/etc/registry` (an empty directory every registry image has, so no pairing) with `SBREGISTRY_UPSTREAM_AUTH_FILE`; nothing else of `/state/config`. stormimds' default keys wait on stormpump#165 (`ssh/` made every boot); the console's install-token sign-in waits on stormcentral#807 (it turns :9094's authentication on, #200).

### 2026-10-15
- **fix:** #589's new check (every modules-load name is a module or built in) found `nfnetlink`, which printed "kernel module nfnetlink is not in modules.dep" on every boot: removed (nf_tables loads it as a dependency, or it is built in).
- **feat:** #589 every node keeps its stormbootx boot stick current: the `stormbootx-stick` image member (stormbootx#151) run by host task `65-stormbootx-stick` (`deploy/node/stormbootx-stick.sh`) once the network is up and then daily; `usb_storage`, `uas`, `vfat` and charsets loaded at boot; kernel requirements for them; stormpump ships with the member. Stage checks: the wrapper under the golden's busybox and PATH, every modules-load name a module or built in.
- **perf:** #596 the control plane's static pods probe startup every 1 s × 600 (was 10 s × 60; the same 10-minute ceiling) and readiness every 2 s: on 12.30 every probe passed one full period (~10 s) after its component was answering.

### 2026-10-14
- **feat:** #557 `storage-user` gets `delete` (owner 2026-10-13: a storage-user may remove what it created): the engine reviews a delete as `delete` only on objects the caller created and as `destroy` otherwise (stormblock#422, in every engine since golden-stormblock-12891c0025b2). storage-rbac.sh: delete allowed, destroy and wildcards refused.
- **fix:** #565 passt.avx2 carried beside passt; the stormpump recipe's `@@SHIPS_WITH` names passt (its mount list requires /p/passt). cmdline-fits counts static pods' hostPaths as registered (it failed since #559) and keeps the three unused control-plane logs volumes for pre-#559 stormpumps until #592. Goldens: passt-9e2de31d398a, stormpump-0f778f244857.
- **feat:** #565 a `passt` image member at /pallets/passt (usr/bin/passt, its libc closure and loader in lib64), Fedora's build traced to signed packages like qemu (`qemu-provenance.sh` with `PROV_MEMBER=passt`), for stormvm's `pod:passt` helper; stage check runs it through its own loader.
- **docs:** #518 decided (owner): must-gather is its own component, glennswest/stormgather; docs/SYSTEM-DATA.md says how debug data leaves a node (PID 1 seals a crash at the next boot, must-gather collects and may delete after, the forge collects at a site, the customer submits the bundle).
- **fix:** #582 the four Cilium Secret writers start only once the apiserver listens: after stormcert-renew (stormd starts in order, and a waiting process holds back every later one), behind `apiserver-listening` (stormd's `sleep` applet with a tcp :6443 ready_probe). They failed 3–6 times per boot with "Connection refused" (12.27, up to 172 console lines on server1). On flowsdn they were never running: the lines in pvetest2's report were pvetest1's journal. stormcert's report-only `fastetcd-readyz` uses :2381/readyz (12.29: "API probe cannot be set up", its client pair is minted after stormd starts).
- **fix:** #578 the modules golden leaves the firmware subdirectories bound for gpu/misc (intel/iwlwifi) out while copying instead of pruning after: intel/ overflowed 7.2.8's modules golden on the platform. Koji's signed path uses the key's short id; `KERNEL_SKIP` test hook; `ONLY=kernel-rpms` alone stops after the RPMs golden. golden-modules/gpu/misc-55f580e5cf02 (7.2.8-200.fc44, from Fedora's updates archive).
- **fix:** #578 (P0) a pinned kernel's RPMs come from, in order: the `kernel-rpms` input golden (`$STAGE_IN/kernel-rpms/<nvr>`), the mirrors, Fedora's updates archive, Koji's signed copies; every RPM checked against the release key, the source said in the log. `ONLY=kernel-rpms KERNEL=<nvr>` stages the verified kernel and firmware RPMs as their own golden. Input wiring and the 10-day kernel policy are stormcentral#897/#898.
- **fix:** #587 (P0, 12.28: `static-pod: mkdir: not found`, no control plane on either pve machine) deploy/node/static-pod.sh calls every tool as `$bb <tool>`: PID 1's root has busybox and no applet links. The stormpump stage now runs the static-pod and boot-ok tests with the golden's own busybox and a PATH of only what the golden carries, failing on any "not found" (the #579 check saw argv[0] only).
- **feat:** #572 ClusterRole and binding `stormcentral:checks` (99-stormcentral-checks.yaml): stormcentral's forge-CA client certificate's group gets exactly its checks' rights (stormcentral's list on #76), nothing that grants or reads secrets; stage check. The apiserver's trust of forge's CA (client-CA bundle and CRL) waits on stormcert#118.
- **build:** #559 the stormpump recipe prints `@@SHIPS_WITH stormpump …` (the four control-plane goldens and rustkube-node at >= their -1b0d074fdf66), and `component ships-with` records the same on golden-stormpump-ec92e3a5ee7f and -1b0d074fdf66: compose refuses a release that splits them.
- **fix:** #584 (P0, 12.27 on pve: three power cuts in a boot's first 5 minutes left `tries=0 ok=0`, "nothing eligible to boot") boot-ok marks the booted pallet successful as soon as the engine is healthy and the apiserver answers (stormd's health.d states: `namespace-default` or the kubelet's `pods`), not after 300 s; 300 s of engine health stays the fallback. Loader half: stormuefi#65 (boot the best pallet anyway at 0 candidates).
- **feat:** #559 (owner #556 (C)) the control plane runs as kubelet static pods: fastetcd, kube-apiserver, kube-controller-manager and kube-scheduler, with Kubernetes startup/liveness/readiness probes and no stormd restarts. Each golden generates its pod from its own stormd config (`deploy/static-pods/gen-static-pod.py`, image `/pallets/<golden>`); boot.d's four specs become tasks (`deploy/node/static-pod.sh`) that place the manifest in `/run/kubernetes/manifests` with env.d values and remove it on stop, so `roles=` and env.d keep working. stormcert (every mint, its server, renew, the Cilium writers) stays a stormd unit, `stormcert` (the kubelet needs its pairs before it runs any pod), from the apiserver golden's `stormcert.toml`, and reports the four APIs without acting on them. Ship stormpump with all four goldens; docs/STATIC-PODS.md.
- **fix:** #579 (P0, 12.25: fastetcd crash-looped, no etcd peer pair) #327's Cilium Secret writers ran /bin/sh, which the apiserver golden does not have: stormd's start failed there and every later process never ran. They now run stormcert-agent directly with `k8s-secret --only-if-exists /pallets/cilium/usr` (stormcert 3a6fc7a), just before stormcert-renew; a new stage check requires every stormd process's program to be in its golden.

### 2026-10-13
- **feat:** #559 the apiserver golden generates its static pods from its own stormd config (deploy/static-pods/gen-apiserver-pods.py): stormcert (init = every stormcert one-shot in order, then server, renew, cilium-secrets) and kube-apiserver (waits for its tier-0 files); not used until the switch release.
- **docs:** #559 docs/STATIC-PODS.md (the control plane as kubelet static pods: what exists, the manifests, the apiserver golden's split, the switch); kube-controller-manager and kube-scheduler static pod manifests drafted beside fastetcd's.
- **fix:** #560 timesync: no duplicate NTP peer (time.cloudflare.com is 162.159.200.1), and busybox ntpd's per-reply "timed out waiting for" lines are dropped unless a server never answered (reach 0x00).
- **feat:** #327 Cilium's TLS Secrets: the apiserver golden writes hubble-server-certs, hubble-metrics-server-certs, cilium-operator-metrics-certs and hubble-relay-client-certs from the node CA's pairs (stormcert-agent k8s-secret, refreshed on renew), as kube-system/cilium-certs (59-cilium-certs.yaml), cilium only. The 4240/9964 firewall moves to the eBPF host firewall, #558.
- **feat:** #559 phase 2 drafted: deploy/static-pods/fastetcd.yaml (the same program and flags, NODE_IP from the downward API, a 10-minute startupProbe ahead of liveness/readiness on :2381) and deploy/test/static-pods.sh; not installed until the switch release.
- **feat:** #559 phase 1: the kubelet takes static pods from /etc/kubernetes/manifests, the stormpump golden's (bound in read-only, empty until the control plane moves there); the comment that said its ready_probe made it wait for the apiserver is corrected (a ready_probe gates only dependents).
- **docs:** #556 decided by the owner (static pods): the control plane moves under the kubelet as static pods, tracked as #559.
- **fix:** #547 (12.19: still two sshds after a reboot) the sshd unit runs deploy/node/sshd-unit.sh, which waits while another process holds :22 instead of failing every 10 s (the node reaches all-workloads-ready), then execs sshd; the :22 holder report names its parent and cgroup. Cause under investigation: rustkube-node#249 (the kubelet re-starting stormpump:// asset pods after a reboot?).
- **feat:** #529 stormcluster gets the kernel's module tables read-only at /usr/lib/modules (volume hostmods = /usr/lib/kernel/lib/modules), for its offer of the optional kernel images (stormcluster#47, #276); root-writes skips volume paths inside a mounted volume.
- **fix:** #554 (P0) tlshd never started on 12.18 (exec ENOENT): its unit execs /usr/bin/tlshd, where ktls-utils installs it, with `logs combined`; new deploy/test/bootd-exec.py (run by the stage) fails when a boot.d unit's program is not in the image it runs in.
- **fix:** #547 one sshd: console-login no longer starts its own beside the sshd unit (on pvetest2's 12.16-flowsdn second boot they raced for :22 and the unsupervised one won; the unit then failed every 10 s). The ssh-keys reporter no longer prints a missing-token error before its first mint (#545).
- **feat:** #493 forge reads boot overrides from the node's own stormipmi: `STORMBLOCK_BOOT_OVERRIDE_URL=http://127.0.0.1:9097` in the engine's unit (stormblock#354); FORGE.md.
- **docs:** #62 closed: one component, one golden. rustkube, stormcert and rustkube-node are `special` with no `binaries` golden (stormcentral#626); fedora's CLIs come from their own goldens (32fcdb4); image.toml's cni-bin comments brought up to #495.
- **test:** #60 closed: the node login's sc reaches the apiserver as node-admin with only the node CA trusted (stormcos_qa#59 live on C2NR0Q2; check-sc-login at head).
- **fix:** #545 clean console, stormcos's lines: sshd config drops `UsePAM no` (#549); coldplug no longer asks for the sound drivers the server image leaves out (#551, modprobe blacklist); stormraid waits for its stormcert CA and token (#548); the ssh-keys reporter publishes which process holds :22 (#547). stormcentral#798 (wait_for_files for stormcluster/stormdrive) and stormblock#417 (default advertised_addr, #550) filed.
- **fix:** #543 (12.16) cadvisor binds the host's /sys/fs/cgroup read-only (#520); the fedora unit claims no terminal (its stealing claim on /dev/console took tty1 from console-tty1 where the console is a VT, EPERM); root-writes checks every boot.d volume on the read-only root has its directory in the golden.
- **feat:** #458 every container that runs stormd reaches PID 1's API health summary: `[api_health] state_file = "/run/stormpump/health.d/<container>.json"` in the stage-built stormd configs (fastetcd, apiserver, controller-manager, scheduler, kubelet; and the service stand-in), and all 19 stormd units bind /run/stormpump/health.d read-write (volume `sphealth`). Stage checks for both.

### 2026-10-10
- **feat:** #519 the NFSv4.1 client for shared claims (nextnfs-operator#17): kernel requirements NFS_FS/NFS_V4/SUNRPC/NET_HANDSHAKE/TLS (NFSv4.1 checked in nfsv4.ko: 7.2 has no NFS_V4_1 option), `nfs nfsv4 tls` loaded at boot, and tlshd (ktls-utils in the fedora image, /etc/tlshd.conf trusting the node CA) as a host-network boot.d unit for RPC-over-TLS. No mount helper (the plugin uses mount(2)), no NFS server on the host.
- **feat:** #369 stormdrive's Drive, DriveOperation and DrivePolicy CRDs (82-stormdrive-crds.yaml, from stormdrive v0.31.0, with DriveOperation's `protection`) and its controller role (83-stormdrive.yaml) in the apiserver image; storage-rbac.sh judges controllers by their writes (stormdrive may delete its own Drive objects); registry `controller = true`.
- **fix:** #523 no stormd liveness anywhere in the goldens (owner: liveness is Kubernetes'): the four `[process.liveness]` tables (fastetcd, apiserver, controller-manager/scheduler, the service stand-in) are gone. stormd ignored them since stormd#48, and the control plane runs as stormd processes, not kubelet pods, so nothing kills a fastetcd opening a large store. `ready_probe` stays (it only holds dependents). The stage check now fails on any stormd liveness on the control plane.
- **feat:** #521 ssh keys on every node: sshd is a boot.d unit of its own (restarted by PID 1; console-login starts one only for an older stormpump), and `deploy/node/ssh-keys-report.sh` publishes each node's baked and install-config key fingerprints and sshd's state as ConfigMap kube-system/ssh-keys-<node> (98-ssh-keys.yaml, its own token). Stage checks and `deploy/test/ssh-keys-report.sh`. stormpump#151 (never drop a key silently) and stormcos_qa#66 (short check) filed at P0.
- **test:** #483 closed: its bastion stage predates #269 (the profile is refused now); the rest passes at head.
- **test:** #480 closed: a platform stage without its stormd input (stormcentral#549), not stormcos.
- **test:** #491 closed: the #488 StorageClass check opened manifests.d's links into /pallets (fixed 8ac599f); passes at head.
- **test:** #496 closed: the #270 one-shot check did not know fastetcd's peer mint (fixed bce91ce); `ONLY="fastetcd rustkube-apiserver"` passes at head.
- **test:** #499 closed: the stormraid stage check matched words in the script's comments (fixed bfc123b); passes at head.
- **test:** #501 closed: a stage check's `listing | grep -q` died of SIGPIPE under pipefail and reported boot-ok missing (fixed 22b04aa); stormpump stages pass at head.
- **fix:** #502 a stage build asked for a service golden (built by stormcentral) now says so, instead of dying on `cd: …/no-source/<name>`.
- **test:** #510 closed: the build failure was an over-broad cni-plugins script check in my own #495 run (fixed a662f6a, removed 3ca1af8); stage with cni-bin passes at faca537 on a build VM.
- **fix:** #470 the root is read-only again (`ro`; goldens stormpump, rustkube-apiserver, cni-netd, flowsdn-state -8bc3fdde212b): the network agents get volumes of their own (`cni-netd` at /etc/cni/net.d, `flowsdn-state` at /var/lib/flowsdn on flowsdn), the golden makes every mount point again, and the apiserver's network links resolve through a directory inside the network's golden (/pallets/cilium/usr, /pallets/flowsdn/manifests), so an empty mount point applies nothing. New `deploy/test/root-writes.sh`, also run by the stage check: fails on any hostPath or writable boot.d volume on the root, in both flavors.
- **test:** #44 verified: a keep-data reinstall of 12.13-flowsdn over pvetest2 keeps the node CA, the SA signing key and fastetcd data (`identity-survives.sh compare` PASS).
- **fix:** the fedora golden's key names the fedora-base recipe it clones: a change in fedora-base (#218's console-vt) left fedora "unchanged", so golden-fedora-97cea6f80bae never carried console-vt
- **fix:** the VGA console's tty1–tty4 are banner only (#218, master): no `stormcos.console=shell` shell there, since a console shell belongs to the tainted debug mode (stormcluster#44) and config is never on the command line (#456); the gate, for the serial console too, is #513
- **feat:** the VGA console's tty1–tty4 (#218, owner (A)): `console-vt` in the fedora golden shows PID 1's banner (`/run/stormpump/issue`, redrawn on change) and "no console login; use the console at :9094, or sc", or with `stormcos.console=shell` the serial console's autologin shell; four `console-ttyN` specs (`tty ttyN`) in boot.d 20-fedora; deploy/test/console-vt.sh + stage check; BOOT.md
- **chore:** `.github/workflows/ci.yml` removed (#126): nothing builds on GitHub (Actions disabled since 2026-09-27); builds and tests are `sc-build`, goldens `stormcentral component build/stage`
- **refactor:** the standard CNI plugins live in the cni-bin golden itself, not a separate `cni-plugins` member copied at boot (#495, master): one traced volume for every CNI binary, cloned from the release by each install; the boot task and member are gone; stage check on cni-bin
- **feat:** the standard CNI plugins (bridge, macvlan, ipvlan, vlan, host-local, static, dhcp, tuning, …) for NetworkAttachmentDefinitions (#495, rustkube-node#233): a `cni-plugins` member, upstream containernetworking/plugins v1.9.1's static release as pinned (deploy/upstream-pins.txt, deploy/members/cni-plugins.sh: sha256, static check, provenance in the golden), copied into /opt/cni/bin every boot by boot.d 15-cni-plugins; registered as a special component; stage checks
- **feat:** minismbd in the image (#364): members minismbd/-logs (system1) and minismbd-data (data1) with mounts, a 40-services unit (state at /var/lib/minismbd on its data volume) started on every SNO beside stormipmi (`roles=sno`); stage check; README, BASTION
- **fix:** boot-ok no longer calls a missing `stormuefi.pallet=` harmless when the loader is new (another `stormuefi.*` word) or the line is near 2047 bytes: stormuefi >= 0.8.1 drops its words for length and still counts, so it logs an ERROR (#381); two test cases; cmdline-fits keeps 140 bytes for stormuefi's words; BOOT/goldens
- **feat:** stormoptions, the options operator, on the control plane (#346, #128): image members with mounts, a 40-services unit (tier-0 and the release ro), `start … roles=sno,master`, 98-stormoptions.yaml (its SA and an installer's ClusterRole from its code, with escalate/bind for the catalog's roles), its token minted into tier-0; stage checks; README, SECURITY

### 2026-10-09
- **fix:** stormraid's host-task wrapper read the hostname with `cat`, which the host root does not have (12.09: exit 127); it uses the shell's `read` now, and the stage check refuses external tools in it (#293)
- **feat:** stormupdate, the cluster updater, on every node (#208, stormupdate#1): image members stormupdate/-data/-logs with mounts, a 40-services unit (release ro, tier-0 ro, engine token ro, `/run/stormpump/requests` for ordered reboots, `/p` rshared for test goldens, `/dev`), started everywhere; 99-stormupdate.yaml (SA, its CRD and RBAC verbatim, a storage.storm.io releases role for the engine's release verbs); its token minted into tier-0; registry goldens/placement and kube token; storage-rbac names the updater; stage checks; README/BOOT/CLUSTER
- **fix:** 12.08 regressions from #470 (#500): the command line is `rw` again (flowsdn's install-cni and Cilium write `/etc/cni/net.d`, flowsdn makes `/var/lib/flowsdn`, on the host root), and the stormpump golden makes only the required mount points: an empty optional `/p/cilium` on a flowsdn node resolved the apiserver's links and deployed Cilium there; stage check; BOOT.md
- **feat:** stormraid runs on every node as the RaidSet controller (#293, stormraid#8): image member `stormraid` (`/p/stormraid`), boot.d `60-stormraid` host task, `deploy/node/stormraid.sh` (`daemon --kube`, node name from the kernel, loopback apiserver with its tier-0 token, `/sys/block` scan, no `--recovery`; needs stormraid >= v0.20.1); stage check
- **fix:** cilium-operator rolls in place on one node (`maxSurge: 0`), copied verbatim from stormcos-cilium@8a0dfd9 (#29): the 12.07 rollout after #482's template change could not schedule its surge pod beside the old one (required anti-affinity) (#488); stage check
- **feat:** a per-node stormd serving pair (`stormd.{crt,key}`, node name/address/loopback) minted by the apiserver golden (#371); stage check. TLS on the stormd APIs waits for their readers: stormconsole#130 (fleet over TLS), stormd#59 (client CA list), stormcentral#670 (service goldens' stormd + its own reads)
- **feat:** the read-only root's links are back (#470): `/etc/resolv.conf` → `/run/resolv.conf`, `/etc/hostname` → `/run/hostname`, now that stormblock#380 (9765d1e) writes them there and mounts the root `ro`; the stormpump golden and that initramfs ship together (both directions); stage check; BOOT.md
- **feat:** fastetcd's peer port :2380 is mutual TLS (#350, fastetcd#23): https peer URLs and `--peer-cert-file/--peer-key-file/--peer-trusted-ca-file/--peer-client-cert-auth`, the pair minted by `stormcert-agent peer` (stormcert#70: node CA, or the adopted cluster certificate after a join); stage checks (argv; live :2380 refuses plaintext and certificate-less TLS, accepts a peer pair; the minted pair's EKUs and SANs); SECURITY.md. stormcluster's `[etcd] peer_scheme = "https"` ships with it
- **feat:** Cilium listener pairs minted in tier-0 by the apiserver golden (#327): `hubble-server` (`*.default.hubble-grpc.cilium.io`, node name/address, loopback), `hubble-metrics`, `cilium-operator-metrics`, and hubble-relay's client pair; stage check (verify, 0600, SANs, client EKU; renew check skips the wildcards until stormcert#69); ironprom's operator/Hubble jobs use mTLS with its node-CA pair. Secrets = stormcert#89, node-only :4240/:9964 = stormpump#147
- **feat:** stormcos-manifest `[kernel] optional = ["gpu" | "misc"]`: the optional module images a node takes (#276, owner: only when asked, with an offer); validated (known images, no repeats), tested; example config; ARCHITECTURE.md
- **feat:** no shared engine token (#241, owner: Kubernetes identity): `storage-user` ClusterRole (get/list/watch/create/update on storage.storm.io), kube-system/vmimages ServiceAccount with its own least-privilege apiserver role, bound to storage-user, and its token minted into tier-0 (vmimages.token); storage-rbac.sh and the stage check cover them. Engine side stormblock#382, operator vmcloud-image-operator#47, test Jobs stormcentral#133
- **BREAKING:** the bastion profile is retired (#269, owner 10-09): every SNO starts stormipmi (`roles=sno`), as every SNO is a forge; `PROFILE=bastion` is refused with the reason; its taint/label and start set are gone; stage check; BASTION.md rewritten, README/goldens/BOOT/FORGE/METRICS/STORAGE-TIERS, check-metrics probes :9197 on every SNO
- **feat:** the NetworkAttachmentDefinition CRD (k8s.cni.cncf.io/v1, Network Plumbing WG v1.7.7, verbatim) ships in the apiserver golden (#249, owner: the Multus/OpenShift standard as is); stage check; CLUSTER.md CRD table
- **docs:** NETWORK-TYPE.md: step 3/4 pieces filed (stormpump#143 NETWORK_TYPE via env.d, rustkube#265 repeatable --manifest-dir, stormcentral#656 one release per arch), queued behind flowsdn#291/#292 (#245)
- **fix:** the `stormblock` StorageClass no longer carries `kind`/`fsType` parameters (now `storm.io/claim-kind`/`storm.io/fs-type` annotations): since rustkube-node#71 the kubelet refuses unknown parameters, and every new claim failed on 12.05+ (#488); stage check
- **feat:** stormlb's metrics (`:9104`, stormlb#12) are scraped by the node's ironprom and probed by check-metrics.sh (#367, #64); README ports, METRICS.md; ironprom-node.sh no longer requires the Cilium operator/Hubble jobs up (mutual TLS since #482, #327)
- **fix:** the /etc/resolv.conf and /etc/hostname links to /run (#470) are held back until stormblock#380: the stage check showed today's /init (busybox cp) does not write through a dangling link, so the golden would have booted with no resolver
- **feat:** Cilium manifests copied verbatim from stormcos-cilium@44f0084's render (#482): a /23 pod range per node (#329), L2 announcements with the agent's leases rule (#215), cilium-operator tolerates the storage taint (#316); with it stormcos-cilium#10's listeners: agent metrics on loopback, operator :9963, Hubble :9965 and :4244 mutual TLS from Secrets #327 still has to write (the listeners wait for them; operator/Hubble scrapes and hubble-relay are dark until then). storage-tolerations.sh drops the operator exception; stage check; SECURITY/METRICS/check-metrics rows
- **docs:** docs/ENROLLMENT.md: node enrolment with forge (#486) — keypair in kept data, a k8s CSR to forge's apiserver with serial/MACs/TPM EK, forge approves, rotation; pieces filed (stormcert#79 client, stormblock#381 forge trust at boot; stormcert#78, sc#23 existing)
- **feat:** the node's root is read-only (#470, owner 10-09): the command line says `ro`; the stormpump golden carries every mount point /init mounts over, and `/etc/resolv.conf` and `/etc/hostname` are links to `/run`; stage check. /init honouring `ro` = stormblock#380, stormcos_qa's root check = stormcos_qa#60; BOOT.md "The root is read-only"
- **feat:** API health (#458, stormd#49, stormpump#127): the engine (`volumes`) and registry (`catalog`) units carry PID 1 `api` probes; fastetcd (`readyz`, mTLS), the apiserver (`namespace-default`), stormcert (`readyz`), controller-manager and scheduler (`healthz`) and the kubelet (`pods`) declare `[[process.api]]` for stormd, with p99 budgets and timeouts; the store and engine are never restarted on a stall, the others after 10 minutes. Stage checks for both; docs/API-HEALTH.md "In the images".
- **feat:** the mount list is off the kernel command line (#259 phase 2): image.toml's [mounts] list is written into the stormpump golden as /etc/stormblock/mounts, the line drops from 2034 to 169 bytes, and stormpump's golden key includes the list; needs an initramfs at stormblock >= ef4c376, which compose enforces (stormcentral#496)
- **BREAKING:** the storage profile is retired (#77): `PROFILE=storage` is refused with the reason and `deploy/image-storage.toml` is gone; a storage node is the normal image with the day-2 role `storage` (stormcluster#25)
- **feat:** the kubelet takes 250 Pods per node (`--max-pods 250`, OpenShift's default; rustkube#205), checked in the stage (#329)
- **docs:** documentation refreshed from the code since 10-02: README (status, members, ports, built-in PVC driver, members traced not rebuilt), ARCHITECTURE, RUNTIME, GLOSSARY, presentation, kernel and test READMEs; goldens (switches FORMFACTOR/ABSENT/KERNEL/NO_FETCH, dist profile, blanks table, cmdline and slab limits, modsplit, kernel requirements), ADDING-A-COMPONENT (#349), BUILD-FARM, TESTBED; BOOT, BOOT-TIMING, INSTALL-CONFIG, SYSTEM-DATA, NETWORK-TYPE (flowsdn as it is, no kube-proxy); STORAGE (data slab table, 1 PiB ladder), STORAGE-TIERS (#399), SCALE, storage-story, FORGE, BASTION; CLUSTER (#475 SPKI pin, #365, CRD table), SECURITY, SECRETS (every tier-0 mint), METRICS; CLAUDE.md status. Filed #478 (port 9103 clash)
- **fix:** StorageClass `storm.io/size-classes` names the kubelet's ladder to 1P; stale comments (node profile start lines, controller-manager/scheduler HTTPS, stormcert renew, token-auth-file, stormvm/stormimds members, data slab total, add-component's fourteen edits)
- **docs:** open-issue validation pass recorded in the work plan (26 closed, 15 prioritised)

### 2026-10-09
- **docs:** goldens.md: how every member names its source (upstream release, Fedora packages, pinned images) for the supply-chain gate (#447)
- **feat:** cloud-hypervisor's provenance rides inside its golden as PROVENANCE; qemu's packages gone from the repos are fetched signed from Koji to record their sha256 (#447)

### 2026-10-08
- **feat:** stage goldens declare their sources as the supply-chain gate reads them (`source` rows in the manifest): cloud-hypervisor one upstream row, qemu one Fedora row per package with key, Koji build and the .rpm's sha256 (#447)
- **docs:** test/performance crawl since 10-07 22:15Z recorded in the work plan (nothing new filed; Dell diskless numbers on stormblock#344)
- **feat:** each kernel golden lists every signed package it is made of, the kernel's RPMs and the firmware, with each .rpm's sha256, so it stays traceable after Fedora's mirrors drop them (#447, #465)
- **fix:** with the full Fedora firmware set, qcom, mellanox (switch ASICs) and Intel's wireless/Bluetooth/audio/camera/NPU firmware move from the core modules image to the optional misc/gpu images; the split takes subdirectories such as intel/iwlwifi (#465)
- **fix:** kernel goldens take their firmware from the kernel release's signed Fedora firmware packages, listed in lib/firmware/.fedora-packages.tsv, never from the build host (build VMs have none; #465, #447)
- **feat:** kernel crash records (#461): the kernel must have pstore (UEFI backend) and kdump (kexec_file, crash dump, /proc/vmcore); efi_pstore loads at boot, so a panic's dmesg survives the reboot
- **docs:** #459 (blank templates to 16 TiB in the image) waits on stormblock#362: the image build reserves a blank's full size in slots
- **docs:** docs/API-HEALTH.md: API health at the OS level (probes, states, kept history, opt-in restart) and each service's draft probe and budget; children stormd#49, stormpump#127, stormcentral#596, stormconsole#123 (#458)
- **docs:** SYSTEM-DATA.md follows the owner's classes (system, partner, customer as separate partitions; demote clears all but system) and stormpump's boot layout; the history reader is stormconsole#121 (#456)
- **docs:** docs/SYSTEM-DATA.md: app-system-data, the node's kept record of itself (config, install/boot/drive history, assets, kernel logs), and no config on the kernel command line (#456)
- **feat:** deploy/test/upstream-watch.sh: each upstream member's pin against upstream's newest release (cloud-hypervisor, cilium, busybox, Fedora's qemu); qemu, cloud-hypervisor and cni-bin registered as components (#447)
- **feat:** every pinned image names its upstream: deploy/pinned-images.txt gains upstream=<project>@<tag>, commit=, built-by= and notes= (busybox 1.38.0, cilium/operator/hubble-relay v1.20.2); deploy/test/image-pins.sh refuses a pin without it (#447)
- **feat:** qemu is traced to signed Fedora packages: deploy/members/qemu-provenance.sh writes share/qemu-rpms.tsv into the golden and refuses a file no package owns (#447)
- **feat:** cloud-hypervisor is its own member script (deploy/members/cloud-hypervisor.sh): upstream's v53.0 static release, refused unless its sha256 is the pinned one, with provenance naming the tag, its commit, the asset and sha256; deploy/upstream-pins.txt holds every upstream member's pin (#447)
- **fix:** qemu and cloud-hypervisor stage without stormd (moved out of the control-plane block; #447)
- **docs:** FORGE.md: the new forge gets pve's 4 SAS drives directly with stormraid under stormblock (owner, #238), and lists what #187 waits on
- **chore:** #69 stormrdp: the image with its tier-0 config (golden-stormrdp-45ef3e54f175) is the one to ship; 11.95's is older
- **docs:** BOOT.md says how a node's declared static boot-NIC address overrides the release's ip=dhcp in the initramfs (stormblock#229, #182)

### 2026-10-07
- **docs:** test/performance crawl since 10-05: filed stormblock#339, #398, rustkube-node#190/#191, nana#146; comments on #372, stormcentral#397/#459, rustkube-node#95
- **docs:** #362 (API VIP): stormlb already has its capabilities and tier-0 mount; the VIP SAN waits on stormcert#71, stormcluster#21 and stormd#43
- **feat:** sectionsystems' Event identity: kube-system/sectionsystems may get nodes and create events in default, its token is minted in tier-0, and its registry config names it; its node unit waits on #259 (#227)
- **feat:** control-plane metrics behind a token (rustkube#90): kube-system/ironprom bound to system:monitoring with its token minted; kube-controller-manager and kube-scheduler serve :10257/:10259 over HTTPS from node-CA pairs, probed over HTTPS; ironprom's apiserver, controller-manager and scheduler jobs use its own token, never node-admin (#384)
- **perf:** stormcert-sa and every client and serving one-shot start beside stormcert-init instead of after it (stormcert 32b8255 locks init and keypair); the apiserver waits on init and sa; the stage check starts them all at once on a blank tier-0 (#270)
- **feat:** the VirtualMachineInstanceMigration CRD (kubevirt.io/v1, /status) ships beside the VM and VMI kinds, so rustkube's migrate subresources and migration controller have their object (#288)
- **feat:** the apiserver image mints stormcluster's :9102 serving pair and its node-to-node client pair (O stormcluster:nodes) into tier-0 (#279)
- **docs:** removed references to the CoreOS trademark (owner); the Ignition interface name `opt/com.coreos/config` stays where Ignition requires it
- **feat:** the stormcert server runs with --tier0 /data/stormcert, so it signs with the node CA (one CA per node, stormcert#49); the stage check verifies its serving certificate against tier-0's ca.crt (#289)
- **feat:** stormraid's RaidSet/RaidPool/RaidSpare CRDs and its controller identity ship in the apiserver image (94-stormraid-crds.yaml, 94-stormraid.yaml, stormraid.token minted); storage-rbac.sh allows a named controller role that writes only its own kinds and never deletes (#293)
- **docs:** FORGE.md no longer says dev keeps every cargo build or runs a shared /build/cargo stormblock: builds are sc-build jobs on their own drive (build VMs since 10-07), stormblock is built per job or taken as a golden (#174)
- **docs:** STORAGE.md says where PVC blanks come from: five in the image as the no-drive fallback, every larger class minted by the kubelet in the node's own data slab on first use (#36)
- **docs:** #177 (GPU drivers) deferred by the owner: nothing built, stays open at P3

### 2026-10-07
- **chore:** registry: smbop (9107) and rocketsmbd (9108) added as optional service components (owner #376); goldens built; carrying them in releases is #390 (#149)
- **docs:** the fastetcd probe comment says why it is TCP (2379 is mutual TLS, stormd's HTTP probe has no client cert) and what moves it to HTTP (fastetcd#133, #69) (#192)
- **docs:** SECRETS.md and CLUSTER.md no longer say CI runs anything: the secrets check is the pre-commit hook and sc-build, the join timing a stormcentral test run; GitHub Actions is off (#126)
- **feat:** stormcos-manifest reads everything stormpump reads under [network]: `[[network.interfaces]]` (name/driver/mode/address(es)/gateway/default_route/dns/domain/mtu), `mode = "up"` (`link`/`none`), and `dhcp_timeout_secs`/`mtu`/`domain`/`default_route`/`driver` in the single form; still deny_unknown_fields (#28)
- **docs:** README Rule 5: images are verified by their whole sha256 (recorded at seal, re-checked daily by stormcentral#130, checked where taken into use), not dm-verity, as the owner decided (#197)
- **docs:** goldens.md: "did this change" is the content digest (tree_digest, compared by stormcentral) and the input keys, not the device digest (#175)
- **fix:** the kube-dns Service declares CoreDNS's metrics port 9153, so the node scraper's 10.96.0.10:9153 has a backend (#152)
- **docs:** GLOSSARY.md: new images are named without `golden-` (stormcentral#389), existing names stay readable, and the digest identifies an image (owner, stormconsole#79) (#267)
- **fix:** check-secrets.py passes on main: a credential *path* (absolute, or behind a `${VAR:-/path}` default) and an issue reference are not credentials; check-sc-login.sh's fake JWT fixture is marked `# allow-secret` (#206)
- **feat:** kernel requirements: deploy/kernel-requirements.txt (ublk, io_uring, INET_DIAG + INET_DIAG_DESTROY for flowsdn socket termination) checked against the fetched kernel's own config by deploy/check-kernel-config.sh before the modules golden is made (#266)
- **docs:** LICENSE (MIT, Copyright (c) 2026 Glenn West, as the owner's other MIT repos), README License section; tools/fs-scale declares `license = "MIT"` (#243)
- **test:** ironprom-node gets a stand-in client pair; the renew check names the pair it re-issued and exempts the router's wildcard until stormcert#69 (#352, #363)
- **feat:** the apiserver golden mints the router's certificate (`*.storm1.g8.lo`, the node's name and address) for stormlb, which mounts tier-0 read-only; per-site zones are #379 (#363)
- **feat:** stormdrive :9092 TLS: its serving pair and the node scraper's client pair minted from the node CA; ironprom scrapes it over https with that pair; the drive route says `storm.io/backend-protocol: https` and stormlb verifies it against the node CA (tier-0 mounted read-only, `backend_ca_file`); check-metrics probes https with STORAGE_TOKEN (#352)
- **feat:** stormimds answers guests from the kubelet with its own ServiceAccount token (93-stormimds.yaml, minted into tier-0, its unit mounts tier-0 read-only, `[kubelet] token_file`); kubelet authorisation filed as rustkube-node#180 (#330)
- **feat:** vmimages :9099 TLS: the apiserver golden mints its serving pair from the node CA; 89-vmimages-console.yaml lets the console's node-CA client identity (CN stormconsole) use cloudimages, so no shared token is needed (#320)
- **fix:** the engine binds the node registry's data read-only at /srv/registry and the registry sets `SBREGISTRY_ENGINE_BLOB_DIR`, so media the registry holds imports again (11.89's VM failure); the stormblock image gains its /etc/stormcert and /srv/registry mount points (#373, #372, #296)
- **docs:** FORGE.md: only the forge pulls public images (sbregistry v0.30 pull-through off by default); the forge's allowlist is stormcentral#516; builds use pinned imports by digest (#321)
- **docs:** docs/presentation.md, the platform deck (#65's last deliverable), checked by the user-words guard; README ports table brought to the code (stormcert/stormcluster TLS, console probe, stormipmi leader election, stormd TLS = #371)
- **fix:** CoreDNS tolerates `node-role.kubernetes.io/storage` (stormcluster#25), so a pure storage cluster runs DNS; `deploy/test/storage-tolerations.sh` checks every shipped workload (cilium-operator and hubble-relay = stormcos-cilium#21) (#316)
- **fix:** kube-system/stormstorage may get/list/watch PVs and PVCs (`stormcos:stormstorage`, 88-storage-identities.yaml): since #296 stormstorage reads them with its own token, and storage-admin covers only storage.storm.io; its unit mounts tier-0 read-only (#290)
- **feat:** the engine's destructive callers get storage-admin identities: 88-storage-identities.yaml (token-reviewer role and SA for the engine; stormdrive, stormstorage, stormcluster bound to storage-admin), their tokens minted into tier-0, the engine reviews Kubernetes bearers against the node apiserver, stormdrive/stormstorage mount tier-0 read-only, and their registry configs name their tokens; `STORMBLOCK_ADMIN_GATE=audit` stays until a release carries all of it (#296)
- **fix:** stormdrive's unit mounts the host's /sys writable, so locate LEDs and the rescans after a sector-size reformat or a firmware update work (they failed with EROFS) (#166)
- **docs:** build-goldens.sh comments say what flowsdn is (flowsdn.io objects, no Hubble, a socket-only REST subset) and how its CNI plugin reaches /opt/cni/bin (the DaemonSet's install-cni init) (#198)
- **feat:** the apiserver golden runs `stormcert-agent renew` (last process, after stormcert-init and stormcert-sa, restarting), so every pair the one-shots issued is renewed before it expires; stage check runs the golden's own `renew --once` (#119)
- **fix:** stormconsole's liveness probe is `/healthz`, the path the console serves, in build-goldens.sh and in stormcentral's registry (`component edit stormconsole --set health=/healthz`); `/admin/healthz` fell through to the web UI (#102, stormcentral#226)
- **fix:** an unstaged golden build names orphaned ublk devices (no process holds `/dev/ublkc<N>`) and refuses to start, instead of hanging on its first `sync` (`deploy/ublk-orphans.sh`, test `deploy/test/ublk-orphans.sh`, docs/goldens.md) (#125)
- **docs:** docs/OPTIONS.md: optional servers as decided (stormoptions the one default, Option, the per-service contract) and what is left; install-config `options:` path filed (stormpump#101, stormcos-options#9) (#128)
- **docs:** #219: stormbootx self-update result via the claim (stormbootx#90, stormblock#177) or a node reader, asked of the owner
- **fix:** every cargo build in build-goldens.sh is `--locked` (stormcert in the apiserver golden, stormcoredns, stormpump, the registry, rustkube, rustkube-node, service goldens); `deploy/test/locked-builds.sh` keeps it so; the stage harness fetches stormcoredns (#181)
- **fix:** build-goldens.sh builds each crate with its ship profile: `--profile dist` when its Cargo.toml defines `[profile.dist]` (stormblock), else `--release`, and reads the binary from that profile's directory, as stormcentral's component builds do; stage check for the stormblock golden (#169)
- **docs:** CLUSTER.md: the ServiceAccount signing key is cluster material, carried by the promote (stormcluster#38), rotated with an overlap (rustkube#223) (#176)
- **docs:** CLUSTER.md: the join token is built, as a stormcert Enrollment minted by stormcluster (host-bound, single-use, CA-pinned), not `stormcos token create` (#25)
- **docs:** stale cross-references fixed in BOOT, CLUSTER, STORAGE, FORGE, RUNTIME, goldens, kernel/README, README and the work plan; the stormcluster golden config drops a `[node]` table nothing read (#214)
- **docs:** #271: where a node learns its forge (install-config, DNS, or baked) asked of the owner
- **feat:** build-manifest.tsv gains `network` and `formfactor` rows (`FORMFACTOR=server|laptop`, default server), so stormcluster can refuse a laptop (#272, stormcluster#19); docs/goldens.md says what each row means; stage check
- **docs:** #276: optional GPU image on day 2 (asked for, or automatic) asked of the owner; flow-over comparison waits on stormcentral#363
- **docs:** FORGE.md: forge is a day-2 fact of every SNO (stormblock#287, stormcluster#16), not an install choice; the install-config rows are gone and the table is current (#260)
- **docs:** docs/STORAGE-TIERS.md: two storage tiers on two storage nodes (#251): slab tier → stormstorage pool → StorageClass, formatting by policy (stormdrive#50), what is left and who owns it
- **fix:** stage-build's stormcert check waits up to 60 s for a certificate that parses and names the address, not a non-empty file (#294 run)
- **feat:** apiserver golden mints the console's `stormconsole-client` pair (CN stormconsole, no group) for stormcluster's TLS-only :9102; the console unit's tier-0 mount carries it; stage check (#294)
- **docs:** #241: cross-node engine credential (Kubernetes identity vs a shared cluster token) asked of the owner
- **docs:** BASTION.md: forge mode is done and on by default on every SNO (stormblock#206/#272/#287, stormcluster#16); the #206 gap is gone, and whether a bastion becomes a day-2 role is asked of the owner (#269)
- **docs:** CLUSTER.md: the snapshot-controller row says "image", not "golden" (user-words guard)
- **docs:** #249 multi-NIC: the attachment shape (Multus NADs, VLANs shared by pods and VMs, per-pod override) asked of the owner
- **fix:** stormcert's server (:9098, HTTPS since stormcert#9) adds `--tls-name ${NODE_IP}`, so its certificate covers the address other nodes dial; stormcluster's join enrolments at `https://<seed-ip>:9098` failed the handshake without it (#148, stormcluster#6). SECURITY.md's 9098 row: TLS and authentication, gap closed. Stage check
- **feat:** The `stormblock.storm.io` CSIDriver sets `storageCapacity: true` (#151), annotated Reconcile so a surviving datastore's object gets it too: the scheduler now honours each node's published `CSIStorageCapacity` (rustkube-node#62, in every release since 11.88; seen on pvetest1), and a claim larger than a slab's free space stays Pending instead of overcommitting. Stage check
- **feat:** The release's kernel command line names `console=ttyS1,115200` before `console=ttyS0,115200n8` (#220): the X9 blades' SOL is COM2, so their kernel and initramfs messages reach SOL; ttyS0 stays last, so `/dev/console` is unchanged on iDRAC and pve. Both specs; cilium 2034 bytes, flowsdn 1971. stormuefi 0.9's SPCR console (stormuefi#23) ships with the ESP (stormcentral#215). BOOT.md section
- **feat:** LoadBalancer Services get reachable addresses on the cilium flavor (#215, owner chose A): `56-cilium-lb-crds.yaml` (Cilium v1.20.2's CiliumLoadBalancerIPPool and CiliumL2AnnouncementPolicy CRDs, so the objects apply on a first boot before cilium-operator registers them), `57-cilium-lb-pool.yaml` linked to `/state/config/lb-pool.yaml` (the site's pool from install-config `networking.loadBalancerPool`, written by stormpump), `58-cilium-l2-announcement.yaml` (ARP on stormbr0) and `enable-l2-announcements` in the Cilium config. INSTALL-CONFIG.md documents the field. Stage check
- **feat:** Snapshot CRDs in the release (#170): `91-volumesnapshot-crds.yaml`, the three external-snapshotter v8.6.0 CRDs verbatim (the version rustkube's e2e proves with upstream's controller), and `92-kubevirt-snapshot-crds.yaml`, `VirtualMachineSnapshot`/`VirtualMachineRestore` (`snapshot.kubevirt.io/v1beta1`, /status) that the kubelet serves through stormvm. The snapshot-controller waits on an image golden path (#357, stormcentral#272). Stage check
- **docs:** STORAGE.md "Filesystems at PB scale": re-measured on mkfs.ext4.rs v4.1.0 (#91): clean at 16, 64 and 256 TiB at the default inode ratio (v3.0.0 wrapped at 256 TiB), 1 PiB formats in 168–213 s and 4.6 GiB, its check is mkfs.ext4.rs#11; tools/fs-scale pinned to the v4.1.0 tag. Nothing forces XFS
### 2026-10-06
- **feat:** The stormpump image carries `/etc/stormblock/mounts` (#259): the mount list, from image.toml's command-line list, with volumes only one edition has as optional `?vol:path` entries (stormblock#288) and the release manifest's volume added. Unused while the command line keeps its list, which wins. Stage check: per edition, the file gives exactly the mounts compose writes on the command line
- **chore:** test-fixture credentials marked `not a secret` (inline, or `.github/secret_scanning.yml` for files that cannot hold a comment) — owner
- **feat:** The apiserver golden mints the console's own bearer per node, `/data/stormcert/console-admin.token` (0600; `stormcert-console-admin`, a ServiceAccount token nothing binds) (#200). The console reads it once it has `[api] auth_token_file` (stormconsole#102); until then :9094 stays open as before. Stage check
- **docs:** docs/TESTBED.md: the supported route to a test machine for component sessions (#183): choose, register, install, run, lease, tear down, all through stormcentral with the agent token, no root or ssh; privileges, isolation and ownership; the flowsdn pair is pvetest1 + pvetest2 with the flavor under test (stormcentral#383), the two-node cluster run is stormcentral#360
- **chore:** `scripts/make-testbed.sh` removed (#183): it made pve VMs over `ssh root@pve`, which no session may do, and stormcentral's test machines replace it
- **fix:** `ONLY=fips-base` (or `irondirectory`) alone staged nothing (#216): both sections sat inside the control-plane block, which runs only when a stormd-based golden is wanted and stormd is present, so the platform's stage of fips-base ended in "named in ONLY and not staged" (the harness passed only because its ONLY also named fastetcd). Neither needs stormd; they now follow the block. New `deploy/test/only-guards.sh` checks that every golden inside the block is named in its guard
- **docs:** check-metrics.sh is run through sc-build with `SC_BUILD_NO_ISSUE=1` (header, METRICS.md): it reports a node's metrics gaps, each owned by its own issue, and its exit 1 while any is open was being filed as a stormcos build failure (#281)
- **feat:** fastetcd takes periodic backups onto a volume of its own (#132): blank golden `fastetcd-backup` (2G, data slab, `data1`), mounted by the initramfs at `/d/fe-backup` and into fastetcd at `/data/backup` (after `/data`, so no fastetcd golden change), with `FASTETCD_BACKUP_DIR=/data/backup` set in the same 30-kube unit. A lone member whose data file is found corrupt restores from the newest good backup instead of crash-looping (fastetcd#37). Data slab 13.3 of 16 GiB; cmdline 2013 bytes (cilium), 1950 (flowsdn). Stage check
- **feat:** fastetcd's data dir and the kubelet's apiserver URL move from flags to stormd's `env_default` (`FASTETCD_DATA_DIR`, `APISERVER_URL`), so stormcluster's `/state/config/env.d/<spec>` can override them for a join, promote or demote (#282, stormd#37). Only when the stormd being staged honours `env_default`: an older one ignores it silently, and fastetcd would start an empty cluster, so with it the flags stay and the build says so (the platform's stormd input golden is still 09-29: stormd#43). Stage check: the flag is either in args or safely in env_default, never neither
- **docs:** SCALE.md: a shelf on emulated drives (#92): 160 × 256 TiB (40 PiB) and 8 × 1 PiB on real engines on dev; ~130 MiB of engine RAM per formatted PiB, CoW, ext4 to 64T in the engine, mirror fail + resync, restart 22 min for 160 slabs; what does not scale yet filed (stormblock#300, #307, #308)
- **test:** tools/pb-scale runs its engines one after another again by default (`PARALLEL=1` for side by side), the fs engine to 64T (256T waits on stormblock#300), and reports a check failing on a filed engine defect as `[known <issue>]` instead of failing the run (stormblock#308) (#92)
- **fix:** tools/pb-scale runs its three engines (shelf, fs, pb) side by side, each with a budget (`ENGINE_S`), and the shelf formats only a 64G template (`SHELF_FS`, capped by `SHELF_CAP`) (#319, #92): one after another they ran past sc-build's hour, the shelf alone 50 min on a 256G template over directory-backed drives (stormblock#300); larger filesystems stay with the in-memory fs engine
- **fix:** The node's storage engine runs its destructive-verb gate in audit mode (`STORMBLOCK_ADMIN_GATE=audit` in `00-stormblock`, #250, #296): stormblock since 82a90ac (stormblock#274; in the newest goldens 2639a5d/67bd313) enforces by default, and stormcluster (forge on/off), stormstorage (arrays) and stormdrive (slab format) still call those verbs with the node token, so the first release with that stormblock would have refused them. Each such call is logged as `allowed-audit-only` until those callers move. Stage check; SECURITY.md lists what is not yet enforced
- **docs:** BOOT-TIMING.md: the whole node to all pods Running (#300): the Dell's install and reboot phase by phase, what each second is spent on, what is the same on a VM, the issues filed per fix (stormblock#302/#303, stormd#38, stormpump#96, stormbootx#99/#100, stormuefi#25, rustkube-node#160, stormcentral#456), and the owner's BIOS list
- **fix:** Every stormd liveness probe in the goldens allows three misses (`failure_threshold = 3`; stormd's default is 1) (#300): on the Dell's reboot from its own disk, fastetcd was still opening its store when the first probe ran 15 s in, and one miss SIGKILLed it and then the apiserver (~20 s lost before the apiserver was ready). Stage check for fastetcd and the control plane goldens

### 2026-10-05
- **docs:** BOOT.md: how the running node is named (DHCP option 12 → confirmed PTR → storm-<mac>, FQDN, the name sent in DHCP requests) since stormblock#238; stormblock golden staged at its head for #191
- **feat:** The apiserver takes install-config's apiToken (#256, #82): `--token-auth-file /state/config/token-auth.csv`, where stormpump writes it at first boot (stormpump#78); rustkube re-reads it every 5 s and tolerates its absence (rustkube#188). Stage check
- **fix:** stormcluster mounts `/run/stormblock` read-only (#283): it calls the engine's `/api/v1/forge` every 30 s (stormcluster#16) and lists volumes, and without the token every call was refused (`unauthorized GET /api/v1/forge`, `/api/v1/volumes` on the Dell's console). Stage check
- **fix:** `[data_slab]` 16G (was 8G) in image.toml, 8G (was 2G) in image-storage.toml (#122, P0): the slab reserves each data golden's full size in slots, and with registry-data and kubelet-data at 4 GiB they add up to ~11.5 GiB; compose of 11.83 refused ("needs 4096 slots and the slab has 748 left of 8189"). New `deploy/test/slab-fits.sh` adds the data goldens up against the slab size for both specs at every push
- **fix:** The node registry has room for pushes (#122, owner chose A): `registry-data`, its blob store and upload staging, is a 4 GiB blank (was 64 MiB, so any image over ~60 MB failed with 507/ENOSPC), like kubelet-data: thin, and on the data slab that grows to the disk at install. Stage check on the staged size
- **feat:** stormpanel, the graphical node status panel, on tty8 (#229, stormpanel#1): image member `stormpanel` (its binaries golden, mounted at `/p/stormpanel`) and a `50-stormpanel` boot.d unit, a host task (`domain task`, `tty tty8`, `/pallets/stormpanel/bin/stormpanel`): the host's /dev/dri, /dev/kmsg, block devices, /proc, /sys, /run and loopback services are what it reads. Cilium command line 1984 bytes
- **fix:** The unauthenticated `cadvisor.storm1.g8.lo` route is gone from `85-routes.yaml` (#143): it exposed every node's container and process lists through stormlb with no auth. cadvisor is scraped on :9096; its TLS and bearer auth (cadvisor#4) go into the golden once stormcentral's service goldens can probe health over https (stormcentral#431)
- **feat:** fastetcd's client port is mutual TLS with the node CA (#146): fastetcd serves `https://` on :2379 with a `fastetcd` serving pair and `--client-cert-auth` (tier-0 read-only at /etc/stormcert); the apiserver golden mints it and the client pairs `apiserver-etcd-client`, `stormconsole-etcd` and `stormcluster-etcd`; the apiserver dials `https://127.0.0.1:2379` with its pair; the console mounts tier-0 and its registry config sets `[fastetcd]` url/ca_file/cert_file/key_file (stormconsole#47). The stage check runs fastetcd's own argv against a throwaway CA: no plaintext, no answer without a client pair, an answer with one. The peer port stays plaintext (one member per node)
- **feat:** The node's role picks its control plane at boot and live (#38, #282): 30-kube's start lines are written on every profile, as `start fastetcd|rustkube-apiserver|-controller-manager|-scheduler roles=sno,master` and `start rustkube-node`, so stormpump (stormpump#88) runs what `[cluster] role` in /state/config/stormcos.toml says, absent meaning sno. stormcluster now mounts `/state` and `/data/stormcert` read-write, and the apiserver golden at `/opt/rustkube-apiserver`, where `stormcert-agent` is, for the join/promote/demote/release it performs (stormcluster#21). Stage checks for both
- **feat:** `stormcos-manifest` knows `[cluster]` (#268): `role` as one name or a list (`sno`, `master`, `worker`, `storage`, `forge`; absent means `sno`), `cluster_name`, `endpoint`, `ca_pin`, the node state stormcluster writes and stormpump reads for its `roles=` start lines (stormpump#88). And `[network] type` (`cilium`|`flowsdn`, #245) for its `network=` lines. Unknown roles and keys are still refused; tests round-trip both
- **feat:** The irondirectory golden, as the owner chose it (#172, irondirectory#25): `fips-base` (Fedora's glibc, openssl-libs with `ossl-modules/fips.so`, ca-certificates, by `dnf --installroot`, rebuilt when the Fedora release moves) and `irondirectory`, a platform clone of fips-base plus irondirectory's four glibc daemons (built here on the same Fedora), `/usr/bin/fastetcd` copied from the fastetcd golden, `fips.cnf` and a `golden.txt` of what went in. Both optional: built only when named. `stage-build.sh` can now play the clone and input-golden parts (STAGE_IN = this run's goldens), checks both, and runs irondirectory's `test/golden-e2e.sh` where the box has its clients
- **feat:** `/etc/modprobe.d/stormcos.conf` in the stormpump root with `softdep mlx4_core post: mlx4_en` (#280): the one soft dependency the kernel doesn't declare among the fleet's NICs (audited: mlx4, mlx5, ixgbe, i40e, ice, bnxt, tg3, igb, e1000e, r8169, virtio_net). Honoured by kmod's modprobe; stormpump's loader is stormpump#91
- **fix:** Staged stormpump starts stormrdp and stormcluster again: the stage-mode default `ABSENT="stormrdp stormcluster"` (#217) outlived its reason, since compose reads a current image.toml (stormcentral#86, closed) and 11.80 carries both. On C2NR0Q2 11.80 their stormd ports (:9201, :9202) did not answer
- **fix:** check-metrics.sh: stormstorage's stormd answers again (#139, verified on C2NR0Q2 11.80), and stormipmi's is probed only with `BASTION=1`, since an SNO doesn't start it (#90)
- **feat:** stormcluster's lifecycle objects and identity (#278, #38): `81-cluster-storm-io-crd.yaml` (stormcluster's `deploy/crd.yaml` at 41ae6a5, verbatim: `Cluster`, `ClusterMember`, with status) and `87-stormcluster.yaml` (ServiceAccount `kube-system/stormcluster`, ClusterRole `stormcos:stormcluster`: cluster.storm.io, CRDs, nodes, pods, evictions) in the apiserver's manifests; the apiserver golden mints its token into `/data/stormcert/stormcluster.token`, which stormcluster reads as `kube.token_file` (set in stormcentral's registry entry)
- **feat:** The flowsdn golden carries the Kubernetes-connected agent and its Fedora runtime (#171 part B): with flowsdn's `kubernetes` feature present, the agent is built for the GNU target against Fedora's OpenSSL (openssl-devel matching the box's openssl-libs, fetched onto the build's drive; no vendoring), and the golden carries its ELF interpreter, glibc, libssl/libcrypto, zlib and libgcc_s, OpenSSL's config with its crypto-policies, the provider modules and the CA trust, each listed with its RPM in `usr/share/flowsdn/runtime-rpms.txt`; flowsdn's `manifests-kubernetes` set ships instead of the static one. The CNI plugin stays static musl. Also `nft`, with its libraries
- **fix:** Masquerade for the flowsdn edition (#261): `network-flowsdn/63-flowsdn-masquerade.yaml`, applied only where flowsdn is mounted, installs `ip saddr 10.0.0.0/8 ip daddr != 10.0.0.0/8 masquerade` with the golden's `nft` (the table replaced whole each start). flowsdn turns on forwarding and leaves masquerade to the node; without it coredns's upstream never answered, and stormcoredns's loop check took the retried probe for a loop (stormcoredns#18)
- **feat:** Kernel module images split (#254): `modules` is the core (no GPU, wireless, bluetooth, sound or media drivers; their firmware neither), `gpu` carries GPU/compute drivers (amdgpu, radeon, i915, xe, nouveau, accel) with their firmware, `misc` wireless/bluetooth/sound/media drivers with theirs. `deploy/kernel/modsplit.py` moves each set to `extra/<set>/` unless a core module depends on it, and depmod runs once over the whole tree; in the core image `extra/gpu`, `extra/wireless` and the moved firmware directories are links to `/usr/lib/kernel-gpu` and `/usr/lib/kernel-wireless`, where the optional images mount. A server release (image.toml) no longer carries `gpu` or `misc`: they stay on the forge (tier 2) for the nodes that need them; a laptop image carries both. `FW_PROFILE` is gone. Stage checks: the core is self-contained and keeps ast/mgag200/mlx4_en; the optional images carry their drivers and firmware
- **revert:** No kube-proxy in the flowsdn edition (owner on #265: "Id prefer flowsdn own service handling"): `network-flowsdn/65-kube-proxy.yaml` and its link are gone, and so is `iptables-nft` in the fedora image, added only for it. ClusterIPs in that edition come from flowsdn's service datapath (flowsdn#292). The stage check now asserts neither flavor applies a kube-proxy
- **feat:** ClusterIPs in the flowsdn edition (#265, P0): until flowsdn's own service datapath (flowsdn#292), rustkube-node's kube-proxy runs there as a DaemonSet (`deploy/manifests/network-flowsdn/65-kube-proxy.yaml`, linked through `/pallets/flowsdn`, so the cilium edition never gets it): image `fedora`, the node's static kube-proxy from `/pallets/rustkube-node/usr/bin`, a ServiceAccount with read-only RBAC on services/endpoints/endpointslices/nodes, and a start script that sets `net.ipv4.ip_forward=1` and masquerades the pod CIDR off-node. The fedora image gains `iptables-nft`. kube-proxy itself needs the node CA and a token: rustkube-node#145 (P0)
- **refactor:** flowsdn's manifests have one source, flowsdn's own (#264, P0): the flowsdn golden carries `deploy/stormcos/manifests` (RBAC, config with `egress: stack`, the agent DaemonSet whose `flowsdn install` init writes the CNI plugin and `00-flowsdn.conflist`) from the commit its binaries come from, as `manifests/flowsdn.yaml`; the apiserver golden links `60-flowsdn.yaml` to it through `/pallets/flowsdn`. stormcos's `deploy/manifests/flowsdn/` and the recipe's BPF build are gone: the agent embeds its BPF object. stormcos-owned additions for the edition go in `deploy/manifests/network-flowsdn/`

### 2026-10-04
- **docs:** Work plan: test/performance crawl since 2026-10-04 (one new sample, pvetest2 11.79-flowsdn = #261; filed ironrdp-storm#5).
- **fix:** The flowsdn flavor gets a pod network (#261, P0). (1) The apiserver golden keeps each network's manifests in `network/<type>/` and links them into `manifests.d` through `/pallets/<type>/../..`, which resolves only where that network's golden is mounted, so the cilium flavor applies Cilium's and the flowsdn flavor flowsdn's from one golden (the apiserver container now mounts `/pallets` read-only). (2) New `deploy/manifests/flowsdn/`: namespace and token-less service account, the agent's config (one IPv4 pool, SNO) and CNI conflist, and the agent DaemonSet (`image: flowsdn`), whose busybox init container installs the plugin into the host's `/opt/cni/bin` and the conflist into `/etc/cni/net.d`. (3) The flowsdn golden carries its `local-delivery` BPF object, built from the same tree with flowsdn-bpf's pinned nightly and the official bpf-linker 0.11.1 (SHA-256 checked) fetched onto the build's drive until the build box has them (stormcentral#367). Stage checks for each
- **feat:** install-config's applied files reach their consumers (#256, #82): stormpump's boot manifest declares `nodestate` (`/state`, which always exists) and mounts it read-only into the fedora login container and the apiserver; the fedora golden's sshd reads `/state/config/ssh/authorized_keys` beside the baked keys. The apiserver gets `--token-auth-file` once rustkube#188 reads it; the registry gets the pull secret with stormblock-registry#67 (not all of /state: it would see the admin token). INSTALL-CONFIG.md updated with stormbootx#79 and stormpump#78 done
- **fix:** The flowsdn golden builds again (#171): the component table takes an optional fifth field, the cargo packages to build, and flowsdn builds only `-p flowsdn-agent -p flowsdn-cni` for musl. Its workspace's flowsdn-k8s crate links OpenSSL (kube openssl-tls, flowsdn ADR-0016), which cannot build for musl, and stopped both binaries being produced. `stage-build.sh` takes `EDITION=` and checks the flowsdn golden's agent and CNI plugin are present and static
- **docs:** Users see images and containers, not goldens and CoW clones (#253, owner 10-03): the README overview, CLUSTER.md, storage-story.md and NETWORK-TYPE.md reworded in podman/OpenShift terms; docs/GLOSSARY.md maps the two vocabularies for engineers; goldens.md points to it. `deploy/test/user-words.sh` keeps the words out of the user-facing docs (code spans and link targets exempt). No behaviour or internal names change. Children elsewhere: stormcentral#370, stormconsole#70/#79, stormblock-registry#65, stormupdate#5

### 2026-10-03
- **docs:** docs/INSTALL-CONFIG.md (#82): install-config.yaml end to end (storminstall writes it into the ISO's ESP, stormbootx#79 carries it to `/state/config/install-config.yaml`, stormpump#78 applies it at first boot) and the fields stormcos uses. CLUSTER.md no longer says there is no install-config
- **feat:** Storage security model (#250): the release ships `storage-admin` (every verb) and `storage-viewer` (read) ClusterRoles over `storage.storm.io` (`deploy/manifests/47-storage-rbac.yaml`), not aggregated into admin/edit/view. `deploy/test/storage-rbac.sh` checks them and that no other role writes the group. SECURITY.md describes the model. Children: stormdrive#45, stormraid#8 (told the group), stormblock#274 and stormconsole#82 (new, P1)
- **docs:** NETWORK-TYPE.md: owner accepted the design (#245): flowsdn first, as its own build, then the per-node switch. Filed stormcentral#367 (P1, build box nightly + bpf-linker for flowsdn's BPF object), #248 (VLAN/bridge mode, VLAN manager), #249 (multi-NIC); flowsdn#296 no longer owner-later
- **docs:** CLUSTER.md: the fleet lifecycle API is Kubernetes (owner, #38): `cluster.storm.io` custom resources reconciled by stormcluster, `sc` as the CLI. Filed stormcluster#12 (P1) and stormpump#88 (P1); sc#19 told
- **fix:** The modules golden is refused unless it carries `lib/modules/<kver>/modules.dep` and `.bin`, where stormcentral's initramfs build reads them (#246, P0). golden-modules-9eb040a2f140 has the 7.2.8-200.fc44 tree without depmod's tables, so no initramfs past stormblock 7eaa520 could be built. `stage-build.sh` checks the exact path (it accepted a modules.dep anywhere). The recipe passes in sc-build at 7.2.8 and an initramfs builds from it; restaging through stormcentral waits on stormcentral#361 (its output device drops mid-write)
- **docs:** docs/NETWORK-TYPE.md (#245): the network type can be chosen per node at install/flow-over instead of a build per network. Today only the network goldens, their mounts and (in intent) the apiserver's manifests differ, and the flowsdn flavor is not yet a working pod network (#145, flowsdn#296). Design: every network golden in the release, `[network] type` in the node manifest from install-config's `networking.networkType`, the apiserver applying that type's manifests via a stormd `${NETWORK_TYPE}`; size cost +64 MiB on a cilium release (1.26 GiB on a flowsdn one); recommendation and order
- **docs:** FORGE.md: the next forge is a stormcos node (#187, owner 10-03): the first node of a site, installed from the ISO, optionally the forge; one image, the role chosen at install. The pieces and who owns each: stormblock#206 (done), stormblock#272 (forge settings per node, kept in the engine), storminstall#7 (install-config marks the forge), #82 (first-boot apply), stormblock#262 (cmdline room for minismbd), stormcentral#225 (data survives N → N+1)
- **feat:** fastetcd's metrics are readable off the node (#242): the fastetcd golden passes `--listen-metrics-url 0.0.0.0:2381`, so `/metrics` (WAL fsync, checkpoint, group-commit times) answers on the node's address for stormcentral's probes as well as on loopback for the node's own scraper. That listener serves `/metrics` and `/` only, read-only. `stage-build.sh` runs the staged fastetcd with its golden's argv in a network namespace with a node address on a dummy link, and checks `/metrics` there and on loopback, and that `/v3/kv/range` is 404 on :2381. METRICS.md, SECURITY.md (new :2381 row) and check-metrics.sh updated

### 2026-10-02
- **fix:** The kernel command line fits again (#236, P0). 11.68's was 2208 bytes; x86 takes 2047 and the EFI stub dropped `rd.stormblock.mount=` whole (`Command line is too long: truncated to 137 bytes` on the Dell), so no pallet, data, logs or modules volume was mounted and every workload failed (`/proc could not be mounted`, `attaching mounts (mount 0) errno 2`, `no modules golden`). Over the limit since stormcluster's mounts (2155 bytes); the #231 volumes were the first release to carry it. Mount paths are now `/p/<n>`, `/d/<n>`, `/l/<n>` (1959 bytes cilium, 1896 flowsdn) and the stormpump root links `pallets -> p`, `data -> d`, `logs -> l`, so no manifest changes. compose refuses a line over 2047 bytes and says how much room is left; `deploy/test/cmdline-fits.sh` (new) checks every edition and that each data/logs mount is one a manifest registers; `stage-build.sh` checks the links; `add-component.py` writes short paths; `check-boot-starts.py` follows the links; image-storage.toml uses the short paths too
- **fix:** `/var/lib/kubelet` and `/var/log/pods` are volumes of their own (#231, P0): blank goldens `kubelet-data` (4G, data slab) and `pod-logs` (2G, system slab), mounted by the initramfs (image.toml cmdline). They were directories on the host root, a clone of the stormpump golden (tens of MiB, no journal), so pods' volumes and logs filled it and stayed across boots: server3 on 11.65 came back from a power cut with DiskPressure and ENOSPC for every new pod, cilium included. Ships once stormcentral's compose reads a current image.toml (stormcentral#86)
- **fix:** Staged kernel goldens (`modules`, `gpu`, `misc`) fetch and verify the kernel stormcentral picks again (#199, failing since 09-28 at `cannot download kernel-core-7.2.7-200.fc44`, then 7.2.8). Two causes: in stage mode dnf runs as uid 0 in the build's user namespace and exited 1 on `Cannot open log file … /var/log/dnf5.log` (now `--setopt=logdir` on the build's drive), and the F43 build box's rpm keyring has no F44 key, so every fc44 kernel failed `rpm -K` (now verified with `rpmkeys` in a private keyring holding exactly that release's key from fedora-gpg-keys). dnf's output is kept and shown on a failure instead of discarded. `stage-build.sh` takes `KERNEL=` and checks the modules golden (modules.dep, mlx4_en). A staged fetch now writes its kernel tree on the stage's own drive, not the release build's `/build/stormcos` (reached only once the fetch worked)
- **fix:** A staged stormpump no longer starts stormrdp and stormcluster by default (`ABSENT` defaults to them under `ONLY`), because no release can carry their goldens until stormcentral's compose reads a current image.toml (stormcentral#86). 11.61 on server1 started both, chrooted into empty `/pallets/<name>` ("failed while entering the root (errno 2)") and showed two Failed pods (#217). `ABSENT=` (empty) stages them; the default goes when #86 lands. `stage-build.sh` checks both cases

### 2026-10-02
- **docs:** Refreshed from the code since 09-25. README: stormcluster (:9102, stormcast, every profile), per-service stormd ports (port + 100), stormcert :9098, hubble-relay :4245, stormimds' `/admin/health`, the `data1` pallet; `sno` starts every service but stormipmi, and the storage spec is a subset whose boot.d still starts what it lacks (#77). BOOT.md: the boot.d units in order and the modules loaded by name (`mlx4_en`, #211; the VM modules); `build-image.sh` no longer exists. CLUSTER.md: stormcluster drives joins (owner, #47); rustkube-node/cadvisor/network-operator/system-operator rows corrected; the `stormblock.storm.io` CSIDriver object is not a driver. SECURITY.md: stormcluster (stormcluster#5, filed: plaintext, anonymous writes) and stormrdp listeners. SECRETS.md: stormipmi's token; anonymous admin on `bastion` too. METRICS.md, `ironprom-node.yml`, `check-metrics.sh`: stormd of stormrdp (:9201) and stormcluster (:9202). ADDING-A-COMPONENT.md and goldens.md: fourteen edits, `$SRC_DEFAULT` source, a free example port (9099 is vmimages'), stormconsole's `/admin/healthz`, the full blanks loop; goldens.md's `PROFILE`, `STORMCONSOLE_START`, `FW_PROFILE=all`. deploy/test/README.md: every test script, and the sqlite PVC is a stormblock volume (the built-in class). RUNTIME.md: six domains. **test:** `test-add-component.py` checks the `ONLY` carried-services edit

### 2026-10-01
- **docs:** BOOT.md's clock section: the firmware (stormbootx#77) and initramfs (stormblock#251) steps are done, so stormcert and fastetcd start on a stepped clock; initramfs blob-94e089eaf1dcb4ee carries stormblock@0e94c0d (#213)
- **fix:** `scripts/add-component.py` defaults a new component's source to `$SRC_DEFAULT/<name>` like every other component, not `/root/<name>` (found adding stormcluster, #210)
- **feat:** stormcluster, the day-2 cluster operator, runs on every node (#47, #210): a service unit (host networking, `/data/stormcert` and `/etc/stormcos` with the release manifest read-only), a start line beside stormdrive's so it isn't sno-only, its golden, `-data` and `-logs` in image.toml, and the build recipe. `stage-build.sh` checks the unit and the start line. The storage appliance image's members follow #77, as stormdrive's do
- **feat:** The node keeps its clock and the hardware clock (#213). `boot.d/00-timesync` runs `deploy/node/timesync.sh`: a build-date floor when the clock is clearly wrong (the X9 blades have no RTC battery), busybox ntpd from the DHCP-offered servers then fixed ones, and the RTC written back (UTC) on every step, stratum change and 11 minutes via ntpd's `-S` hook, logging each step's size. The early step before stormcert and fastetcd is the initramfs's (stormblock#251). `deploy/test/timesync.sh`; `stage-build.sh` checks the unit and the filled-in floor
- **fix:** The running system loads `mlx4_en` (stormpump golden, `/etc/modules-load.d/stormcos.conf`), so a Mellanox ConnectX-3's Ethernet port appears (#211, P0). `mlx4_en` has no modalias, so device discovery loaded only `mlx4_core` and the port never showed up on the X9 blades. `stage-build.sh` checks it. The initramfs half is stormblock#250

### 2026-09-30
- **docs:** Refreshed from the code (#196): README rewritten for the node as it is (boot chain, pallets and slabs, services and ports from stormcentral's registry, PVCs = built-in `stormblock` class, how goldens and releases are built now), with the 2026-08 audit and plan moved to `docs/history/2026-08-readme.md`; goldens.md (stormcentral as the way in, fedora = clone of fedora-base, the stage harness, the switches, per-build drives, and no on-node verification yet); STORAGE.md (the layout since 11.34; growth and the pressure backstop done); FORGE.md (nodes boot from forge, builds write into it, #187); RUNTIME.md and ARCHITECTURE.md marked for what shipped and what is history; CLAUDE.md drops the root build instructions; BOOT.md's boot chain (no shim; stormpump starts the engine and sbregistry; stormbootx attaches; forge boots machines; no stormnetboot) and CLUSTER.md (no `rd.stormblock.ntp=`: time servers come from DHCP option 42); README notes stormconsole's always-passing `/admin/healthz` probe (#102). dm-verity, promised by Rule 5 and untracked: #197
- **docs:** CLUSTER.md's custom-resource table separates what exists from design (#80): `Network` and stormblock-operator's `WanderingVolume`/`VolumePolicy` exist; `StormVolume`, `StormSnapshot`, `StormTemplate`, `StorageDevice`, `NodeStorage` and the registry kinds are design, with no CRD anywhere. ADDING-A-COMPONENT.md's `--optional` example says stormipmi runs on one node only until it has leader election (stormipmi#3)
- **chore:** Stale references (#79). `build-goldens.sh`: the unused `RUSTKUBE_VERSION` is gone; the CoreDNS comment no longer calls stormcoredns#1 live (fixed in v0.1.1) or `USE_UPSTREAM_COREDNS` a fallback (it builds nothing); sbregistry's default engine is loopback (v0.21.0), not stormblockmk; the arm64-pin reason is in the past tense (stormblock-registry#31, fixed 09-20); stormipmi's SOL console ships (v0.3.0); certificate renewal is at boot only until the golden runs `stormcert-agent renew` (#119). `80-coredns.yaml`: no upstream fallback, and the stormcoredns#6 caution for a future probe. `image.toml`: kube1's label names no versions (it said rustkube 0.7.35 + fastetcd 1.0.7). `editions/kubernetes.toml`: marked as the pre-pivot plan; control plane built from source into goldens, not GHCR static pods; network-operator and stormblock-csi/operator marked not in the image. README: the 2026-08-19 audit is marked as history; the rewrite is #196
- **docs:** Node PVCs are the kubelet's built-in `stormblock` class, not `stormblock-csi` (#41): CLUSTER.md's asset table and PVC paragraph (no CSI driver on a node, by design; stormblock-csi is optional, class `stormblock-csi`, not default), its stale "missing" list, ARCHITECTURE.md's workload tiers, STORAGE.md's pool budget, and the `editions/kubernetes.toml` heading
- **docs:** ADDING-A-COMPONENT.md brought up to date (#43): building and checking go through `sc-build`, not `ssh root@dev` into `/root/stormpump`; a service component is registered in stormcentral (`component add`, #185), built with `component build`, and started by staging stormpump; a new image.toml member ships once compose reads a current spec (stormcentral#86); stormpump-era line numbers replaced by grepping `stormlb`. **fix(test):** `scripts/test-add-component.py` defaults to this repo (the build moved here on 2026-09-22), `--build-root` for another checkout
- **test:** `deploy/test/identity-survives.sh record|compare <node> <state>`: the before/after check for a reinstall keeping the node's identity (#44), through the APIs only. It checks the node CA's fingerprint, a pre-reinstall ServiceAccount token still passing TokenReview (the signing key), a hand-written control ConfigMap, and the engine's system + data slabs. `identity-survives-test.sh` runs it against a stand-in: a kept identity passes, and each failure #44 names fails
- **docs:** BOOT.md "Which image a machine boots" says how a machine is keyed today: a tag on the media, then its DNS name (DHCP option 12, else PTR), then `boothost/default` claimed with its MAC, and its SMBIOS serial only against old engines. It said serial, then UUID, and "not a MAC". A VM needs nothing special (`boothost/pvetest1`); serials aren't unique (MicroCloud), so they're aliases (#46)
- **fix:** `compose-release.py` refuses a kernel different from the previous release's unless `--kernel <version>` names it (#56). It compares the kernel the build packs (`build/manifest.tsv`) with the newest earlier published release's (its `vmlinuz` entry's `kernel <uname -r>`) before writing anything. Releases 11.28–11.31 recorded 6.17.1 → 7.2.5 → 6.17.1 → 7.2.5 and nothing said so. It also stops adding a second, spec-labelled `kernel` entry to every release manifest (it said 6.17.1 in every release since the kernel moved, #57). `deploy/test/kernel-move.sh`; docs/goldens.md, Compose
- **fix:** A pallet that carries a kernel is labelled with that kernel's version, taken from the build's manifest (`kernel <uname -r>`, less the arch), not from a hand-written `version_label` (#57). `kernel1` said `6.17.1-300.fc43` in stormuefi's boot ladder while it booted 7.2.5-100.fc43. `compose-release.py` derives the label and refuses a spec label that disagrees, before writing any pallet; `image.toml` and `image-storage.toml` drop the stale label. `deploy/test/pallet-label.sh` checks it. stormcentral's compose, which makes today's releases, takes the label from image.toml verbatim: stormcentral#219
- **fix:** stormdbase goldens link exactly the applets their stormd has, asked of it at build time with `stormd --list-commands`, instead of a hand-kept list (#66). The list had `ps`, which is only a built-in of stormd's ssh shell: `/bin/ps` in any component container fell through to starting stormd as init, spawning the container's start order beside the real PID 1 and orphaning it when the API bind failed (stormd#11, #23). The goldens now also link `export`, `unset`, `type` and `lsof`, which stormd provides. `stage-build.sh` checks every stormdbase golden's links against its own stormd. stormcentral's copy of the list, used for service goldens, is stormcentral#17
- **feat:** The release scripts send forge's engine token (#89, stormblock#107): `build-goldens.sh` (`gv_api`, and sbregistry's conversions via `STORMBLOCKMK_API_TOKEN`), `compose-release.py` (the `Engine` class, so `boothost.py` too, and `set_boothost`'s PUT and read-back), `publish-to-forge.sh`'s engine calls, `which-release.py` and `release-notes.py`. The token is found as stormblock's CLI finds it (`$STORMBLOCK_API_TOKEN`, `$STORMBLOCK_TOKEN_FILE`, `/etc/stormblock/api_token`, `/var/lib/stormblock/api_token`); with none, no header is sent, so an open engine keeps working. `deploy/test/engine-token.sh` runs each client against a stand-in engine that requires the bearer. docs/goldens.md, "The engine's token"
- **feat:** kube-controller-manager and kube-scheduler have a liveness probe: stormd probes their own `/healthz` on `127.0.0.1:10257` and `:10259` (plain HTTP, as rustkube serves it) and restarts a process that stops answering. The comments that said they listen on nothing are corrected; `stage-build.sh` checks the probe (#78)
- **fix:** The release ESP is a valid FAT for its size (#188, P0). `compose-release.py` formatted the 64 MiB ESP `mkfs.vfat -F 32` on a 4096-byte-sector volume: 16,384 clusters under a FAT32 boot sector, which UEFI firmware (OVMF, the X9 blades) and stormbootx read as FAT16 with no root directory, so nothing booted. It is now FAT16 (`-F 16 -S 4096 -s 1`; FAT32 only from 512 MiB), the boot sector is read back and a type that disagrees with the cluster count is refused, and the format is part of the ESP volume's name so the old `esp-<hash>` is never reused. `deploy/test/esp-fat.sh` checks it; a new base must be composed to carry it
- **fix(test):** `deploy/test/stage-build.sh` works again after the tar-less stage build (stormcentral#128): it stands in for the platform, answering each `@@NEED` with a directory bind-mounted at `$STAGE_OUT/<name>` in a user and mount namespace of its own (no root), and its checks read the goldens' trees, check each fits its asked-for size, and recompute the content digest. fedora (a clone of fedora-base) needs `STAGE_IN` and leaves the default `ONLY` (#184, #130)

### 2026-09-29
- **feat(node):** `boot-ok` (stormpump golden, `boot.d/90-boot-ok`, `deploy/node/boot-ok.sh`) marks the boot pallet the node booted from successful, once the engine has been healthy for 5 minutes. The pallet is named on the command line by `stormuefi.pallet=` (stormuefi 0.8.0, stormuefi#13). A 404 (a network boot from a fresh clone) and an older loader with no GUID mean nothing to mark; any other refusal retries. `deploy/test/boot-ok.sh` runs six cases against a stand-in engine, and `stage-build.sh` checks the unit and script are in a staged stormpump. This is the half of stormuefi 0.7.0+ that has to ship first (#130)

### 2026-09-28
- **test:** `tools/fs-scale` measures mkfs.ext4.rs at ac2479b (bounded format memory, mkfs.ext4.rs#10) and records a finished format when the checker dies. docs/STORAGE.md: 256 TiB now formats in 1.15 GiB (was 17.6), 1 PiB formats in 154–169 s, and 1 PiB fsck aborts on its 32 GiB block map (mkfs.ext4.rs#11) (#91)
- **fix:** `KERNEL=<n-v-r>` fetches from the release the n-v-r names (`…fc44` → `--releasever=44`), not the build host's: a staged kernel golden for 7.2.7-200.fc44 failed to download on the Fedora 43 build box
- **fix:** Staged kernel goldens (`modules`, `gpu`, `misc`) do not need stormblock: the platform builds the initramfs from the modules golden itself
- **fix:** `tree_digest` is defined before any recipe runs: a staged golden sealed earlier in the script than its old definition (fedora-base) failed with "tree_digest: command not found"
- **feat:** The kernel goldens (`modules`, `gpu`, `misc`) build in stage mode from `KERNEL=<n-v-r>`: Fedora's signed kernel-core/kernel-modules RPMs, signature-checked, with dnf's cache and state on the build's own drive and no `/build/cache` (the goldens are what is kept). stormcentral drives it: catch up to the newest stable kernel, then follow Fedora 60 days behind
- **chore:** Retired `crates/stormcos-compose`, the pre-pivot rspacefs/edition image pipeline, and `containers/store-packer`, which only fed it (#42). Images are built by `stormblock image build` from `deploy/image.toml`; nothing in `deploy/`, `scripts/` or CI ran the crate. The workspace is now `stormcos-manifest` alone: the unused workspace deps (stormblock, rspaced-oci/-pack, tokio, clap, …) are gone and `Cargo.lock` holds only its graph. `editions/kubernetes.toml` stays as the stale plan the CI runtime-only lint reads; ARCHITECTURE, RUNTIME and drivers docs no longer name the crate
- **BREAKING:** No podman anywhere in the golden build (owner: "lets get rid of podman"). The fedora golden is installed by `dnf5 --installroot` straight into the golden (Fedora release `FEDORA_RELEASE`, package list `FEDORA_PACKAGES`): no base image, no container runtime; 154 MB against 512 MB, about 20 s. Stage mode runs as root in the build user's own namespace with `unshare --map-root-user --map-auto` instead of `podman unshare`. The unused `golden_from_image` is removed. Upstream container images stay sbregistry conversions
- **feat:** fedora is two goldens: **`fedora-base`**, the dnf-installed userland (sshd, keys, console), built once and reused; and **`fedora`**, a copy-on-write **clone** of fedora-base that the platform makes, with the platform's CLIs (stormblock, sbregistry, stormdrive, sc) added from their own goldens and sealed as a new golden (owner: "clone it, and then make it a new golden"). A new CLI golden is a new fedora in seconds, with nothing compiled or copied but four files. `clone_golden` asks the platform for a clone (`@@NEED {kind:"clone",from}`); inputs arrive in `STAGE_IN`, and stormd is taken from `$STAGE_IN/stormd` when present
- **feat:** stormd comes from its golden: the platform passes `STORMD_STATIC` (bin/stormd of the stormd input golden, mounted read-only) and a stage build never compiles stormd (stormcentral#128). Without it, stormd is still built from `STORMD_SRC` for a local build
- **feat:** Stage builds write straight into goldens the platform makes (stormcentral#128). `mkfs_golden` asks for each one on stderr (`@@NEED {name,size,kind}`) and waits for it to be mounted at `$STAGE_OUT/<name>`. The mount is idmapped, so root's files are root's and fedora's owners are its own. `seal` flushes and reports a content digest (`@@CONTENT`); the platform checks, digests and seals the volume. `STAGE_OUT` is required with `STAGE_DIR`
- **BREAKING:** No archives anywhere in the golden build. `golden_from_tar` is replaced by `golden_from_dir` (a staged tree copied into the golden), and stormdbase, flowsdn and coredns stage a tree and never tar it. The "unchanged" skip keys on a deterministic content digest of the tree. `golden_from_image` and the fedora golden copy the container's root through `podman mount`, not an export pipe
- **feat:** fastetcd is built from source at the fetched commit, like every other component of ours; the GitHub release download and `FASTETCD_VERSION` are gone (owner: nothing is downloaded from GitHub releases). The unused `load_release_image` is removed

### 2026-09-27
- **docs:** `docs/SCALE.md`, PB/EB scale level by level (#93). Each level's state, what is measured, what is left, and the owner decisions it waits on (stormblock#156, #158; stormcos#92).
- **fix(node):** stormrdp is in the list of services a staged build treats as carried by the release, so a staged stormpump defines and starts it (#69). `scripts/add-component.py` now makes that edit too, and `stage-build.sh` fails when the stormrdp unit is missing.
- **feat(node):** stormrdp is in the image (#69). Its three goldens are in image.toml and the command line, and its unit gets the host's `/run` (for `/run/stormvm`) and tier-0 read-only. It starts on sno. Its config reads the node CA and `/data/stormcert/stormrdp.token`, which the apiserver golden mints with `stormcert-agent sa-token` for `kube-system/stormrdp`. `deploy/manifests/86-stormrdp.yaml` binds that ServiceAccount to `create tokenreviews` only. `stage-build.sh` checks the unit, the start line and the token.
- **docs(storage):** PB-scale measurements in `docs/STORAGE.md` (#91). ext4 (mkfs.ext4.rs) formats and checks clean to 256 TiB. The default inode count wraps at 256 TiB (mkfs.ext4.rs#9) and format RAM grows about 8 KiB per group, so 1 PiB does not fit in 32 GiB (mkfs.ext4.rs#10). e2fsprogs and XFS are compared to 16 TiB. Nothing forces XFS.
- **feat(node):** `PROFILE=bastion` (#90). The bastion runs the control plane, registers tainted `storm.io/dedicated=bastion:NoSchedule`, and starts stormconsole, stormlb, cadvisor and stormipmi but no stormstorage, vmimages or stormvm. stormipmi gets the engine token and a `[stormblock]` pointing at the local engine. `docs/BASTION.md`; `stage-build.sh PROFILE=bastion` checks it. Forge mode on a node's engine is stormblock#206, and stormcentral staging a bastion is stormcentral#112.
- **test(storage):** `tools/fs-scale` measures ext4 (mkfs.ext4.rs on a sparse in-memory device, to 1 PiB) and e2fsprogs/XFS (sparse files, to 16 TiB): format and check time and RAM (#91).
- **fix(node):** the vmimages unit mounts the host's `/run/stormblock` read-only and sets `STORMBLOCK_TOKEN_FILE` (#147, missed by #104). Its engine calls got 401, so placements never finished and no VM started on 11.51. Every other unit that calls the engine already had the token. `stage-build.sh` checks vmimages and now wants 7 consumers.
- **docs(security):** every gap in `docs/SECURITY.md` now names its own issue: filed stormd#31, stormd#32, stormdrive#19, stormconsole#47 and #48, vmcloud-image-operator#16, stormblock-registry#55, stormlb#14, stormblock#203, stormcos-cilium#10, rustkube-node#89, and #146 (fastetcd mTLS, after stormconsole#47) (#81).
- **fix(node):** the kubelet serves :10250 with a certificate from the node CA, not a self-signed one (#81). The apiserver golden mints `kubelet-serving` (node name and address as SANs), and the kubelet takes `--tls-cert-file`/`--tls-private-key-file`. `stage-build.sh` runs the mint and checks the pair; its one-shot runner now fills `${NODE_IP}` too. A first boot can still race to the fallback (rustkube-node#89, stormd#31).
- **feat(build-farm):** `deploy/build-farm/buildvm.sh <node>` gives a build-farm blade its buildbox2 VM (#144): namespace `build-farm`, a `work` claim of the stormblock class (the blade's own drive) at `/work`, cloud-init with the build key, the VM sized to the node minus a reserve, a MAC fixed per node for a DHCP reservation; idempotent, `DRY_RUN=1` prints. `docs/BUILD-FARM.md`; `deploy/test/build-farm.sh` checks it offline.
- **docs:** #135 diagnosed: the registry and stormstorage left stormpump's running set 12 minutes into the boot and were never restarted (PID 1 EMFILE); root cause filed as stormpump#54 (P0).
- **test(security):** `deploy/test/check-security.sh` scans every port on a node and fails any plaintext, non-node-CA or anonymous listener; first run on 11.51: 35 of 36 open ports break the rule (#81).
- **docs(security):** `docs/SECURITY.md`: every listener on the Dell (11.50) with TLS, anonymous access, callers and the issue per gap; fastetcd plaintext on the node address and every stormd API unauthenticated are the worst (#81).
- **test:** `deploy/test/check-boot-starts.py`: every `start` line in the staged stormpump names goldens the profile's image spec mounts; `stage-build.sh` runs it and takes `PROFILE` (#77).
- **fix(node):** the controller-manager, scheduler and kubelet reach the apiserver with their own client certificates (system:kube-controller-manager, system:kube-scheduler, system:node:<name>), minted by the apiserver golden with stormcert `client`; the apiserver takes `--client-ca-file` (#76, step 1). `deploy/test/stage-build.sh` runs the one-shots and checks the certificates.
- **fix(test):** `ironprom-node.sh` finds ironprom in cargo's target directory (#141); the node config drops `external_labels`, which ironprom rejects (ironprom#43).
- **feat(metrics):** the node scrapes itself (owner, #64): `deploy/metrics/ironprom-node.yml` covers every level over loopback with node-local tokens; `deploy/test/ironprom-node.sh` runs ironprom on it and against the Dell.
- **feat(test):** `deploy/test/check-metrics.sh` probes every metrics endpoint a node should serve and names the issue owning each gap; `docs/METRICS.md` is the map, measured on 11.50 (#64).
- **docs:** #62 blocked on stormcentral#86 (compose pinned to image.toml f2af020; picks with no member dropped) and two owner decisions; plan on the issue.
- **docs:** #60 blocked on stormcentral#73 (the ssh + `sc get nodes` install check); everything else is in 11.50.
- **chore:** `.gitignore` covers `tmp/`, the session scratch directory.
- **fix(node):** stormconsole and stormstorage are given the engine's token in
  the config each one reads (#94). The #104 mount and `STORMBLOCK_TOKEN_FILE`
  were not enough: the console reads only `[stormblock] token_file` and
  stormstorage only `[local] token_file`, so on a v18+ engine the console's
  Storage section read 401. `deploy/build-goldens.sh` sets both;
  `deploy/test/service-configs.sh` checks them.

### 2026-09-26
- **fix(node):** every caller of the storage engine can read its token
  (#104). Since stormblock 19 the engine refuses unauthenticated calls, and on
  11.44 the registry, kubelet, stormstorage and stormconsole all got 401. The
  registry, stormdrive, stormstorage and stormconsole units mount the host's
  `/run/stormblock` read-only. Those four plus the kubelet and stormvm (which
  already have the host's `/run`) set
  `STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token`, and the registry
  is also given `SBREGISTRY_STORMBLOCK_TOKEN_PATH`. The kubelet, stormdrive and
  stormvm still have to present the token; that is tracked in their own repos.
  docs/SECRETS.md, "Credentials a node mints for itself".


### 2026-09-25
- **docs:** `docs/storage-story.md` — the storage story for market: one storage system from a disk to an exabyte rack (160 × 256 TB shelves, 1 PB drives), instant CoW volumes, per-volume redundancy across drives/shelves/racks, ext4 and XFS in our own Rust, Kubernetes-native claims, every drive known, the bastion, secure by default — with a status table tying each claim to shipping code or its issue
### 2026-09-25
- **fix(build):** the rustkube-apiserver golden is 80M, not 48M: its 46.5 MB
  of content left no room, and the first write at attach hit ENOSPC (#75).

### 2026-09-24
- **test(build):** `deploy/test/stage-build.sh` passes for all five goldens
  stormcentral stages, fedora included, now that rootless podman runs on dev
  (#58).
- **feat(build):** staged builds (#58). `STAGE_DIR` + `ONLY` build only the
  named goldens, as the build user, from trees fetched at a commit, into
  `$STAGE_DIR/<name>.tar` with `.size`, `.kind` and `manifest.tsv`. No forge,
  no mounts, no root: the script re-execs under `podman unshare`, so the fedora
  export keeps its owners and modes. Preflight builds only what the named
  goldens need; under `ONLY` every node service counts as carried by the
  release (`ABSENT` to say otherwise), so a staged stormpump's boot.d matches
  a full build's. Registry-converted goldens (busybox, cilium) cannot be
  staged. `deploy/test/stage-build.sh` fetches and stages the five goldens
  stormcentral asks for. Also: stormpump, the fedora CLIs, stormcert, sc
  and stormcoredns are found through `target_dir`, not `<src>/target`.
  Every golden's recipe digest moves once (the helpers changed), so the next
  release build rebuilds all of them.
- **feat(login):** `sc` on a node's ssh login is configured for the node on
  first login (#60). The fedora container mounts `stormcert-data` read-only at
  `/data/stormcert`, and `/etc/profile.d/sc.sh` writes `~/.sc/config.toml`
  (context `node`, `https://127.0.0.1:6443`, `ca = /data/stormcert/ca.crt`,
  the token from `node-admin.token`) when it is absent and the token exists.
  The `stormcertdata` volume moved to its own unit, `15-stormcert`, ahead of
  every unit that mounts it. The apiserver golden runs
  `stormcert-agent node-admin-token` as a one-shot after `stormcert-sa`
  (`on_failure = "ignore"`: a failed mint leaves the login unconfigured, not
  the apiserver down). Needs stormcert ≥ ec56d7b (stormcert#5), rustkube ≥
  eea726b (rustkube#79) and sc ≥ e269386 (sc#3) in the build's sources.
### 2026-09-24
- **fix(release):** `set_boothost` refuses a release whose volume does not
  exist. The label read-back passed for a release whose build had been killed,
  the node was wiped, and it booted the previous release.

### 2026-09-23
- **fix(release):** repointing boothost retries and is verified by reading it
  back (`set_boothost`, also `deploy/boothost.py <tag> <version>`). A single
  PUT timed out while the engine was busy after a publish, and twice the node
  was wiped and booted the previous release.
- **feat(release):** `deploy/release.sh <version> [--boothost TAG]` builds and
  composes in one foreground run, with timings and a real exit status,
  instead of a marker file polled from outside.
- **revert(image):** `sg3_utils`, `lsscsi` and `smartmontools` are out of the
  fedora login container again. Formatting and partitioning drives belong to a
  stormdrive worker with an API, built for shelves of hundreds of drives, not
  to a command line (stormdrive issue).
- **feat(storage):** PVCs work on the built-in class: a claim is a CoW clone of
  a blank, of another claim, or of a golden (`dataSource`); sizes up to 1 TiB;
  the node's data containers are listed as bound claims in `kube-system`; the
  node reclaims released claims. A `CSIDriver` for `stormblock.storm.io`
  (`attachRequired: false`) stops VolumeAttachments nobody would handle.
  (rustkube 7dfae5c, rustkube-node 3f1f7d2.)
- **fix:** persistence across a power cycle, verified on the R230 (stormblock#118,
  fixed in stormblock v16.0.1). 11.31 through 11.33 were built to test it; 11.33 is
  the release the node runs. The node now installs itself onto its disk (flow-over)
  and boots from it: a ConfigMap written 15 s before a hard power cut survives,
  and fastetcd reads back its raft state. All builds pin kernel 7.2.5-100.fc43
  (#56).
- **fix(goldens):** a kernel fetch stages beside the tree and swaps only once
  the RPMs are in hand, signature-verified, unpacked and depmod'ed. It used to
  clear `kernel-root` and `kernel-rpms` first, so a fetch the mirrors could no
  longer satisfy (7.2.5, the kernel 11.28 runs) destroyed the only copy. It
  now looks in `/build/cache/kernel/<nvr>` first and keeps what it built on
  there (#56).
### 2026-09-22
- **feat:** stormipmi joins the image as an **optional** component — golden
  (64M), `spec` stanza with the `stormcertdata` mount, `-data`/`-logs` in the
  data and system halves, cmdline mounts — and no start line: bare-metal host
  management runs only on a node given `start stormipmi`. Port 9097, probe
  `/healthz`.
- **feat:** `add-component.py --optional` — bundle a component (golden,
  `spec`, `-data`/`-logs`) without a start line, so it ships in every standard
  image and runs only on a node given `start <name>`. Tested in
  `test-add-component.py`; documented in `ADDING-A-COMPONENT.md`. For
  stormipmi, which is opt-in.
- **feat:** the golden build system moves into this repo — `deploy/`
  (`build-goldens.sh`, `compose-release.py`, `image.toml`, `manifests/`,
  `check-image-spec.py`, `verify-build.sh`) and `docs/goldens.md`, which is now
  the one authority for how a release is built. It lived in the stormpump repo,
  which was backwards: stormpump is one component of a node, and a component
  repo owning the build that assembles every *other* component's golden is an
  inversion that showed — rustkube-node grew a second golden builder that
  disagrees with it, nine repos that ship a binary in a golden say nothing
  about how, and the process document was referenced by no file in the
  workspace.
- **fix:** `add-component.py`'s port guard matched the literal
  `listen = "0.0.0.0:<port>"`, so it stopped seeing stormlb when that changed
  to `auto:80` and would hand out port 80 twice. That collision is not
  hypothetical — stormimds took `169.254.169.254:80` while stormlb held
  `0.0.0.0:80`, and the loser started, bound nothing and crash-looped. It now
  matches any listen address, since the port is what conflicts.
- **chore:** `STORM_BUILD_ROOT` prefers `/build/stormcos` but keeps using
  `/build/stormpump` while that is the directory on disk. It holds the golden
  stamps and the ledger; renaming it blind would orphan every stamp, rebuild
  all 61 goldens and lose the build history.
- **feat:** `scripts/check-secrets.py` — a commit carrying key material is
  refused, as a pre-commit hook (`scripts/install-hooks.sh`, via committed
  `.githooks/`) and as a CI job. Catches private keys, SSH public keys and
  certificates, AWS/GitHub/Slack tokens, kubeconfig client keys, JWTs, PKCS#12,
  key-shaped filenames, and high-entropy `password`/`token`/`secret`
  assignments — while letting through env references, placeholders, sha256s and
  argon2 hashes, which a repo documenting authentication has to be able to
  write. `--self-test` asserts both halves. Verified against the real case: it
  flags `keys/qe.pub` and `keys/stormcos.pub` as they existed before removal.
  The rule was already written down; what was missing was anything that
  noticed, which is why those two sat in the tree for a month. See
  `docs/SECRETS.md`.
- **docs:** the golden build process is written down, once, in
  `docs/goldens.md` (written in stormpump that morning, moved here the same
  day) — phases, what the golden key does and does not
  cover, editions, and the failure modes. An audit found that document
  referenced by *zero* files in the workspace, so pointers were added and
  issues filed against every repo that ships a binary in a golden without
  saying so (10) or that documents a retired path (6: rustkube-node's second
  golden builder, stormlb's systemd claim, stormcoredns and
  stormblock-registry on mkube, fastetcd on GHCR, stormboot's mkube TODOs).
- **chore:** `scripts/build-base-rootfs.sh` and `scripts/build-edition-layer.sh`
  removed. Both were executable and undeprecated, and described the Rocky 10 /
  systemd PID1 / erofs image superseded on 2026-08-23 — the first thing found
  by anyone grepping this repo for how an image is built.
- **chore:** `keys/` removed — `qe.pub`, `stormcos.pub` and their README. The
  README stated that every stormcos image bakes `qe.pub` as `storm`'s
  `authorized_keys`, so QA could always reach a booted node over SSH with
  passwordless `sudo`. `build-base-rootfs.sh` was the only thing that ever did
  that, and it built the superseded image; nothing in the golden build took the
  job over. The keys were public, so nothing leaked — what was wrong is that
  the repo documented a live access path for a node that has not had one for a
  month. A dead credential that claims to be live is worse than no credential:
  it is relied on, and it is the last thing anyone thinks to check. The only
  remaining references are in `stormcos_builder`, which is marked obsolete.
- **feat:** a machine's boothost key is read from SMBIOS — serial first, UUID
  second (#46). A Dell's serial *is* its service tag, so nothing about the
  hardware path changes; a VM has no serial and now boots on its UUID with no
  configuration at all. `make-testbed.sh` additionally sets each VM's name as
  its serial, in the same field a service tag occupies, so `boothost/` keys are
  readable and the node needs no special case for virtualisation.
- **docs:** BOOT.md says what identifies a machine, in one place, for hardware
  and VMs both — including why it is not a MAC.
- **feat:** `scripts/make-testbed.sh` — four VMs on pve, two per edition, for
  the multi-node case a single node cannot test. A pod network on one node is
  a bridge and some veths; on two it is encapsulation, two agents that have to
  agree about who owns which address, and a datapath that has to survive one
  of them restarting. Two per edition and both editions at once, because a
  difference seen between two runs on one pair is as likely to be the run as
  the edition. They cannot boot a release yet: the boothost synonym is keyed
  on a service tag and a VM has none (#46).

### 2026-09-21
- **docs:** 11.03 — the node has a pod network again. 11.02 booted, took a
  lease and reported `Ready` while Cilium sat at "unable to determine direct
  routing device" and CoreDNS never got an address: the initramfs asks for
  `stormbr0` with `ip link add ... type bridge`, which does not autoload
  `bridge.ko` on that path, so the kernel answered `RTNETLINK answers: Not
  supported` and the node kept its address on the raw uplink. `modprobe
  bridge` now runs first (stormblock@281de3b). On 11.03 `stormbr0` is up with
  `eth1` as its port, all 19 pods are Running, and CoreDNS answers
  `kubernetes.default.svc.cluster.local` → `10.96.0.1` from `10.0.0.155`.
  Bonding stays off by default until it is driven by something that can retry.
- **feat:** `release-notes.py --build-root` reads the release's components from
  the build manifest instead of the engine, so notes can be generated for a
  release that has not been published yet. `compose-release.py` takes the
  notes as an *input* (`--notes`), and the tool would only read a release that
  already existed — a chicken-and-egg that meant notes for the release being
  cut got written by hand.

### 2026-09-20
- **feat:** `scripts/add-component.py` — generates the twelve edits that add a
  component to the image (#43), with `scripts/test-add-component.py` beside
  it. Dry run is the default and the diff is the primary output: twelve edits
  over 4,300 lines of shell and 600 of TOML is not something to hold in your
  head. It refuses the three mistakes that are invisible until a node boots —
  a hyphenated name, a duplicate name, a port already in use — and runs
  `check-image-spec.py` after writing.
- The load-bearing test is the fixture one: the generated boot.d stanza is
  compared against `stormlb`'s, which was added by hand. Templates that drift
  from the tree would generate a component subtly unlike every other service,
  and nothing would look for it.
- **docs:** `docs/ADDING-A-COMPONENT.md` — how to put a component into the
  node image (#43). The recipe previously existed only as an example to copy,
  and you had to already know which example and which lines: adding a service
  is twelve edits across `build-goldens.sh` and `image.toml`. Covers the three
  ways in and how to choose, the `<name>`/`-data`/`-logs` triple, sizing, the
  health probe, and what the build audit refuses.
- The two traps are documented first because both are invisible until a node
  boots: `-data` belongs to the `data1` pallet and the `[[data_slab.golden]]`
  list, not `system1`/`[[slab.golden]]` — get it wrong and the next install
  destroys the service's state, which is the whole reason the data slab
  exists. A third is recorded that nothing else states: the blanks loop
  derives its guard by uppercasing the component name, so a hyphenated name
  produces an invalid variable, the guard never matches, and the `-data` and
  `-logs` filesystems are silently never cut.

### 2026-09-20 — 10.86
- **fix:** 10.85 shipped a rebuilt `sc` and booted the old one. The fedora
  golden — where `/usr/local/bin/sc` lives — was keyed on its base image and
  the build recipe, not on the four CLIs it bakes in, so a new `sc` left it
  "unchanged". The build skipped it, the release composed, the node booted,
  and nothing reported the discrepancy. Its key now covers each binary, with
  a missing one keyed `absent`; the tool list is read once by both the key
  and the install loop.
- Verified on the R230: 18/18 pods `1/1` with zero restarts, hubble-relay
  listening on `:4245` and connected to peer `storm-06f96d` at
  `192.168.30.2:4244` — it had never started successfully before this.

### 2026-09-20 — 10.85
- **fix:** hubble-relay has never started. It exited on every boot with
  `unknown flag: --config`, and since a container in CrashLoopBackOff does not
  change a pod's phase, `get pods` showed it Running throughout. Upstream
  passes `serve` alone; the relay already defaults to the path the flag named.
  Verified against the pinned cilium 1.20.1 chart. It also now has the
  writable `/tmp` upstream gives it — needed here regardless, because the root
  is a sealed golden.
- **fix:** `sc get nodes` printed an empty STATUS column, because it read
  `status.phase` and nodes do not have one. State now comes from the `Ready`
  condition, `Unknown` kept distinct from `NotReady`. AGE is an age rather
  than a raw timestamp. `sc get pods` gained READY, RESTARTS and IP — the
  columns that made the relay's crash loop visible.
- **fix:** the build ledger recorded `0 0` goldens and binaries for every
  release ever composed; bash was expanding awk's `$1`. Per-build manifests
  are intact, so earlier releases remain recoverable.


### 2026-09-08
- **release:** **stormcos-sno 10.62** — a node boots, runs, and can now be watched. Confirmed on the R230 repeatedly overnight: firmware claim, kernel, appliance found through DHCP option 17, slab attached, forty-odd volumes mounted, `switch_root`, apiserver, controller-manager, scheduler and kubelet all ready, and every service port answering.
  - **the serial line is `/dev/console`.** Kernel messages go to every `console=`; userspace follows the last one, and it was `tty0` — so everything after `switch_root` went to a monitor and the serial log stopped dead at 20.7 seconds, right where the interesting part starts. On a headless fleet the serial line is the only log there is.
  - **5 of 5 PVC blanks sealed**, from 0 of 6. Three faults wearing one message: the blanks were never marked `template = true`, so a node had every blank it needed and no way to know which they were; the engine adopts blanks from the slab only on the `serve` path, while a node that takes its devices from the initramfs comes up through `handle_adopt_ublk`; and the registry looks a blank up by *name*, `pvc-ext4j-<mib>m`, while the image called it `pvc-1M`. Nothing was ever missing — the two sides had different names for the same thing.
  - **`/api/v1/health` exists.** The node probes every candidate appliance address with it and the engine had never had one, so it answered 404 exactly as a machine that is not an appliance does, and the node rejected the correct address DHCP had just handed it.
  - **`SBREGISTRY_PVC_SIZES` matches the image.** The registry defaulted to a ladder including 5G and 10G, which do not fit an 8 GiB data slab.
  - **the recipe is part of a golden's key.** It was a hand-bumped number and the discipline failed the first time it was tested: the ladder is configured in a `boot.d` unit the build writes into the stormpump golden, and stormpump's key was the digest of the stormpump binary, which had not moved. The build skipped the golden, the fix did not ship, and nothing said so.
- **infra:** the g16 DHCP pool serves the appliance as option 17 (`root_path`), replacing a legacy iSCSI target, so a netbooting node is handed its appliance with no DNS involved. The six machines with their own reservation `root_path` are unaffected.
- **note:** the machine has **one** drive — `/dev/sda`, a 2 TB WD20EFAX behind the LSI SAS3008 — plus the iDRAC virtual floppy, which answers `ENOMEDIUM`. Redundant boot across two drives cannot be tested here.

### 2026-09-07
- **release:** **stormcos-sno 10.53** — the node finds its appliance. 10.52 reached Linux on the R230, chose the live 25G port over the dead one, bridged it, took a lease, and then asked the network where its appliance was — and said exactly what it had tried: `no engine at http://boothost:9090`, then the lease's next-server and the DHCP server, neither of which is the appliance here. Three candidates where there should have been four. The missing one is the name qualified with the network's domain, and it was missing because the domain was: a DHCP server may send option 15 (one domain name) or option 119 (a search list), and this network sends 119 only, so reading `$domain` found nothing and the node asked for `boothost` unqualified. It takes either now, and writes the domain down rather than recovering it by parsing the resolver configuration it just wrote. `boothost.g16.lo` resolves to forge. Nothing about this was in the image — the image names no machine and no network; the node asked its own network and got a partial answer. `boothost/C2NR0Q2` -> 10.53.
- **release:** **stormcos-sno 10.52** — every golden says which source built it. A digest says the bytes are these bytes; it does not say which source produced them, and that is the question asked when something is wrong. Moving the build to volumes had silently emptied that field for every hand-assembled golden: fifty digests recorded and, for twenty of them, nothing about where they came from. The build now refuses to report a golden that cannot say — a component's commit and the digests of the binaries it produced, an image digest, a kernel version, or `blank` said out loud. `fedora` is recorded by digest rather than by the tag asked for, since a tag is a name someone else moves. The commit and binary digests were already computed on every run and thrown away; kept, they are also the rebuild key, so a second build with nothing changed skips **40 of 50 goldens in 51s**, from 0 and 154s. `boothost/C2NR0Q2` -> 10.52. Not yet booted.
- **release:** **stormcos-sno 10.50** — built with no image files at all, and the first build that can tell what changed. A golden is a filesystem, so it is generated straight into the volume that holds it: `build/goldens` held 2.4 GB of `.img` files and now holds nothing, and 47 sealed golden volumes hold 1.49 GB. Nothing is uploaded to compose a release — every input is the golden itself. Two silent defects surfaced on the way and are fixed: a volume cannot shrink, so fourteen tightened sizes were asked for, refused by the engine and swallowed by a `|| true` (content goldens are 66% full now, from 46% at 10.41); and the content-key skip had never once fired, because the tar it keys on was rebuilt each run with fresh timestamps, so a second build with nothing changed rebuilt 45 of 50 goldens — now 11 skipped and 6 reused, with the 33 hand-assembled ones still keyless (stormpump#2). `boothost/C2NR0Q2` -> 10.50. Not yet booted.
- **release:** **stormcos-sno 10.47** — the image maps what it holds. A content golden is sealed at build time and mounted read-only for the life of the image; it never grows, and a workload that needs to write takes a PVC. It was neither sized nor formatted as though any of that were true: sized 2.2x its contents (`stormpump` 256 MB holding 22 MB, `fedora` a gigabyte holding 410 MB), and formatted with a journal — which exists to make a write survivable, on a filesystem with no writes — and 5% of its blocks reserved for root to recover a filesystem that cannot fill up. Both were inherited by every clone on every node. Fourteen goldens are now sized at their content plus a quarter, and the content ones carry neither journal nor reserve; which is which is stated per golden and never inferred from a name, and the default is `blank`, because an unmarked content golden keeps a journal it does not need while an unmarked blank would lose one it does.

      content goldens   sized 4.745 -> 3.663 GB   holding 2.18 GB
      the whole image   maps  8.10 -> 2.40 GB     against 2.35 GB of content
      a raw image       spans 8.32 -> 7.24 GB

  Two further things got it to within 2% of its own content: a golden is uploaded without its holes, so the zeros in a sparsely-written filesystem are never stored (`cni-bin` stores 3.0 MB where it used to store 256.0 MB, readback digest unchanged); and the three pinned container goldens are composed over the sealed volumes `build-goldens.sh` already wrote for them with `sbregistry golden`, instead of a second copy uploaded from the `.img` beside them — forge had been holding cilium twice. Verified by attaching it: four partitions, all 41 volumes the command line mounts plus the root, 100 volumes across the two slabs. `boothost/C2NR0Q2` -> 10.47. Not yet booted.
- **release:** **stormcos-sno 10.41** — the initramfs carries what can carry a boot, and the kernel pallet stops being rebuilt. 10.39 and 10.40 shipped a 97.5 MB initramfs where 10.35 shipped 65.7 MB, with no change to the script that builds it. The cause was the tree, not the script: an earlier build extracted only `kernel-modules-core`, and adding `kernel-modules` put every wireless driver in Fedora under `drivers/net` — which the initramfs copies whole, on purpose, so a node can DHCP on whatever card it has. Their stacks followed through the dependency closure: 802.11, Bluetooth for the combo chips, SDIO for the ones on an MMC bus. **431 extra modules, 31.6 MB, read into RAM on every boot of every node.** Proved by fetching 10.35's initramfs back off the appliance — it is still there as a content-addressed blob — and diffing the two archives. Whole classes that cannot carry a boot are now pruned (`wireless wwan can ieee802154 wan hamradio`), before the dependency closure runs so anything really needed comes back: **80.1 MB**, 59 ethernet vendors, and the only modules 10.35 had that this does not are five cellular modems. Also: a composed pallet is named by the digest of its contents and reused, so the kernel pallet survives until the kernel changes — three releases composed from identical inputs share one `kernel1-e099fa3928af91d1` at 59 slots each, all of it slab record. `boothost/C2NR0Q2` -> 10.41. Not yet booted.
- **release:** **stormcos-sno 10.40** — the image described once. Same contents, same command line, same digests as 10.39; what changed is how many times the disk says them. Every golden is declared twice in the spec and meant both times — a pallet member, and a slab golden cloned from it — and only two partitions are ever read: the ESP, and the boot pallet firmware takes a kernel, an initramfs and a command line from. `system1`, `kube1` and `data1` are opened at no point in a boot. `--layout slim` lays down the boot pallet and lets the slabs be the only copy of the rest: **4 partitions, 8.40 GB mapped against 8.41 GB of distinct content — 1.00x, from 1.98x**. The spec is unchanged; the layout is a composition choice. Verified by attaching it: all 41 volumes the command line mounts, plus the root, present. Not yet booted.
- **release:** **stormcos-sno 10.39** — one image, any machine, any network. 10.38 did not boot: it reached Linux on the R230, chose the 25G uplink, took a lease, then opened `/dev/sda` because that was all its command line offered — an empty iDRAC virtual floppy — and died on `No medium found`. What the builds that *did* boot had used was a hand-edited copy of the spec with the service tag, the host NQN and an appliance IP typed into it: an image for one machine on one network. All three are discovered now — the tag from SMBIOS type 1 serial (the field the firmware claims on), the host NQN composed from it, and the appliance from DHCP option 17, then `boothost` on the lease's search domain, then the lease's next-server, then the DHCP server, each one asked rather than assumed. The release manifest also describes the kernel and the initramfs for the first time; 10.38 listed 69 components and neither of the two that boot the machine.
- **release:** **stormcos-sno 10.38** — the first release that is assembled, not copied. Every earlier image was written golden by golden into a 32 GB file and that file into a volume; 10.38 is a map: 52 content-addressed blob volumes (written once, reused), four pallets composed over them, one shared ESP, and — new in **stormblock v13.7.0** — both slabs composed too (`compose/slab`: the superblock, slot table and `volumes.dat` written, every golden's slots the blob's slots, each first clone a CoW snapshot inside the slab). The disk is a GPT over all of it. Cost of the release: **148 slots** (148 MiB), of which 83 were the kernel and initramfs blobs going up for the first time; the slabs wrote 19 MB and 39 MB. 10.35 allocated 10.8 GB. Published with a 69-entry manifest; `boothost/C2NR0Q2` -> 10.38 (v14), 10.35 demoted to cool. Not yet booted on the R230.
  - **found on the way:** 10.36 and 10.37 (composed on 2026-09-07 morning) were never bootable — no slab partitions, and their `kernel1` pallet carried a kernel and initramfs of zeros: a failed upload had left both blobs empty, open and still exported, and the next run reused them by name. The script now reuses a blob only when it is sealed with content, withdraws a failed attach's export, and states the placement role on every compose (the empty kernel blob had been recorded `system` on a data-only appliance, which made `compose/pallet` ask for a slab forge has not got).
  - **docs:** `docs/STORAGE.md` — a release that is entirely a map, with the measurement.

### 2026-09-05
- **release:** **stormcos-sno 10.27** — the first image a diskless machine can finish booting. 10.26 got the R230 through firmware into Linux; it then died in the initramfs looking for its root on a local disk that holds no slab. 54 components, `boothost/C2NR0Q2` -> 10.27 (v5), 10.26 demoted to cool.
  - **boot:** one image serves both lives — it tries the local slab and asks the appliance when the disk holds none, so the bootstrap boot asks and the installed node stops asking, with no command line rewritten between them. The uplink is chosen by carrier and speed rather than kernel enumeration order (the R230 bridged a dead Mellanox port and sat in DHCP for four minutes). An initiator now presents the host NQN the firmware composed instead of a fleet-wide constant.
  - **microcode:** the image ships it. Nodes ran whatever their BIOS had — the R230's is dated 31 Jan 2018, with MDS, TAA, SRBDS, MMIO Stale Data and GDS all `Vulnerable ... no microcode`. `GenuineIntel.bin` (152 revisions) and `AuthenticAMD.bin` now lead the initramfs as an uncompressed cpio.
  - **stormdrive v0.8.0** — the firmware update engine, API and UI, shipping for the first time. It had never built: the `SG_IO` ioctl request type differs between glibc and musl, and the goldens build reported "not built" and carried on, so the golden was absent and stormconsole shipped without its stormdrive panel.
  - **stormconsole** with the stormdrive plugin, now that there is a stormdrive to plug in.
  - **cilium 1.18.1 -> 1.20.1**, agent and operator, with the independently-pinned `cilium-envoy` tag. `editions/kubernetes.toml` declared v1.19.6 while the golden shipped v1.18.1 and nothing caught it.
  - **provenance:** every golden's recorded source is now the one it was built from (stormpump 61c6c7a). The `coredns` golden had claimed to be upstream Go coredns when it is built from stormcoredns, and cilium claimed 1.18.1 while shipping 1.20.1.

- **release:** **stormcos-sno 10.26** — completes the 4K boot chain
  (stormcos#32). The only change from 10.25 is the ESP bootloader,
  **stormuefi 0.5.1 -> 0.5.2**. 10.25 fixed the producer side; what that
  exposed was the consumer side, where 0.5.1 read the GPT header at a
  hardcoded 512-byte LBA 1 and so found no GPT and reported **0 pallets** on a
  correct 4K image — a Dell R230 booting `boothost/C2NR0Q2` over NVMe/TCP
  reached the image bootloader and stopped there. 0.5.2 probes the GPT LBA
  size (4096, 512, 2048, and the device block size) and uses whichever puts
  `EFI PART` at LBA 1. Verified on the claimed clone a machine actually
  attaches: GPT at byte 4096, **4 STORMPAL pallets**, and `BOOTX64.EFI`
  reporting `stormuefi 0.5.2`. `boothost/C2NR0Q2` -> 10.26 (v4); 10.25
  demoted to the cool tier as a rollback target.

- **release:** **stormcos-sno 10.25** published on forge — the first image whose
  GPT and ESP match the medium it is served on. Verified on the served 4096-byte
  namespace rather than on a file: `EFI PART` at byte 4096, zeros at 512, seven
  partitions, `p1` typed *EFI System*, and the ESP mounting with `BOOTX64.EFI`.
  54 components with per-component digests; `boothost/C2NR0Q2` points at it.
  Built directly onto the volume over NVMe/TCP — nothing copied, no tarball.
- **fix:** stormcos#31, both halves, in stormblock v13.5.0. `image build` wrote
  the GPT at LBA 1 in *512-byte* sectors while every medium it lands on presents
  4096, so the header sat at byte 512 and every reader looked at 4096, found
  zeros, and concluded the disk had no partition table. The ESP had the matching
  fault — `const SECTOR = 512` — so once found it still would not mount
  (`FAT-fs: logical sector size too small for device`). Both now take the block
  size from the device. One consequence is real and correct: at 4096-byte
  sectors a 64 MiB ESP is FAT16, which UEFI accepts.
- **note:** 10.24 was published and then lost before it could be booted — a
  stormblock durability fault (a data slab's metadata region was a flat 4 MiB
  while the record it had to hold was 11 MB, and every failed write was a
  warning the operation ignored). Fixed in stormblock v13.5.0; forge's data
  slabs were reformatted with regions sized from the drive (100 MiB and 128 MiB
  per copy, from 2 MiB). 10.25 is the rebuild and it survives a restart.

### 2026-09-03
- **docs:** `docs/BOOT.md` gains **Which image a machine boots** — a
  `boothost/<service-tag>` synonym, claimed in one request that returns both the
  copy-on-write clone and the `nvme-tcp://` URI reaching it. Records why the
  mapping does not belong in DHCP, why the service tag beats a MAC, and the one
  piece still missing: the NVMe discovery log is the same for every initiator,
  though the connect already carries the asking host's NQN.

### 2026-09-02
- **docs:** `docs/BOOT.md` catches up with what forge actually is — images as
  volumes in two `role = data` slabs (800 GB SSD hot, 2 TB spinning cool) rather
  than files on a filesystem, so rebuilding the box into a stormcos node leaves
  them alone. Records that `management.advertised_addr` has to be set or the
  NVMe discovery log tells a booting machine to attach to `0.0.0.0`, that the
  pool is not published raw, and what the tier migration measured.
- **docs:** `docs/STORAGE.md` records adoption and what composition measured —
  102 volumes out of the served 10.21 image in about six seconds, and a 2.8 GB
  disk composed from five goldens for zero slots — and names what is still open:
  a composed disk is a volume, not yet a bootable whole-disk image.
- **docs:** `docs/STORAGE.md` gains **A disk that is a list of goldens** —
  stormblock can now compose a volume from other volumes, sharing their extents
  (`POST /api/v1/volumes/compose`), so a node's disk can be a map over goldens
  instead of a copy of them. Records what it measured on forge (two goldens
  composed, zero slots allocated) and the one thing still missing: the engine
  does not open the slab inside an image it serves, so the goldens in 10.21 are
  not addressable to compose from yet.
- **docs:** Rewrite **Booting the same image over NVMe/TCP** in `docs/BOOT.md`
  around `stormcos-sno-10.21` on `forge.g16.lo`, and record the build path that
  produced it: the drive is created on the appliance, attached from the build
  box over NVMe/TCP, built into in place, and detached — so a 32 GB image is
  never copied. Notes the NSID-vs-device-name trap, and that the image carries
  stormblock `54eed04` (the extent-size corruption fix).
- **feat(infra):** **forge.g16.lo** built and serving — VM 2060 on `pve.g8.lo`,
  Fedora 43, 8 cores / 24 GB, management leg `192.168.8.151` and a g16 data leg
  `192.168.31.202/20` over the ConnectX-5. Goldens on 800 GB of NVMe
  (`/srv/goldens`), crate/container cache on 1.2 TB of SATA SSD (`/srv/cache`).
  `stormblock-serve` (:4420, :9090) and `sbregistry` (:5100) running against a
  golden verified `sha256 d906c0e4…` — byte-identical to dev's copy and to the
  hash `docs/BOOT.md` records. DNS + PTRs registered on both fabrics.
  **Not cut over:** dev's units are still running, `/srv/goldens` is not yet
  exported, and nothing has booted from forge.
- **docs:** Correct how build output reaches forge. It lands **by push, not by
  file**: `/srv/goldens` only holds a whole-disk drive file, while the goldens
  live inside the stormblock engine that sbregistry is a view of. Writing an
  image into an exported filesystem is not landing it in the golden store — it
  is the staging step the design exists to remove. The earlier NFS-export plan
  is dropped. Verified from dev over the g16 leg that forge accepts OCI pushes
  today (`GET /v2/` 200, `POST /v2/{name}/blobs/uploads/` 202), so a build host
  can push across the wire; what is missing is the build doing it.
- **BREAKING:** **`dev.g8.lo` no longer serves anything.** `stormblock-serve`
  is removed alongside `sbregistry` — unit, binaries and the pinned copies —
  so `:4420`, `:9090` and `:5100` are all clear there and forge is the only
  answerer for `nqn.2026-09.lo.g8:stormcos`. **The existing netboot media is
  stale:** it has `rd.stormblock.portal=192.168.8.150` baked into its command
  line and must be rebuilt against `192.168.31.202`. Nothing was attached when
  the target went down. dev's build path is unaffected — builds invoke
  `/build/cargo/stormblock/release/stormblock`, not the serving copy.
- **docs:** `docs/BOOT.md` repointed from `dev.g8.lo` to `forge.g16.lo`,
  including the baked portal in the UKI command line, and marked that the
  NVMe/TCP read-back it records was verified against dev — the golden on forge
  is byte-identical on disk, but the namespace has not been re-read over the
  wire from forge.
- **chore(infra):** **Remove `sbregistry` from `dev.g8.lo`** — unit, binary and
  its (empty) data directory. Serving from the build box is the habit this
  split exists to break: a `cargo` run that fills the SSD or pins every core
  should not be able to degrade what nodes fetch from. forge is now the only
  registry, answering on `:5100` over both its legs. dev's
  `stormblock-serve` is deliberately still running and still answers
  `nqn.2026-09.lo.g8:stormcos` — that half of the cutover is not done.
- **feat(infra):** **Jumbo frames on the g16 chain**, verified end to end —
  `dsw1 1/1/51` (already `mtu 9216`), `mlx100g0`, `vmbr1`, `tap2060i1` and
  forge's `eth1` all at 9000; `vmbr0`/`lan0` stay at 1500 on purpose. A
  9000-byte frame with DF set reaches `192.168.16.1` and survives both a forge
  reboot and an `ifreload -a` on pve. **No host reboot was required** — MTU is
  live on Linux; the only restart was forge itself, because a guest cannot
  exceed the `host_mtu` its virtio device advertises and that is fixed when the
  NIC is created (`qm set 2060 --net1 ...,mtu=9000`).
- **fix(infra):** Give `mlx100g0` its own stanza in `/etc/network/interfaces`
  rather than setting its MTU from an `up` hook on `vmbr1`. The hook only fires
  on bring-up, so an `ifreload -a` left the bridge at 9000 and silently dropped
  the port to 1500 — jumbo frames disappear while 1500-byte traffic keeps
  working, which is a hard failure to read. Caught by re-testing after the
  reload.
- **fix(infra):** Pin forge's g16 MAC with a microdns DHCP reservation
  (`192.168.31.202`, MTU 9000). `eth1` DHCPs once on a fresh boot before
  cloud-init applies the static, and microdns auto-registers it: the first time
  that added a stale `forge.g16.lo` → `192.168.30.1`, and after the NIC was
  re-created for jumbo (new MAC) the DHCP record *replaced* the manual one.
- **fix(infra):** The 100G link came up after the cable was reseated. LLDP
  identifies the far end as `dsw1` `ethernet1/1/51` (`to-pve-mellanox`), and an
  untagged broadcast from `192.168.16.1` on the wire confirms it is an
  **access port on the g16 fabric** — so the guest leg is untagged. `1/1/51`
  was the GB10 port in the recorded plan.
- **fix(infra):** SR-IOV is blocked on `pve` — `pci_enable_sriov failed : -12`,
  "not enough MMIO resources", for even a single VF. The ConnectX-5 sits behind
  a PCH root port with **LinkCap x4** and a 128 MB prefetchable window that the
  two PF BARs already fragment. Shipped a plain `vmbr1` bridge over
  `mlx100g0` instead: no reboot, reversible, and it keeps the shareability
  SR-IOV was chosen for. Fixes recorded for later (`pci=realloc`,
  `mstconfig NUM_OF_VFS=4`), both needing one hypervisor reboot.
- **docs:** `docs/FORGE.md` — design and current state for **forge.g16.lo**, a dedicated artifact
  host on `pve.g8.lo` that takes serving and registry off the build box.
  `dev.g8.lo` keeps every build; what moves is the output, written straight
  into forge's exported golden store so there is no build-then-copy step.
  Goldens on NVMe, crate/container caches on SATA SSD, a ConnectX-5 SR-IOV VF
  on the g16 fabric. Records two hardware facts that bound the design: the
  card sits in a **PCIe 3.0 x4** slot, so the ceiling is ~31.5 Gb/s and not
  100, and the link is **down** — `dsw1` has no port allocated to `pve`, which
  is switch-side work the VM cannot do anything about.

### 2026-09-02
- **docs:** `docs/BOOT.md` gains **Booting the same image over NVMe/TCP** — the
  2026-09-01 `stormcos-sno.img` is served whole from `dev.g8.lo` as the
  serving engine's *drive*, so the namespace a node attaches is the disk byte
  for byte and a netbooting node opens it exactly as a local node opens
  `/dev/sda`. Records the portal, the baked command line, what is verified
  (the 32 GB namespace reads back identical to the build output) and what is
  not (nothing has booted from it, and `stormnetboot-init` does not yet act on
  `rd.stormblock.mount`).
- **docs:** Correct the "Diskless boot ... has not been worked" entry under
  Still open — it has been; what remains open is boot with no media at all.
- **docs:** Link the unmounted-service-volumes gap to its tracking issue,
  [stormnetboot#1](https://github.com/glennswest/stormnetboot/issues/1).

### 2026-08-19
- **docs:** Rewrite `README.md` to document the **verified current state** of the
  built artifact rather than the target design. Findings from mounting release
  `stormcos-2026-08-19-a0791bd4` (qemu-nbd over a COW overlay, stormblock slab
  opened with `boot-local`, erofs root enumerated):
  - Image is Rocky 10.2 + CRI-O + `kubelet`/`kube-proxy`/`cadvisor` only.
  - Preloaded image store is unreachable — never mounted (no `.mount` unit, no
    fstab entry; `stormcos-relabel-var.service` orders `Before=` a mount unit
    absent from the image) **and** not in containers-storage format.
  - Control-plane static pods reference `ghcr.io/glennswest/*:latest` images
    that are not in the store, against a no-pulls-at-boot design.
  - No dm-verity, no cosign; `bash`/`sh` present.
  - ~20 declared components absent: rspacefs, rspace-registry, stormblock,
    stormfs, stormfork-host, stormvisor-shim, cloud-hypervisor, firecracker,
    criu, stormblock-csi, stormblock-operator, rspacefs-csi, ironprom.
  - Root cause: `stormcos_builder` composes from frozen staged inputs; only the
    two components with `[components.harvest]` blocks track their sources.
- **docs:** Record the stormblock pivot in `README.md` — stormblock-registry's
  CoW image semantics retire rspacefs; stormblock becomes the single substrate
  for root, image content and PVCs; stormboot grows into the node runtime
  (containers + two microVM types) as the launcher half of a Rust CRI-O
  replacement; new image build tooling. Open: the systemd model and SIOV support.
- **docs:** Flag `docs/ARCHITECTURE.md` and `editions/kubernetes.toml` as
  pre-pivot and stale; the README is now the observed truth where they disagree.
- **BREAKING:** Supersede Rule 1 "OpenShift shape always wins" with **"OpenShift
  is a reference, not an authority."** We go past it and no longer inherit a
  structure merely because OpenShift has it. This is the stated reason the
  current image has systemd PID1, kubelet-managed static pods and
  containers-storage, so retiring the rule reopens all three.
- **docs:** Add Rule 2 — the conformance boundary that bounds "get rid of
  legacy": a contract is kept only if something *outside* the platform depends
  on it (Kubernetes API, OCI format, RHEL kABI, UEFI, Linux syscall ABI);
  everything internal is ours to replace.
- **docs:** Add a legacy inventory to `README.md`, grounded in the components
  verified in release `stormcos-2026-08-19-a0791bd4`, with proposed (not
  decided) disposition per item — retire containers-storage, conmon, static
  pods and the fstab/makefs workaround; replace CRI-O/crun; keep rpm as a
  build-time driver format and the kubelet conformance boundary; systemd PID1
  and CNI/Multus left open.
- **docs:** Record the floor question — "everything is stormblock" requires an
  explicit exception, since a component that serves volumes cannot live on one.
- **docs:** Add `docs/RUNTIME.md` — the stormboot/stormpump runtime model.
  One abstraction (every workload is a root filesystem plus an execution
  domain; the root is always a stormblock CoW clone). stormpump is start/stop
  only at a millisecond budget and does not pull; CRI-O's other jobs split to
  sbregistry, stormblock and stormboot. Five execution domains: task (a fork
  with a chroot — the systemd-unit replacement), container/pod, forked microVM
  (stormfork), booted microVM (stormvisor-guest), full VM; LXC held as "maybe"
  until a workload needs it. Build pipeline source → RPM → OCI → stormblock
  golden → crate → image. Assimilation as source-agnostic borg-boot, covering
  data PVCs by the same mechanism.
- **docs:** Flag two hazards visible in today's initramfs — the floor cannot
  live on what it serves, and `stormblock boot-local` currently survives
  `switch_root` while serving the root it is being torn out from under.
- **docs:** Flag the **crate/Cargo naming collision** — this repo already has
  `crates/` meaning the Cargo unit; two meanings under one word needs a
  decision before it reaches code and paths.
- **docs:** Flag cross-project impact of retiring rspacefs — stormfork's
  two-plane disk model collapses to one plane, stormvisor-guest's erofs
  stand-in becomes a stormblock golden, rspacefs-csi and rspace_registry are
  superseded.
- **docs:** Reframe SIOV as likely *how the millisecond budget is met for
  networking* (pre-provisioned VFs/SFs vs a CNI ADD on the start path) rather
  than an independent driver-support item.
- **docs:** Resolve the naming collision — the application container bundle is a
  **pallet**, not a crate. `crate` keeps its Cargo meaning only.
- **docs:** Add `docs/BOOT.md` — getting kernel and initramfs into stormblock as
  CoW volumes. Records that stormcos boots **systemd-boot today, not GRUB**, so
  teaching GRUB the format would mean introducing it. Recommends a **Rust UEFI
  loader** sharing the extent-map reader crate with stormblock over a
  permanently-forked C reader inside GRUB, since format drift between two
  readers fails as "the node does not boot". Proposes shipping the boot volume
  as a **signed UKI** so the floor needs no filesystem driver at all (extents →
  contiguous bytes → execute), which also brings the initramfs under signature
  for the first time. Floor shrinks from a 256 MB ESP carrying bootloader +
  vmlinuz + initramfs to one loader binary. States the Secure Boot cost
  honestly: shim is required either way, so Secure Boot argues for keeping shim,
  not for adopting GRUB. Flags that the on-disk format becomes a frozen
  multi-consumer contract needing an explicit version field before there are two
  readers of it.
- **docs:** Settle the loader question in `docs/BOOT.md` — **systemd-boot stays,
  unmodified.** What gets built beside it is a **minimal stormblock as a Rust
  UEFI driver** that does not parse the on-disk format at all: it finds a
  catalog and exposes preset `(offset, length)` mappings. Boot volumes are tiny
  and sealed, so requiring contiguous allocation for them reduces a "mount" to
  arithmetic plus a block read.
- **docs:** Generalise the presets into a **catalog volume** — a data volume
  whose job is to say where assets are (kernel, initramfs/UKI, root, image
  store, writable volumes, pallets, application data PVCs). One lookup
  mechanism serves the pre-boot reader, the initramfs, stormboot/stormpump and
  applications.
- **docs:** This **dissolves the frozen-contract problem** recorded above: the
  pre-kernel consumer reads a descriptor stormblock *writes*, not stormblock's
  format, so the GEM and volume metadata stay free to evolve. Only a small
  magic/version/entry-table struct is frozen.
- **docs:** Record three stormblock prerequisites — sealed extents (the golden
  property applied to boot assets), A/B catalog slots with a generation counter
  for atomic kernel publish and pointer-change rollback, and per-leg physical
  offsets so the reader never reconstructs RAID.
- **docs:** Identify **XBOOTLDR** as the Boot Loader Spec hook that lets an
  unmodified systemd-boot boot a UKI that does not live on the ESP; flag for
  bench verification that its discovery accepts a driver-published volume rather
  than a GPT partition, and name the OVMF experiment as the first actionable
  step.
- **test:** Add `scripts/xbootldr-probe.sh` — reproducible OVMF probe for
  systemd-boot's XBOOTLDR discovery, with an ESP control entry and a probe entry
  on the partition under test.
- **docs:** **Bench results (OVMF + systemd 262~devel `8e3d6dc`).** An
  unmodified systemd-boot **does** boot entries on a real, non-overlapping
  XBOOTLDR GPT partition. It **does not** find one whose GPT entry aliases LBAs
  also claimed by another partition — `try_gpt()` does not check overlap and
  matched our entry, but `partition_open()`'s `LocateDevicePath(BLOCK_IO)` then
  needs firmware to have published a handle, and firmware had not. So the
  aliasing trick is dead, and dead in the worse way: the behaviour is the
  firmware's, so it could never be relied on portably.
- **docs:** Record that a UEFI driver does not rescue aliasing either.
  `src/boot/drivers.c` does load `\EFI\systemd\drivers\*x64.efi` and reconnect
  all controllers, but `find_device()` never enumerates handles — it walks from
  its own ESP to the **parent physical disk** and parses that disk's GPT. A
  driver-published device is not in that GPT and cannot come into scope.
- **BREAKING (design):** Drop the pre-boot stormblock reader entirely. With the
  boot partition required to be a real non-overlapping GPT partition, there is
  no pre-kernel consumer of the on-disk format — so the frozen-format contract,
  the UEFI driver, the boot descriptor and the contiguity requirement all
  disappear rather than being mitigated. Layout becomes ESP (systemd-boot) +
  XBOOTLDR (signed UKIs, stormblock-managed region beside the slab) + slab.
- **docs:** A/B moves inside the XBOOTLDR partition — `try_gpt()` returns the
  *first* matching type GUID, so a second XBOOTLDR partition would never be
  seen. Two UKIs in `/EFI/Linux/` plus systemd-boot's existing automatic boot
  assessment replaces the proposed hand-rolled generation counter.
- **docs:** The catalog survives but moves behind the kernel — read by the
  initramfs and upwards (root, image store, writable volumes, pallets, data
  PVCs), so it is ordinary stormblock metadata and stays free to evolve.
- **test:** Add `scripts/xbootldr-ab-flip-probe.sh` and
  `scripts/xbootldr-nofs-probe.sh`.
- **docs:** **A/B by GPT type-GUID flip works** (benched). Two candidate
  partitions, only one wearing the XBOOTLDR type at a time: the typed one boots,
  the other is invisible, and flipping the GUIDs switches which boots. With both
  typed, the first entry wins and the second is silently ignored — consistent
  with `try_gpt()` returning the first type match.
- **docs:** **A no-filesystem boot partition does not work** (benched). A raw PE
  written into an XBOOTLDR partition at offset 0 yielded no entries;
  `partition_open()` ends in `open_volume()`, which requires
  `EFI_SIMPLE_FILE_SYSTEM_PROTOCOL`. Keeping FAT is right regardless — a few KB
  against a 25 MB UKI — and FAT is the UEFI kept-contract boundary under Rule 2,
  not the kind of legacy Rule 1 targets.
- **docs:** Note that **sparse boot slots are free** — firmware only does block
  reads and is indifferent to whether the backing store densely allocated them,
  so slots can be sized for headroom and cost only what is written. (Reasoned,
  not benched.)
- **docs:** Correct the one-sided "honest cost" framing. The real objection to
  files-in-FAT is **two update mechanisms**, with the exception sitting at the
  component whose failure mode is a truck roll. Recommendation becomes
  **option 2: whole-region image written to the inactive slot, activated by
  flipping one GPT type GUID** — same shape as every other update (whole-image
  publish, atomic pointer activation, pointer rollback), still zero boot code,
  and no special case in assimilation.
- **docs:** Re-weigh option 3 honestly. "Boot code forever" overstated the
  burden: the CoW interface is `open(pointer) → mapped drive` plus seek/read/
  write, where read is remap-only and write allocates on miss — and the boot
  path needs only the read half, which the initramfs already runs. The real cost
  is **position in the stack**, not line count: it bricks nodes, is debugged
  without a shell, and owns the shim chain.
- **docs:** Record one **untested** path that could change the verdict — UEFI
  processes `Driver####`/`DriverOrder` before `BootOrder`, so a stormblock CoW
  driver loaded from the ESP could publish a FAT-bearing block device that a
  `Boot####` entry targets directly, bypassing `find_device()` entirely. Needs a
  bench run before it influences anything.
- **feat:** New sibling project **[stormuefi](https://github.com/glennswest/stormuefi)**
  built and verified — the read-only stormblock asset reader the `Driver####`
  path needs. `no_std` descriptor + extent-map reader plus a UEFI binary,
  confirmed under OVMF resolving a deliberately discontiguous asset across two
  extents and reading its content back through the map. Application today;
  publishing `EFI_BLOCK_IO_PROTOCOL` handles is what makes it a driver.
- **docs:** Record that stormuefi keeps kernel, initramfs and boot config as
  **independent assets** — an N×M boot matrix selected by a `BootConfig`
  pointer — and that this is in direct tension with the signed-UKI
  recommendation, because splitting leaves the *combination* unsigned. Two
  reconciliations noted; decision open.

### 2026-08-20
- **docs:** Rewrite `docs/BOOT.md` around **what was built and proven** rather
  than what was recommended. Linux now boots out of a stormblock pallet, falls
  back when an upgrade fails verification, and fails over to a cloned pallet on
  another drive — all verified under OVMF against images `stormblock image build`
  produced.
- **docs:** The chain is `firmware → ESP (shim + stormuefi.efi) → pallet`.
  **There is no second boot loader** — stormuefi is what firmware loads and it
  hands the machine to Linux directly. No systemd-boot, no GRUB, no chainload,
  and no filesystem touched before the kernel.
- **docs:** Record what was superseded and why, so it is not re-derived: keeping
  systemd-boot with UKIs on XBOOTLDR (nothing left for it to do once stormuefi
  could load a kernel from a buffer); A/B by flipping the XBOOTLDR type GUID
  (duplicates a ladder the pallet attributes already carry, and that one filters
  by kind); the `Driver####`/`Boot####` bench (moot with systemd-boot gone); and
  the signed UKI (the goal was right, but a pallet already covers the combination
  by naming members by digest — and keeps them separately addressable).
- **docs:** Keep the benched firmware facts, which hold whoever the loader is —
  non-overlapping partitions, filesystems required for anything firmware opens,
  first-type-GUID-match-wins, type-flip works, sparse is free.
- **fix:** `add-component.py` refused to add a component that was genuinely
  missing. The duplicate check was a bare word search over the whole build
  script, so `stormvm` — mentioned in three comments and defined nowhere —
  read as already present. Found while adding it: no node had a `stormvm
  serve`, which is why every VM console reported "stormvm is not answering on
  this node". The check now asks the places that *define* a component.
- **fix:** the generator anchored its start line on whichever component
  happened to be last, so adding `vmimages` after `stormlb` moved the anchor
  and the next component could not be generated at all — each component added
  broke adding the one after it. It now anchors on a named marker
  (stormpump 41fd379).
- **fix:** the test fixture named port 9099, which `vmimages` later claimed,
  so every test failed on "port already in use" for a reason unrelated to what
  it checks. It finds a free port instead.
- **fix(goldens):** the manifests directory is named once, resolved against
  this repo, and its absence is now a hard failure. It was
  `$STORMPUMP_SRC/deploy/manifests`, and moving the build system out of
  stormpump deleted that directory — but the reference was a *guard*
  (`if [ -d … ]`) wrapped around the whole certificate plane, so nothing
  failed. `stormcert-agent`, `stormcertctl` and the apiserver's static
  manifests were silently not built, and 11.24 composed, published and booted
  with an apiserver that came up and never bound a port because it had no
  certificates. Same shape as every other bad day here: not a step that fails,
  a step that quietly does nothing.
- **fix(goldens):** the qemu golden must carry a module for every display
  stormvm can render, checked before sealing. Fedora ships each display as its
  own package, and a module not installed on the build host is not copied, not
  mentioned, and not missed until a VM asking for that adapter dies at start
  with `not a valid device model name`. That is how `virtio-gpu-pci` was
  unavailable for weeks while the build reported "2 display/device module(s)"
  as though it were a complete answer. `qemu-device-display-virtio-gpu-pci` and
  `-qxl` are now installed on dev; the check names the packages when one is
  missing.
- **fix(compose):** the composer resolves `--build-root` the same way
  `build-goldens.sh` does. They were two independent constants — the build
  preferring `/build/stormcos`, the composer hardcoding `/build/stormpump` —
  and diverged silently the moment the first directory existed: the build
  wrote goldens and its map to one root while the compose read the previous
  day's map from the other. Every name still in the old map resolved happily,
  so **11.29 was composed from stale goldens** and said nothing.
- **fix(compose):** a golden missing from the volume map is now a hard error
  naming the golden. Goldens are volumes — nothing produces
  `build/goldens/<name>.img` any more — and reaching for the file turned a
  stale-map bug into `FileNotFoundError: build/goldens/stormipmi.img`, which
  names a path that is not supposed to exist and sends you looking for a
  missing file instead of a missing golden.
