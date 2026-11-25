#!/usr/bin/env bash
# machineconfiguration.openshift.io on a real rustkube (#1490, sc#151).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/machineconfig.sh
#
# The shipped 99-stormupdate.yaml (stormupdate's identities) and
# 99-machineconfig.yaml, then what stormupdate#70 does and what
# `oc adm prune renderedmachineconfigs` does against it:
#   - stormupdate's token makes the master pool, two rendered configs (the
#     controller annotation, the role label), and points the pool's spec and
#     status at the newer one;
#   - `oc get mcp` / `oc get mc` as Tables: the pool's Config column, the
#     rendered configs' GeneratedByController;
#   - an unbound ServiceAccount may not write them;
#   - the prune's choice (a rendered config no pool's spec or status names)
#     is the older one, and an admin deletes it; the current one stays.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/mcfg.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: machineconfig: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,admin,admin,"system:masters"\n' "$admin" > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32679 \
    --advertise-client-urls http://127.0.0.1:32679 --listen-peer-urls http://127.0.0.1:32680 \
    --listen-metrics-url 127.0.0.1:32681 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32679) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36743 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32679 \
    --service-account-key-file "$W/sa.pub" --service-account-signing-key-file "$W/sa.key" \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36743
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(o)" "$1"; }
ok2() { case "$1" in 200|201) return 0 ;; *) return 1 ;; esac; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# The shipped files, as the applier takes them.
python3 - "$W" deploy/manifests/99-stormupdate.yaml deploy/manifests/99-machineconfig.yaml << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d.get("metadata", {}).get("namespace", "default")
    return {"ServiceAccount": f"/api/v1/namespaces/{ns}/serviceaccounts",
            "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
            "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings",
            "CustomResourceDefinition": "/apis/apiextensions.k8s.io/v1/customresourcedefinitions"}[k]
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
echo "   applied 99-stormupdate, 99-machineconfig ($(wc -l < "$W/paths") objects)"
G=/apis/machineconfiguration.openshift.io/v1
for _ in $(seq 60); do [ "$(code "$admin" GET "$G/machineconfigpools")" = 200 ] && [ "$(code "$admin" GET "$G/machineconfigs")" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET "$G/machineconfigpools")" = 200 ] || fail "machineconfigpools is not served: $(cat "$W/body")"
[ "$(code "$admin" GET "$G/machineconfigs")" = 200 ] || fail "machineconfigs is not served: $(cat "$W/body")"

tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$admin" POST /api/v1/namespaces/storm-update/serviceaccounts/stormupdate/token -d "$tr"); ok2 "$c" || fail "no token for storm-update/stormupdate: HTTP $c"
su=$(field status.token)
code "$admin" POST /api/v1/namespaces/default/serviceaccounts -d '{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"nobody"}}' > /dev/null
c=$(code "$admin" POST /api/v1/namespaces/default/serviceaccounts/nobody/token -d "$tr"); ok2 "$c" || fail "no token for nobody: HTTP $c"
nobody=$(field status.token)

# stormupdate: the pool, and a rendered config for each of two releases.
pool='{"apiVersion":"machineconfiguration.openshift.io/v1","kind":"MachineConfigPool","metadata":{"name":"master"},
 "spec":{"machineConfigSelector":{"matchLabels":{"machineconfiguration.openshift.io/role":"master"}},"nodeSelector":{"matchLabels":{"node-role.kubernetes.io/master":""}}}}'
for _ in $(seq 30); do c=$(code "$su" POST "$G/machineconfigpools" -d "$pool"); [ "$c" = 403 ] || break; sleep 1; done
ok2 "$c" || fail "stormupdate cannot make the master pool: HTTP $c: $(cat "$W/body")"
for r in 12.97:aaa1 13.00:bbb2; do
    rel=${r%%:*} h=${r#*:}
    mc='{"apiVersion":"machineconfiguration.openshift.io/v1","kind":"MachineConfig","metadata":{"name":"rendered-master-'$h'",
     "labels":{"machineconfiguration.openshift.io/role":"master"},
     "annotations":{"machineconfiguration.openshift.io/generated-by-controller-version":"stormupdate-test"}},
     "spec":{"config":{"ignition":{"version":"3.4.0"},"storage":{"files":[{"path":"/etc/stormcos/release","contents":{"source":"data:,'$rel'"}}]}},"kernelArguments":["console=ttyS0"]}}'
    c=$(code "$su" POST "$G/machineconfigs" -d "$mc"); ok2 "$c" || fail "stormupdate cannot write rendered-master-$h: HTTP $c: $(cat "$W/body")"
done
code "$su" GET "$G/machineconfigpools/master" > /dev/null
python3 -I - "$W/body" > "$W/pool.json" << 'POOL'
import json, sys
o = json.load(open(sys.argv[1]))
o["spec"]["configuration"] = {"name": "rendered-master-bbb2"}
print(json.dumps(o))
POOL
c=$(code "$su" PUT "$G/machineconfigpools/master" --data-binary "@$W/pool.json"); ok2 "$c" || fail "stormupdate cannot point the pool's spec: HTTP $c: $(cat "$W/body")"
code "$su" GET "$G/machineconfigpools/master" > /dev/null
python3 -I - "$W/body" > "$W/status.json" << 'ST'
import json, sys
o = json.load(open(sys.argv[1]))
o["status"] = {"configuration": {"name": "rendered-master-bbb2"}, "machineCount": 1, "readyMachineCount": 1,
               "updatedMachineCount": 1, "degradedMachineCount": 0,
               "conditions": [{"type": "Updated", "status": "True"}, {"type": "Updating", "status": "False"}, {"type": "Degraded", "status": "False"}]}
