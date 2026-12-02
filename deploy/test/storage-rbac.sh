#!/usr/bin/env bash
# The storage roles the release ships (#250).
#
#   sc-build deploy/test/storage-rbac.sh
#
# storage-admin may do anything in storage.storm.io and nothing else;
# storage-viewer may only read it; neither aggregates into the built-in
# admin/edit/view roles. Node controllers and the named service writers below
# have explicit resource sets, never a storage group wildcard.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import glob, sys, yaml
docs = [d for f in sorted(glob.glob("deploy/manifests/*.yaml"))
        for d in yaml.safe_load_all(open(f)) if d]
roles = {d["metadata"]["name"]: d for d in docs if d.get("kind") == "ClusterRole"}
bindings = [d for d in docs if d.get("kind") in ("ClusterRoleBinding", "RoleBinding")]
fails = 0
def ok(m): print(f"   [ok] {m}")
def bad(m):
    global fails; fails += 1; print(f"   [FAIL] {m}")

def rules(name):
    r = roles.get(name)
    if r is None:
        bad(f"no ClusterRole {name}"); return []
    return r.get("rules", [])

a = rules("storage-admin")
if a == [{"apiGroups": ["storage.storm.io"], "resources": ["*"], "verbs": ["*"]}]:
    ok("storage-admin: every verb on storage.storm.io, nothing else")
else:
    bad(f"storage-admin rules: {a}")
v = rules("storage-viewer")
if v == [{"apiGroups": ["storage.storm.io"], "resources": ["*"], "verbs": ["get", "list", "watch"]}]:
    ok("storage-viewer: read-only on storage.storm.io")
else:
    bad(f"storage-viewer rules: {v}")

u = rules("storage-user")
# delete, for what it created (#557; the engine reviews anyone else's object
# as destroy, stormblock#422), and never destroy or a wildcard.
if u == [{"apiGroups": ["storage.storm.io"], "resources": ["*"], "verbs": ["get", "list", "watch", "create", "update", "delete"]}] \
        and not any(v in ("destroy", "*") for r in u for v in r["verbs"]):
    ok("storage-user: read, create, update, delete on storage.storm.io; no destroy (#557: delete only of what it created, stormblock#422)")
else:
    bad(f"storage-user rules: {u}")

# Named forge client grants are virtual scope checks, not permissions on the
# ordinary volume API (#1709). The engine asks these for every named-client
# request, including reads (stormblock#772).
for scope in ("read", "map", "seal"):
    name = "stormcos:forge-client-" + scope
    want = [{"apiGroups": ["storage.storm.io"], "resources": ["forge-clients"], "verbs": [scope]}]
    (ok if rules(name) == want else bad)(f"{name}: only {scope} on forge-clients")

# sc-cred certificates' base group has no explicit grant. The seal group
# alone may destroy volumes; it cannot destroy slabs or change forge state.
name = "stormcos:credential-seal"
want = [{"apiGroups": ["storage.storm.io"], "resources": ["volumes"], "verbs": ["destroy"]}]
(ok if rules(name) == want else bad)(f"{name}: only destroy on volumes (#1710)")
for group, bound_roles in (("stormcentral:scope:seal", [name]), ("stormcentral:credential", [])):
    got = [b["roleRef"]["name"] for b in bindings
           if any(s.get("kind") == "Group" and s.get("name") == group for s in b.get("subjects", []))]
    (ok if got == bound_roles else bad)(f"{group}: bindings {got}, want {bound_roles}")

for n in ("storage-admin", "storage-viewer", "storage-user"):
    labels = (roles.get(n) or {}).get("metadata", {}).get("labels", {}) or {}
    agg = [k for k in labels if "aggregate-to" in k]
    (bad if agg else ok)(f"{n}: {'aggregates via ' + str(agg) if agg else 'no aggregation into admin/edit/view'}")

