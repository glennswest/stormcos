# install-config.yaml: first-boot input to a node (#82)

**Owner, 2026-09-29:** an OpenShift-shaped `install-config.yaml` that "gives
initial install info … ssh, and any registry info if needed". All nodes start
as single-node clusters (SNOs), and clusters are made in a day-2 operation,
so the file never forms a cluster. **Owner, 2026-10-02:** it is written by
**storminstall**, a cross-platform TUI.

## The path, end to end

| step | who | where | state |
|---|---|---|---|
| Schema and validation | storminstall | `crates/install-config` (serde, serde_yaml, thiserror; unknown keys round-trip) | done |
| Write it into the boot ISO | storminstall | `\stormboot\install-config.yaml` on the media's ESP, beside `stormboot.conf` (storminstall `docs/config-slot.md`) | done |
| Carry it from the media to the node | stormbootx, then the initramfs | stormbootx sets volatile EFI variables `StormBootInstallConfig{,0..N-1}` (768-byte chunks, header set last); the initramfs copies them to `/state/config/install-config.yaml` on a first boot | stormbootx#79 **done** (v0.15.0); initramfs: stormblock#275 **done** |
| Apply it on first boot | stormpump | writes `/state/config/ssh/authorized_keys`, `pull-secret.json` (0600), `token-auth.csv` (0600), `install-node.toml` (hostname, static address), once per file, recorded in `install-config.applied` | stormpump#78 **done** (`golden-stormpump-3ddaf59e1c31`) |
| The units see those files | stormcos | fedora and the apiserver mount `/state` read-only; sshd reads `/state/config/ssh/authorized_keys` beside the baked keys | done (#256) |
| `apiToken` as an admin bearer | rustkube (apiserver) | `--token-auth-file /state/config/token-auth.csv`; `sc` and the console log in with it | rustkube#188 **done**; the apiserver image passes the flag (#256) |
| `pullSecret` for upstream pulls | stormblock-registry | reads the docker config.json | stormblock-registry#67 **done**; the registry unit binds `/state/config/registry/` (stormpump#98) read-only at `/etc/registry`, `SBREGISTRY_UPSTREAM_AUTH_FILE=/etc/registry/pull-secret.json`, and nothing else of `/state/config` (#256) |
| `forge.url` → the node registry's forge peer (#271) | stormblock-registry (v0.54.0: `/etc/registry/forge-url` ahead of the booted-from forge `/run/stormblock/forge/url`, v0.53.0) | stormpump writes `/state/config/registry/forge-url` (0644, one URL line) from each delivered install-config and removes it when a newer one has no field; the registry unit already binds that directory at `/etc/registry` and `/run/stormblock` read-only, sets no `SBREGISTRY_FORGE`; no `replication.json` | stormpump#146, stormblock-registry#145/#148 **done**; stage check (#271); live = a node replicating `from: forge` on a release carrying both |
| `stormupdate.updateToken` → stormupdate's update bearer (#604) | stormupdate (`[api] update_token_file`, stormupdate#19, read on every call) | stormcentral mints one per machine at **every** install (stormcentral#710); stormpump writes `/state/config/stormupdate/update-token` (0600, its own directory made every boot) and **replaces** it from a newer install-config; stormcos binds `/state/config/stormupdate` read-only into the stormupdate unit at `/etc/stormupdate/install`, and its registry entry sets `[api] update_token_file = "/etc/stormupdate/install/update-token"` | field storminstall#21 and apply stormpump#168 done; the stormupdate unit's bind ships in the stormpump image (#604); the registry line is the master's; test machines get it from forge once stormcentral writes their install-config (stormcentral#1072) |
| `stormupdate.catalogToken` → stormupdate's catalog bearer (#656) | stormupdate (`[catalog] token_file`, read at start; per request = stormupdate#27) | stormcentral mints one per machine, scope `releases:read` (stormcentral#1094); stormpump writes `/state/config/stormupdate/catalog-token` (stormpump#185) in the directory already bound into the unit at `/etc/stormupdate/install`; registry `[catalog] token_file = "/etc/stormupdate/install/catalog-token"` | the registry line is the master's; without the file the catalog is read with no bearer (401 on stormcentral) |
| `stormupdate.catalogUrl` → the catalog's address (#656) | stormupdate (`[catalog] url_file`, stormupdate#27) | sent only when stormcentral's `[installs] catalog.url` is set; may be a local channel or a stormdist ISO, never assumed to be stormcentral | not read yet: stormupdate takes `[catalog] url` from its config only (stormupdate#27) |
| `sshKey` as VMs' default key | stormimds | `server.default_authorized_keys` (stormimds#14, default `/state/config/ssh/authorized_keys`) | stormpump#165 **done** (`/state/config/ssh/` made every boot); the stormimds unit binds just that directory read-only at the same path, and nothing else of `/state` (#256, stage check) |
| `apiToken` as a console sign-in | stormconsole | `[api] install_token_file`, from `/state/config/console/admin.token` (stormpump#142, its own directory) | stormconsole#66 **done**; the unit binds `/state/config/console` read-only at `/etc/stormconsole/install`; :9094's authentication is already on (#200, stormcentral#807 done). the master set `[api] install_token_file = "/etc/stormconsole/install/admin.token"` in the console's registry config on 2026-11-24 (#256, shipped) |
| `options` → `Option` resources enabled once | stormpump writes `/state/config/options`, stormoptions seeds from it (docs/OPTIONS.md) | stormpump#101, stormcos-options#9 | open |
| `firewall.mgmtCidrs` / `firewall.adminCidrs` → stormfw's management and admin networks (#1663) | stormfw (`STORMFW_MGMT_CIDR`, `STORMFW_ADMIN_CIDR`, comma-separated, stormfw#3) | stormpump writes both as `env.d/stormfw` keys, those keys alone; `deploy/node/stormfw.sh` passes the valid IPv4 entries on (a bare address as /32) and names both on its start line | stormcos side done (#1663); the apply is stormpump's, the schema field storminstall's, and test installs setting stormcentral's network are stormcentral's |
| Forge role, network type | storminstall#7 (**done**), #187; #245 | read from the same file | open |
| `networking.loadBalancerPool` → LoadBalancer addresses | storminstall (field), stormpump (writes `/state/config/lb-pool.yaml`), stormcos (CRDs, link, L2 policy) | #215 | stormcos side and storminstall#15 done; stormpump#100, stormcentral#498 open |
| `bootstrapTokens` → kube-system bootstrap-token Secrets, cluster-info signed for each (#1553) | stormpump (PID 1 writes `/state/config/bootstrap-tokens.yaml`, 0600, Reconcile), stormcos (link `05-bootstrap-tokens.yaml` in both manifests.d copies), rustkube (signer, rustkube#388) | stormpump#320, #1555 | stormpump and stormcos sides done; proof is forge1's enrolment (stormpump#340) |
| `realtime` → this machine's CPU partition (#1477) | stormpump (PID 1) | stormpump writes a `[realtime]` table into `/state/config/install-node.toml` when the file is applied; PID 1 reads it at each start, before it partitions (stormpump#295). `stormcos.toml`'s `[realtime]` wins over it, and a command-line flag wins over both | stormpump#295 **done**; the first node with it is a test machine the master sets it on |

**After the first boot**, nothing re-reads the file. A change goes through the
cluster's own objects. `/state` survives updates, so what was applied stays
applied.

## The fields stormcos uses

| field | used for |
|---|---|
| `metadata.name`, `baseDomain` | the cluster's name and DNS domain |
| `sshKey` | the fedora login container's `authorized_keys`, and the VM default (stormimds) |
| `pullSecret` | the node registry's upstream credentials |
| `apiToken` | an admin bearer for `sc` and the console |
| `adminPasswordHash` | the console's `admin` password, an argon2id hash; the installer keeps and prints the password (#802, docs/ADMIN-LOGIN.md). Not built yet |
| `networking.networkType` | cilium or flowsdn: the flavor today, the per-node network type later (#245) |
| `networking.loadBalancerPool` | the site's addresses for `type: LoadBalancer` Services: a list of CIDRs or `first-last` ranges the site's DHCP does not hand out (owner, #215). stormpump writes it as a `CiliumLoadBalancerIPPool` to `/state/config/lb-pool.yaml`; the apiserver applies it on the cilium flavor, and Cilium answers ARP for each assigned address on `stormbr0`. On the flowsdn flavor stormpump also writes `lb-pool-flowsdn.yaml`, a `FlowsdnLoadBalancerIPPool` with the same blocks (stormpump#256), and flowsdn's agent assigns and announces the addresses itself (#385, flowsdn#475; the fixed `FlowsdnL2AnnouncementPolicy` ships with the flowsdn flavor). Without it, LoadBalancer Services wait for an address |
| `bootstrapTokens` | upstream bootstrap tokens (id, secret, expiration, groups): PID 1 writes one `kube-system/bootstrap-token-<id>` Secret each, the apiserver applies them through `05-bootstrap-tokens.yaml`, and rustkube signs `kube-public/cluster-info` for each, which a forge/build node's stormcentral enrols by (#1553). A token a newer install-config drops is pruned; with none live, nothing is applied |
| `stormupdate.updateToken` | the node's stormupdate takes update calls (upgrade, pause, resume, rollback) with it, never stormcentral's agent token; rotated by every install (#604) |
| `stormupdate.catalogToken` | the node's stormupdate reads the release catalog with it (`releases:read` only); none = an anonymous read (#656) |
| `firewall.mgmtCidrs` | the node firewall's management network (#1663, stormfw#14): a list of IPv4 CIDRs, e.g. `[192.168.8.0/24]` (stormcentral, forge). It may reach the engine 9090, the registry 5100 and the metrics 9096/9104, and nothing else. None: nodes only, so enforce would cut stormcentral off |
| `firewall.adminCidrs` | the node firewall's admin network: where sshd is allowed from (IPv4 CIDRs). None: sshd unguarded, so no lock-out |
| `options` | optional services enabled at first boot (#128) |
| `backupStores` | where this node's VM backups go (#1027, rustkube-node#380): a list of `{name, url, node, token}`, `forge` by default. `token` is a credential the store's engine minted for **this node's backups alone**, revocable per node (owner's B; the store's admin token never leaves it). stormpump writes each as `/state/config/backup/<name>.token` (0600) and the kubelet's `BACKUP_STORES` in env.d. The kubelet binds the directory read-only at `/etc/stormcos/backup`. The store's own node lists itself with no token |
| `realtime` | this machine's CPU partition for real-time work (#1477, stormpump#295): `isolate`, `infra` and `shared` cpu lists, `confineIrqs` (true or false) and `rtRuntime` (-1 or more). Top level, or under the machine's `hosts[]` entry, which wins whole. A top-level section applies only to the file's own machine: its host matched, or the file has no `hosts[]`. A bad value is said on the console and nothing is isolated. Real time is never the default, so this is a per-machine setting. Example: `realtime: {isolate: "4-7", infra: "2-3", shared: "8-15", confineIrqs: true, rtRuntime: -1}` |
| `hosts[]` | this machine's name, interface and address (by `bootMACAddress`) |

## Test machines: install-config from forge (#604)

storminstall writes install-config into a site's boot ISO, but test machines
boot one shared stormbootx ISO and take their release from forge's
`boothost/<name>`, so nothing per machine reached them. Forge keeps a
per-machine install-config beside the boot intent
(`synonyms/boothost/<name>/install-config`, admin token), handed only to the
host claiming as that name; `/init` writes it to
`/state/config/install-config.yaml` on every install claim, so a keep-data
reinstall rotates what it carries (stormblock#459). stormcentral PUTs it, with
a fresh `stormupdate.updateToken`, at each install (stormcentral#710).

## ssh keys on every node (#521)

**Owner, 2026-10-10:** ssh is the primary way into a node, so the keys have to
get there, as OpenShift does from install-config. Two files, both read by sshd
in the fedora login container (`AuthorizedKeysFile .ssh/authorized_keys
/state/config/ssh/authorized_keys`):

| file | holds | written by | kept across |
|---|---|---|---|
| `/root/.ssh/authorized_keys` in the fedora image | the build's keys: stormcentral's `[build] node_ssh_keys` plus its own (`SSH_PUBKEY_FILE`) | the build of the fedora image | every boot of a release that carries that image |
| `/state/config/ssh/authorized_keys` | install-config's `sshKey` | PID 1 on a first boot (stormpump#78) | reboots, updates and keep-data reinstalls (`/state` is stormcos-state); a later install-config adds keys and never drops one silently (stormpump#151) |

- **sshd is a boot service of its own** (boot.d 20-fedora `sshd`, `sshd -D -e`), so
  PID 1 restarts it if it exits. It used to be a daemon that console-login
  started once, with nothing watching it. console-login no longer starts one
  at all (#547): the two raced for :22, and the one nothing supervised won.
  The ssh-keys ConfigMap's `port-22-holder` names the process that holds :22.
- **Which keys a node lets in is published** as ConfigMap
  `kube-system/ssh-keys-<node>` by `deploy/node/ssh-keys-report.sh`, as
  kube-system/ssh-keys (config maps in kube-system only). It holds each file's
  fingerprints (`SHA256:… TYPE comment`, never a key), whether sshd is listening
  on :22, and the files `sshd -T` reads, refreshed on change and every 30
  minutes. stormcos_qa's short check compares it with the release's list
  (stormcos_qa#66).

The OpenShift fields stormcos does not act on (`controlPlane`, `compute`,
`platform`, `fips`) are kept and validated by the crate, and ignored on the
node.