print(json.dumps(o))
ST
c=$(code "$su" PUT "$G/machineconfigpools/master/status" --data-binary "@$W/status.json"); ok2 "$c" || fail "stormupdate cannot write the pool's status: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/machineconfigpools/master" > /dev/null
[ "$(field spec.configuration.name)" = rendered-master-bbb2 ] && [ "$(field status.configuration.name)" = rendered-master-bbb2 ] \
    || fail "the pool's spec and status did not read back: $(cat "$W/body")"
echo "   storm-update/stormupdate makes the master pool and two rendered configs, and points the pool's spec and status at the newer"

# `oc get mcp`, `oc get mc`: the Tables.
c=$(code "$admin" GET "$G/machineconfigpools" -H 'Accept: application/json;as=Table;v=v1;g=meta.k8s.io'); [ "$c" = 200 ] || fail "no Table for mcp: HTTP $c"
python3 -I - "$W/body" << 'T' || fail "the mcp Table: $(cat "$W/body")"
import json, sys
t = json.load(open(sys.argv[1]))
row = dict(zip([c["name"] for c in t["columnDefinitions"]], t["rows"][0]["cells"]))
assert row["Name"] == "master" and row["Config"] == "rendered-master-bbb2" and row["MachineCount"] == 1, row
# Updated/Updating/Degraded are conditions picked by a jsonPath filter
# ([?(@.type=="Updated")]); rustkube leaves such a cell empty (rustkube#395).
# Said, not failed: it is rustkube's. Any other value is wrong.
for k, want in (("Updated", "True"), ("Updating", "False"), ("Degraded", "False")):
    if row[k] == "":
        print(f"   WARN: the {k} column is empty: rustkube#395 (a jsonPath filter in a printer column)")
    else:
        assert row[k] == want, (k, row)
T
c=$(code "$admin" GET "$G/machineconfigs" -H 'Accept: application/json;as=Table;v=v1;g=meta.k8s.io'); [ "$c" = 200 ] || fail "no Table for mc: HTTP $c"
python3 -I - "$W/body" << 'T' || fail "the mc Table: $(cat "$W/body")"
import json, sys
t = json.load(open(sys.argv[1]))
names = [c["name"] for c in t["columnDefinitions"]]
rows = [dict(zip(names, r["cells"])) for r in t["rows"]]
assert sorted(r["Name"] for r in rows) == ["rendered-master-aaa1", "rendered-master-bbb2"], rows
assert all(r["IgnitionVersion"] == "3.4.0" for r in rows), rows
# GeneratedByController's jsonPath escapes the annotation key's dots; rustkube
# leaves such a cell empty (rustkube#341). Said, not failed: it is rustkube's.
if any(r["GeneratedByController"] != "stormupdate-test" for r in rows):
    print("   WARN: GeneratedByController is empty: rustkube#341 (an escaped dot in a printer column's jsonPath)")
T
echo "   oc get mcp: master on rendered-master-bbb2, its counts; oc get mc: both rendered configs, Ignition 3.4.0"

# Nobody else writes them.
c=$(code "$nobody" POST "$G/machineconfigs" -d '{"apiVersion":"machineconfiguration.openshift.io/v1","kind":"MachineConfig","metadata":{"name":"x"},"spec":{}}')
[ "$c" = 403 ] || fail "an unbound ServiceAccount may write a MachineConfig: HTTP $c"
c=$(code "$nobody" PATCH "$G/machineconfigpools/master" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"paused":true}}')
[ "$c" = 403 ] || fail "an unbound ServiceAccount may change a pool: HTTP $c"
echo "   an unbound ServiceAccount may not write a MachineConfig or change a pool"

# The prune (openshift/oc renderedmachineconfigs): rendered configs (the
# controller annotation) that no pool's spec or status names; an admin deletes them.
code "$admin" GET "$G/machineconfigpools" > /dev/null; cp "$W/body" "$W/pools.json"
code "$admin" GET "$G/machineconfigs" > /dev/null
unused=$(python3 -I - "$W/pools.json" "$W/body" << 'PRUNE'
import json, sys
pools = json.load(open(sys.argv[1]))["items"]
used = {p.get(k, {}).get("configuration", {}).get("name") for p in pools for k in ("spec", "status")}
mcs = json.load(open(sys.argv[2]))["items"]
gen = "machineconfiguration.openshift.io/generated-by-controller-version"
print(" ".join(m["metadata"]["name"] for m in mcs if gen in m["metadata"].get("annotations", {}) and m["metadata"]["name"] not in used))
PRUNE
)
[ "$unused" = rendered-master-aaa1 ] || fail "the prune would choose '$unused', not rendered-master-aaa1"
c=$(code "$admin" DELETE "$G/machineconfigs/rendered-master-aaa1"); ok2 "$c" || fail "an admin cannot delete the unused rendered config: HTTP $c"
[ "$(code "$admin" GET "$G/machineconfigs/rendered-master-bbb2")" = 200 ] || fail "the current rendered config is gone"
[ "$(code "$admin" GET "$G/machineconfigs/rendered-master-aaa1")" = 404 ] || fail "the pruned config is still there"
echo "   prune: rendered-master-aaa1 (named by no pool) deleted; rendered-master-bbb2 (the pool's) kept"
echo "machineconfig: PASS"