# Controllers: the role -> the resources it may write (and no others), and
# which of those it may delete. Its writes are status, finalizers and keeping
# what it finds on the node; a person's change still needs storage-admin.
# Reads are not limited, and rules outside storage.storm.io (a node's labels,
# Events) are allowed as long as they do not reach it through a wildcard.
CONTROLLERS = {
    # It only reads RaidBenches and reports on them (#856): making one, which
    # overwrites drives, is storage-admin's.
    "stormraid-controller": ({"raidsets", "raidpools", "raidspares",
                              "raidsets/status", "raidpools/status", "raidspares/status",
                              "raidbenches/status"}, set()),
    # stormdrive keeps this node's Drive, Shelf and HostBusAdapter inventory:
    # objects leaving the node are deleted. DriveOperations and CardOperations
    # remain a person's storage-admin write; the controller only reports their
    # status (#369, stormdrive#1242).
    "stormdrive-controller": ({"drives", "drives/status", "shelves", "shelves/status",
                               "hostbusadapters", "hostbusadapters/status",
                               "driveoperations/status", "drivepolicies/status",
                               "cardoperations/status"},
                              {"drives", "shelves", "hostbusadapters"}),
    # The forge server gives its engine forge's trust (#490, stormcert#81): that
    # one resource, never a delete, and never destroy (stormblock#555).
    "stormcos:forge-trust": ({"forge"}, set()),
}
WRITES = {"create", "update", "patch", "delete", "deletecollection", "settrust", "*"}
for name, (allowed, deletable) in CONTROLLERS.items():
    for rule in rules(name):
        verbs, res, groups = set(rule.get("verbs", [])), set(rule.get("resources", [])), set(rule.get("apiGroups", []))
        if "*" in groups or "*" in verbs or "*" in res:
            bad(f"controller {name} has a wildcard: {rule}")
        elif "storage.storm.io" not in groups:
            continue
        elif verbs & WRITES and not res <= allowed:
            bad(f"controller {name} writes past its own kinds: {rule}")
        elif verbs & {"delete", "deletecollection"} and not res <= deletable:
            bad(f"controller {name} deletes what it may not: {rule}")
    ok(f"controller {name}: writes only {sorted(allowed)}, deletes {sorted(deletable) or 'nothing'}")

# Other service writers have fixed scopes; these were omitted from the old
# catch-all assertion (#1556), which rejected rights already shipped for
# stormblock, migration and the registry. Keep their exact rules here so a
# future expansion cannot silently pass the storage security check.
DIRECT_WRITERS = {
    "stormcos:stormblock-objects": [
        {"apiGroups": ["storage.storm.io"],
         "resources": ["volumes", "volumes/status", "replications", "replications/status",
                       "nodeinstalls", "nodeinstalls/status", "goldens", "goldens/status"],
         "verbs": ["get", "list", "watch", "create", "update", "patch", "delete"]}],
    "stormcos:vm-migration": [
        {"apiGroups": ["storage.storm.io"], "resources": ["vmmigrations"],
         "verbs": ["create", "update"]}],
    "stormcos:registry-engine": [
        {"apiGroups": ["storage.storm.io"],
         "resources": ["fstemplates", "volumes", "images", "pallets", "goldens"],
         "verbs": ["destroy"]},
        {"apiGroups": ["storage.storm.io"], "resources": ["goldens"],
         "verbs": ["create"]},
        {"apiGroups": ["storage.storm.io"], "resources": ["volumes", "exports"],
         "verbs": ["delete"]}],
}
for name, want in DIRECT_WRITERS.items():
    (ok if rules(name) == want else bad)(f"{name}: exact service storage scope")

# No other role writes storage.storm.io (a wildcard group counts).
WRITE = {"*", "create", "update", "patch", "delete", "deletecollection", "destroy", "settrust", "map", "seal"}
# What every booting node trusts (#837, stormblock#555): only the forge role names
# settrust, on forge only, and it has no way to turn forge off. storage-admin has
# it through its `*`.
for name, r in roles.items():
    for rule in r.get("rules", []):
        if rule.get("apiGroups") and set(rule["apiGroups"]) & {"storage.storm.io", "*"} and "settrust" in rule.get("verbs", []):
            if name != "stormcos:forge-trust" or rule.get("resources") != ["forge"]:
                bad(f"ClusterRole {name} may set forge's trust: {rule}")
            elif set(rule["verbs"]) & {"destroy", "update", "*"}:
                bad(f"stormcos:forge-trust has more than get and settrust: {rule}")
ok("settrust: named only by stormcos:forge-trust, on forge")
for name, r in roles.items():
    # stormupdate applies a whole release's cluster objects, of any kind
    # (stormcentral#239), so its own role (stormupdate's rbac.yaml, verbatim)
    # reaches every group with get/patch/create; its engine release verbs are
    # stormcos:stormupdate-releases, releases only (#208, stormupdate#12).
    if name == "stormcos:stormupdate-releases":
        for rule in r.get("rules", []):
            if rule.get("apiGroups") != ["storage.storm.io"] or rule.get("resources") != ["releases"]:
                bad(f"stormcos:stormupdate-releases reaches past releases: {rule}")
        continue
    if name in ("storage-admin", "storage-user", "stormupdate") or name in CONTROLLERS or name in DIRECT_WRITERS or name in {"stormcos:forge-client-map", "stormcos:forge-client-seal", "stormcos:credential-seal"}:
        continue
    for rule in r.get("rules", []):
        groups = set(rule.get("apiGroups", []))
        if groups & {"storage.storm.io", "*"} and WRITE & set(rule.get("verbs", [])):
            bad(f"ClusterRole {name} can write storage.storm.io: {rule}")
if not fails:
    ok("no other ClusterRole in the release can write storage.storm.io (the exact service and controller roles above excepted)")
sys.exit(1 if fails else 0)
PY
echo "PASS: storage-rbac"
