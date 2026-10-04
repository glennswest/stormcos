#!/usr/bin/env bash
# The storage roles the release ships (#250).
#
#   sc-build deploy/test/storage-rbac.sh
#
# storage-admin may do anything in storage.storm.io and nothing else;
# storage-viewer may only read it; neither aggregates into the built-in
# admin/edit/view roles, and no other manifest grants storage.storm.io
# writes to anyone.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import glob, sys, yaml
docs = [d for f in sorted(glob.glob("deploy/manifests/*.yaml"))
        for d in yaml.safe_load_all(open(f)) if d]
roles = {d["metadata"]["name"]: d for d in docs if d.get("kind") == "ClusterRole"}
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

for n in ("storage-admin", "storage-viewer"):
    labels = (roles.get(n) or {}).get("metadata", {}).get("labels", {}) or {}
    agg = [k for k in labels if "aggregate-to" in k]
    (bad if agg else ok)(f"{n}: {'aggregates via ' + str(agg) if agg else 'no aggregation into admin/edit/view'}")

# No other role writes storage.storm.io (a wildcard group counts).
WRITE = {"*", "create", "update", "patch", "delete", "deletecollection"}
for name, r in roles.items():
    if name == "storage-admin":
        continue
    for rule in r.get("rules", []):
        groups = set(rule.get("apiGroups", []))
        if groups & {"storage.storm.io", "*"} and WRITE & set(rule.get("verbs", [])):
            bad(f"ClusterRole {name} can write storage.storm.io: {rule}")
if not fails:
    ok("no other ClusterRole in the release can write storage.storm.io")
sys.exit(1 if fails else 0)
PY
echo "PASS: storage-rbac"
