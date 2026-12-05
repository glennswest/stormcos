# Keys and credentials

**Nothing that authenticates goes in git.** Enforced by
`scripts/check-secrets.py`, which runs as a pre-commit hook (`scripts/install-hooks.sh`)
and by hand with `sc-build 'python3 scripts/check-secrets.py'`. GitHub Actions is
off on every stormcos project (#126), so nothing runs it on push.

```sh
scripts/install-hooks.sh          # once per clone
scripts/check-secrets.py          # scan every tracked file
scripts/check-secrets.py --staged # what a commit would carry
scripts/check-secrets.py --self-test
```

## Why a check and not a rule

The rule already existed. What was missing was anything that noticed.

`keys/` held `qe.pub` and `stormcos.pub` for a month beside a README stating
that every stormcos image baked them in as `storm`'s `authorized_keys`, giving
QA and operators SSH to any booted node with passwordless `sudo`. Two things
were true and neither was known:

- Nothing installed them. `build-base-rootfs.sh` had done it, and that script
  built the systemd/erofs image superseded on 2026-08-23. No part of the golden
  build took the job over.
- Nothing removed them either. They sat there being a documented access path.

They were *public* keys, so no secret leaked. That is the near miss, not the
defence: the same month-long blindness applies to a private key, and the cost
then is not an edit but a rotation — git keeps what you delete, so a credential
committed once is a credential committed forever.

A key in a tree is a claim about access. An unchecked claim is the one people
plan around.

## What it refuses

Private keys, SSH public keys and certificates, AWS key ids, GitHub and Slack
tokens, embedded kubeconfig client keys, JWTs, PKCS#12 bundles; files named
like key material (`*.pem`, `*.key`, `*.p12`, `id_rsa`, `authorized_keys`,
`kubeconfig`, `.netrc`); and `password`/`token`/`secret`/`api_key` assigned a
value that is long, high-entropy and not a placeholder.

An env reference, an empty string, `changeme`, `<your-key>`, a sha256 and an
argon2 hash all pass — a repo that documents authentication has to be able to
document it. `--self-test` asserts both halves: that every rule fires, and that
none of those misfire.

## When it is wrong

It is a shape-matcher, so it will be wrong sometimes. Say why:

```
api_key = "..."   # allow-secret: fixture, this key has never been valid
```

or add the path to `ALLOWLIST` in `scripts/check-secrets.py`, which requires a
reason in the same tuple. `git commit --no-verify` bypasses the hook and is the
wrong answer to a true positive: nothing else re-checks the branch after it.

## Where credentials do live

Environment variables, an untracked file the deployment supplies, or a secrets
manager. Add the path to `.gitignore` in the same commit that introduces it,
not after.

## Credentials a node mints for itself

Some credentials exist only on the node that made them, and no image carries
them.

**The storage engine's API token** (#104, stormblock#107). Since stormblock
19, the engine refuses every call to `:9090` without a bearer token, apart
from the health probes and the boot claim. It mints its own token at boot
into its data directory, `/run/stormblock/engine/api_token` (mode 0600, on
the host's tmpfs, mirrored to the `stormblock-state` volume so it survives a
restart). A minted token is local: it means nothing to another node.

Every container that calls the engine gets the host's `/run/stormblock`
read-only, and `STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token`
(`deploy/build-goldens.sh`, the stormpump units):

| consumer | how it sees the file | how it is told |
|---|---|---|
| registry (sbregistry) | `mount sbrun /run/stormblock ro` | `SBREGISTRY_STORMBLOCK_TOKEN_PATH` |
| stormdrive | `mount sbrun /run/stormblock ro` | `STORMBLOCK_TOKEN_FILE` |
| vmimages (vmcloud-image-operator) | `mount sbrun /run/stormblock ro` (#147) | `STORMBLOCK_TOKEN_FILE`, read by the operator since vmcloud-image-operator 74ed942 |
| stormstorage | `mount sbrun /run/stormblock ro` | `[local] token_file` in its config (it does not read `STORMBLOCK_TOKEN_FILE`) |
| stormconsole | `mount sbrun /run/stormblock ro` | `[stormblock] token_file` in its config, read once at startup (it does not read `STORMBLOCK_TOKEN_FILE`) |
| stormipmi (bastion) | `mount sbrun /run/stormblock ro` | `STORMBLOCK_TOKEN_FILE`, and `[stormblock] tokenFile` (camelCase) in its config for the forge it reads |
| kubelet (rustkube-node), stormvm | the host's `/run`, already mounted | `STORMBLOCK_TOKEN_FILE` |

The parent directory is bound, not `engine/`. The parent exists from the
initramfs on, while `engine/` exists only once the engine has started, and a
bind of the parent sees it appear.

A `token_file` in the wrong TOML table is ignored without a word, and the
service gets 401. `deploy/test/service-configs.sh` parses both configs and
checks the key is where each service reads it (#94).

The node token covers ordinary engine calls. For its destructive verbs
(slab format, arrays, forge on/off) stormdrive, stormstorage and stormcluster
present their own `storage-admin` ServiceAccount tokens from tier-0
(`[kubernetes] token_file`, and stormcluster's `[forge] admin_token_file`;
#296), which the engine reviews at the apiserver. The engine's own admin
token never leaves its container.

**The control plane's client identities** (#76, stormcert#27). The apiserver
golden mints a client certificate for each component that calls the apiserver,
signed by the node CA and written 0600 into `/data/stormcert` (tier-0):

| file | subject | presented by |
|---|---|---|
| `kube-controller-manager.{crt,key}` | `CN=system:kube-controller-manager` | kube-controller-manager `--client-certificate/--client-key` |
| `kube-scheduler.{crt,key}` | `CN=system:kube-scheduler` | kube-scheduler |
| `kubelet.{crt,key}` | `CN=system:node:<hostname>, O=system:nodes` | the kubelet |

The apiserver verifies them with `--client-ca-file /data/stormcert/client-ca.crt`
and `--client-crl-file /data/stormcert/client.crl` (#572), both written by
`stormcert-forge-trust` (`stormcert-agent forge-trust`, stormcert#118): the node
CA, plus forge's CA only while a current forge CRL is held, and forge's CRL or
else an empty one the node CA signs. Both always exist, because the apiserver
waits for its CRL file at start.
Client certificates are optional at the TLS layer, so token and anonymous
callers are unaffected. Each pair is re-issued at boot when it no longer
verifies, names another subject, or has used 80% of its year, and
`stormcert-renew` (`stormcert-agent renew`, the last process in the apiserver
image, #119) re-runs every recorded issue (`/data/stormcert/issued.json`)
hourly on the same rule. The node CA itself lasts ten years and is not renewed.

The node CA, node key and SA key are **created only by an install** (#1711). The `stormcert` unit
sets `STORMCERT_MINT_GUARD=/run/stormblock/handover.json`: with it (stormcert#190), the agent creates
one only when the boot's handover record shows an install (`install` or `flow_over`) or a claimed or
diskless slab. On a local boot of an installed disk, an empty tier-0 means the kept `stormcert-data`
is missing. The agent refuses by name and the apiserver does not start, because a new CA would void
every certificate issued from the old one (forge1, 2026-12-03). Restore the volume; do not re-mint. The apiserver stage runs the agent it ships against these records
(`deploy/test/mint-guard.sh`), so an apiserver image built from a stormcert without the guard is refused.
**Upgrades** (stormcert#196): an install that adopted the node's data half (handover's `installed`)
is not a new node either, and an empty tier-0 there is refused; the stage runs that case too.
**Claimed and diskless boots** (stormcert#197): a boot from the appliance mints only when stormblock's
local-disk report (`/run/stormblock/local-disk.json`, beside the handover record, in the same
read-only mount) says `none`, so no drive of the machine's own carries slabs. forge1's 12-03 mint
was the other kind: its data half was torn (#1715), /init fell back to running diskless from the
appliance's clone, and that clone's blank `stormcert-data` got a new CA. With #197 that boot is
refused, and stormblock#775 (a4446789) no longer falls back over an unreadable data half.

**The CA escrow** (#1726, stormcert#205; the owner, 2026-12-04: "escrow is good, but it cant be
off the machine"). A lost `stormcert-data` (a dead drive, the erase word) comes back as the **same**
CA instead of needing a fresh install. The escrow never leaves the machine, because forge is optional infrastructure.
- **Where:** `stormcert-escrow`, its own 16M volume in the data half (an install keeps it), mounted
  at `/d/stormcert-escrow` and bound into the `stormcert` container alone, at `/data/stormcert-escrow`.
  On a system pair it is mirrored across both drives, like every data volume. Keeping it on a
  different drive from `stormcert-data` on other multi-drive nodes is stormblock#803.
- **Wiring:** the unit sets `STORMCERT_ESCROW=/data/stormcert-escrow`. Every tier-0 writer in
  `stormcert.toml` (stormcert-init, stormcert-sa*, renew) inherits it, and the stormcert server reads
  it as `--escrow` and puts each directory's state on `/metrics` (`stormcert_escrow_usable{dir}`).
- **Key:** the agent seals each file with AES-256-GCM. The wrapping key is sealed to the TPM
  (`/dev/tpmrm0`) where there is one. Otherwise it is `STORMCERT_ESCROW_KEY=/system-data/stormcert/escrow.key`,
  in system-data (the node's kept system state), off both volumes. That key file only guards
  against the escrow volume being read on its own; whoever reads both holds the CA (stormcert's README).
  On a diskless boot there is no system-data and nothing is escrowed. The agent says so, and the
  boot goes on.
- **Restore:** tier-0 empty or damaged, escrow valid → `CA restored from escrow`, and every
  certificate issued before still verifies. No usable copy → the mint guard refuses as above, after
  `STORMCERT_ESCROW_WAIT` (120 s) for a drive that comes up late.
- **Never erased:** the erase word lays `stormcert-data` only (stormblock#788). The stormpump and
  stormblock stages fail if any boot unit or the engine names the escrow anywhere except the mount
  list and the stormcert unit. A release erase (stormblock#291) is a deliberate wipe of everything
  the node holds for its cluster, the escrow included, and a deliberate new identity means erasing
  the escrow too.
- **Tested:** `deploy/test/mint-guard.sh`, run on the shipped agent, covers an install that escrows,
  tier-0 erased → same CA, CA key and SA key, and tier-0 plus escrow gone → refused.

Anonymous is still cluster-admin on `sno` and `bastion` (`--dev-anonymous-admin`), and it
stays so until every anonymous caller has an identity: vmimages (#382),
stormipmi (#380: its account and token ship; it calls anonymously until its config names
`stormipmi.token`), stormlb (#395), and stormcentral's install checks.

**Everything else the apiserver image mints into tier-0** (one-shots in its
stormd config, all `0600` under `/data/stormcert`; none leaves the node):

| file | what | for |
|---|---|---|
| `apiserver.{crt,key}` | serving, from `stormcert-init` (also creates the node CA, `ca.crt`) | `:6443` |
| `sa-token.{key,pub}` | the ServiceAccount signing keypair | the apiserver; every token below is signed with it |
| `node-admin.token` | `kube-system/node-admin` (cluster-admin) | `sc` in the ssh login (#60) |
| `console-admin.token` | `kube-system/stormconsole-admin`, bound to nothing | the console's own `:9094` admin bearer (#200) |
| `<sa>.token` | `kube-system/<sa>` for stormrdp, stormcluster, stormblock, stormdrive, stormstorage, stormimds, stormraid, ironprom, sectionsystems, stormconsole, registry | each service's own identity at the apiserver (roles in `86-`…`96-*.yaml`; the console's, which signs users in from `storm-users`, in `89-stormconsole.yaml`, #802; the node registry's, the Image controller, in `95-registry.yaml`, read by 10-registry from `/etc/stormcert/registry.token`, #1043) |
| `stormlb.token` | `storm-lb/stormlb`: the router's polls only (`85-stormlb.yaml`, #395) | stormlb |
| `stormipmi.token` | `storm-ipmi/stormipmi`: its BareMetalHosts, MachineBoots, BMCDiscoveries, NodeThermals and their CRDs, Nodes get/patch, Events, its kube-system Lease; Secrets get/create in `metal` only (`86-stormipmi.yaml`, #380) | stormipmi, once its `[kube] tokenFile` names it |
| `vm-migration.token` | kube-system/vm-migration: create/update `vmmigrations` (#682) | the kubelet's `--stormstorage-token-file`, sent to the cluster stormstorage | sno/master: `stormcert-sa-vm-migration`; worker: the join (stormcluster service_tokens) |
| `fastetcd.{crt,key}` | serving | fastetcd `:2379` (#146) |
| `apiserver-etcd-client`, `stormconsole-etcd`, `stormcluster-etcd` `.{crt,key}` | client | fastetcd's mutual TLS (#146) |
| `stormcluster-serving`, `stormcluster-client` (CN `stormcluster:<node>`, O `stormcluster:nodes`) | serving, client | stormcluster `:9102` (#279) |
| `stormconsole-client` (CN `stormconsole`) | client | the console reading `:9102` (#294) and vmimages (#320) |
| `kubelet-serving` | serving | kubelet `:10250` (#81) |
| `kube-controller-manager-serving`, `kube-scheduler-serving` | serving | `:10257`, `:10259` (#384) |
| `vmimages`, `stormdrive`, `router` | serving | `:9099` (#320), `:9092` (#352), the router (`*.storm1.g8.lo`, #363) |
| `ironprom-client` (CN `ironprom`) | client | the node scraper reading stormdrive (#352) |
| `stormupdate` | serving | stormupdate's aggregated listener `:9087`, named `stormupdate.storm-update.svc` (#1637) |
| `stormgit` | serving, `stormgit.stormgit.svc[.cluster.local]` | stormgit's HTTPS, as the Secret `stormgit/stormgit-tls` that `stormgit-secret` writes once the option is enabled (#1542) |
| `stormgit-certs.token` | `kube-system/stormgit-certs`: rights only from the stormgit option's Role (`get`/`update` `stormgit-tls`, `create` Secrets in `stormgit`) | `stormgit-secret` (`stormcert-agent k8s-secret --wait-for-namespace`, stormcert#179) |
| `stormcert-cabundle.token` | `storm-cert/stormcert-cabundle`: get/patch the two aggregated APIServices by name (`95-apiservice-cabundle.yaml`) | `apiservice-cabundle` (`stormcert-agent k8s-cabundle`), which keeps their `caBundle` set to the node CA (#1637, #1557, stormcert#178) |
| `front-proxy-client` (CN `front-proxy-client`) | client | the apiserver's `--proxy-client-cert-file`, presented to aggregated API servers; the node registry believes `X-Remote-User` only from this CN (#1557) |

The serving pairs other than the apiserver's name the node's name, address
and loopback (`registry` also names `registry.storm-registry.svc`, which the
aggregator verifies, #1557). stormcert's server on `:9098` signs with the same node CA
(`--tier0`, #289).

**The install-config API token** (#256, #82): stormpump writes it at first
boot as `/state/config/token-auth.csv` (`system:admin` in `system:masters`),
and the apiserver reads it with `--token-auth-file`, re-reading it every 5 s.
