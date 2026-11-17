# Admin login (#802)

**Owner, 2026-11-06:** "Admin user should be able to do anything. We need to add
login please, openshift gives the admin user the password at end of install, how
can we do that. and lets make sure the admin user has all abilities, and we have
the ability to create different users as well for storage admin."

**Decided (master, 2026-11-06):** the installer mints the password, as
`openshift-install` does for kubeadmin. Nodes only ever hold its hash.

Status: **built in every piece; not on yet.** Sign-in turns on with the console's
registry config, applied with #200 (below). This page is the contract between the
pieces. Each is an issue.

## The shape

1. **Minted by the installer.** storminstall or stormcentral makes a random
   password and writes its hash into install-config as `adminPasswordHash`: an
   argon2id PHC string, as `stormconsole --hash-password` prints. The plaintext
   never enters install-config, the media, a log or an issue.
2. **Printed at the end.** `storminstall wait` and `stormcentral testhost install`
   print the console URL, the user `admin` and the password. The installer keeps
   its copy as it keeps `apiToken`: a 0600 file for storminstall, stormcentral's
   own record for test machines.
3. **On the node.** stormpump writes the hash to
   `/state/config/console/admin-password.hash` (0600) and replaces it from a newer
   install-config. The console unit binds that directory read-only, optionally, at
   `/etc/stormconsole/install`.
4. **In the cluster.** The console stores it as a Secret in `storm-users`, so it is
   the same on every node. It seeds from the file when no Secret exists. It
   replaces the Secret only if nobody has changed the password since this node
   seeded it, so a reinstall's printed password works, a joining node's does not
   overwrite the cluster's, and a password an admin changed stays changed.
5. **Identity.** Each user is a ServiceAccount in `storm-users`. The console mints
   the user's token with TokenRequest at sign-in, and acts upstream with it, so
   RBAC stays the one answer (#250). `storm-users/admin` is bound to
   `cluster-admin`, which is how admin can do anything: stormdrive and the engine
   review that bearer themselves and it passes.
6. **More users.** An admin creates them from the console (Admin → Users) or
   `sc user create <name> --role storage-admin`. A role is a binding to
   `storage-admin`, `storage-viewer` and so on.

With the apiserver down, nobody can sign in with a password. The per-node bearer
(stormconsole#102) is the way in then.

## Who does what

| piece | where | state |
|---|---|---|
| the password and printing it, test machines | stormcentral#1222 | see there |
| the password and printing it, ISO installs; the field | storminstall#28 | done |
| hash on the node | stormpump#210 | done |
| `storm-users`, `storm-users/admin` → `cluster-admin`, the console's bind | stormcos (`89-storm-users.yaml`) | done |
| the console's identity: `kube-system/stormconsole`, its token, its rights in `storm-users` | stormcos (`89-stormconsole.yaml`, `stormconsole.token`) | done |
| sign-in, seeding, users page, admin passes every check | stormconsole#266 | done (v0.33.0) |
| `sc user create` | sc#27 | done |
| the console's registry config (below) | the master | with #200 |
| :9094 over TLS and closed | #200, after stormcentral#807 | open |

**Login reaches a node only after #200.** A password must not cross plain HTTP, and
turning sign-in on closes :9094 to stormcentral's anonymous log reads until it
holds its own certificate (stormcentral#807, which needs forge's signer, #490).

## The console's identity

`89-stormconsole.yaml` is stormconsole's own `deploy/rbac/stormconsole.yaml` (less
its Namespace): `kube-system/stormconsole`, ClusterRole `stormcos:stormconsole`
(what it watches, its listed writes, and `clusterrolebindings` get/list for a
user's roles), and in `storm-users` the Roles `stormconsole-keys` (Secrets: the
password hashes, seeding `admin-password`, SSH keys) and `stormconsole-users`
(`serviceaccounts` get, `serviceaccounts/token` create). It has no cluster-wide
Secrets, no `bind`, `escalate` or `impersonate`: making users and binding their
roles is done as the signed-in administrator. The apiserver image mints its token
to `/data/stormcert/stormconsole.token`. `deploy/test/console-users-rbac.sh` runs
that path on a real rustkube.

The console uses it once its registry config says so (the master's, with #200):

```toml
[kubernetes]
server = "https://127.0.0.1:6443"
ca_file = "/data/stormcert/ca.crt"
token_file = "/data/stormcert/stormconsole.token"

[api]
user_namespace = "storm-users"
admin_password_file = "/etc/stormconsole/install/admin-password.hash"
```

**When this lands:** stormdrive's registry config goes back to
`[api] admin_gate = "enforce"` (stormconsole#165). It is on `audit` until console
login exists.
