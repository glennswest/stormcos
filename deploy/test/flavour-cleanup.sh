#!/usr/bin/env bash
# deploy/node/flavour-cleanup.sh on a real rustkube (#1652), with the list the
# build makes (deploy/node/flavour-cleanup-list.py).
#   1. Cilium's shipped objects in the datastore, a flowsdn node: every one goes
#      but the CRDs; flowsdn's DaemonSet and an unrelated kube-system object stay.
#   2. The same again: nothing left to delete, exit 0, no refusal.
#   3. A cilium node over flowsdn's objects: flowsdn's go, Cilium's stay.
#   4. Both images, or neither: nothing is touched.
#   5. `nodes` (an SNO): an earlier install's Node goes, its own stays, and
#      nothing goes while no Node of its own name exists.
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/flavour-cleanup.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/flc.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: flavour-cleanup: $*" >&2; tail -20 "$W/run.log" >&2 2>/dev/null || true; tail -10 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
root=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,root,root,"system:masters"\n' "$root" > "$W/tokens.csv"
"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32479 \
    --advertise-client-urls http://127.0.0.1:32479 --listen-peer-urls http://127.0.0.1:32480 \
    --listen-metrics-url 127.0.0.1:32481 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32479) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36543 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32479 \
    --service-account-key-file "$W/sa.pub" --service-account-signing-key-file "$W/sa.key" \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36543
code() { curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $root" -H 'Content-Type: application/json' -X "$1" "${@:3}" "$A$2"; }
for _ in $(seq 360); do [ "$(code GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code GET /readyz)" = 200 ] || fail "the apiserver never became ready"

# Each document of these files POSTed to its collection (as the applier makes
# them), and their (path, kind, name) listed in $W/<list>.
apply() { local list=$1; shift
    python3 -I - "$W" "$list" "$@" << 'PY'
import json, sys, yaml
w, lst, files = sys.argv[1], sys.argv[2], sys.argv[3:]
core = {"Namespace": "namespaces", "ServiceAccount": "serviceaccounts", "ConfigMap": "configmaps", "Service": "services"}
apps = {"DaemonSet": "daemonsets", "Deployment": "deployments"}
rbac = {"ClusterRole": "clusterroles", "ClusterRoleBinding": "clusterrolebindings", "Role": "roles", "RoleBinding": "rolebindings"}
out = open(f"{w}/{lst}", "w"); n = 0
plural = {}   # a custom kind's resource, from its CRD's spec.names (any file of the set, or deploy/manifests)
import glob
for f in files + glob.glob("deploy/manifests/*crd*.yaml"):
    for d in yaml.safe_load_all(open(f)):
        if d and d.get("kind") == "CustomResourceDefinition":
            plural[d["spec"]["names"]["kind"]] = d["spec"]["names"]["plural"]
for f in files:
    for d in yaml.safe_load_all(open(f)):
        if not d: continue
        k, m = d["kind"], d["metadata"]; ns = m.get("namespace")
        if k in core: base = "/api/v1"; r = core[k]
        elif k in apps: base = "/apis/apps/v1"; r = apps[k]
        elif k in rbac: base = "/apis/rbac.authorization.k8s.io/v1"; r = rbac[k]
        elif k == "CustomResourceDefinition": base = "/apis/apiextensions.k8s.io/v1"; r = "customresourcedefinitions"
        else:
            g, v = d["apiVersion"].split("/"); base = f"/apis/{g}/{v}"; r = plural[k]
        coll = f"{base}/namespaces/{ns}/{r}" if ns else f"{base}/{r}"
        json.dump(d, open(f"{w}/doc{lst}{n}.json", "w"))
        print(n, coll, f"{coll}/{m['name']}", k, file=out); n += 1
PY
    while read -r i coll item kind; do
        c=$(code POST "$coll" --data-binary "@$W/doc$list$i.json"); [ "$c" = 201 ] || [ "$c" = 200 ] || [ "$c" = 409 ] || fail "POST $coll: HTTP $c: $(cat "$W/body")"
        if [ "$kind" = CustomResourceDefinition ]; then sleep 2; fi
    done < "$W/$list"
}
exists() { local c; c=$(code GET "$1"); [ "$c" = 200 ] && ! grep -q '"deletionTimestamp"' "$W/body"; }
run() { # <cilium-image?> <flowsdn-image?>: a node's /pallets as the script sees them
    rm -rf "$W/node"; mkdir -p "$W/node/cil" "$W/node/fsd"
    python3 deploy/node/flavour-cleanup-list.py deploy/manifests > "$W/node/list"
    printf '%s' "$root" > "$W/node/token"
    [ "$1" = 1 ] && mkdir -p "$W/node/cil/usr"
    [ "$2" = 1 ] && { mkdir -p "$W/node/fsd/manifests"; echo 'kind: DaemonSet' > "$W/node/fsd/manifests/flowsdn.yaml"; }
    FLC_ONESHOT=1 FLC_LIST="$W/node/list" FLC_CILIUM="$W/node/cil" FLC_FLOWSDN="$W/node/fsd" FLC_WAIT_SECS=30 \
        FLC_API="$A" FLC_CA="$W/ca.crt" FLC_TOKEN_FILE="$W/node/token" \
        bash deploy/node/flavour-cleanup.sh > "$W/run.log" 2>&1 || fail "the script exited $?"
}

cil=(deploy/manifests/10-cilium-namespace.yaml deploy/manifests/2*-cilium-*.yaml deploy/manifests/3*-cilium-*.yaml
     deploy/manifests/4*-cilium-*.yaml deploy/manifests/5*-cilium-*.yaml deploy/manifests/6*-cilium-*.yaml
     deploy/manifests/7*-cilium-*.yaml deploy/manifests/75-hubble-relay.yaml)
cat > "$W/flowsdn.yaml" << 'YAML'
apiVersion: v1
kind: ServiceAccount
metadata: {name: flowsdn, namespace: kube-system}
---
apiVersion: v1
kind: ConfigMap
metadata: {name: flowsdn-config, namespace: kube-system}
---
apiVersion: apps/v1
kind: DaemonSet
metadata: {name: flowsdn, namespace: kube-system}
spec:
  selector: {matchLabels: {app: flowsdn}}
  template:
    metadata: {labels: {app: flowsdn}}
    spec: {hostNetwork: true, containers: [{name: agent, image: /pallets/flowsdn}]}
---
apiVersion: apps/v1
kind: Deployment
metadata: {name: flowsdn-operator, namespace: kube-system}
spec:
  selector: {matchLabels: {app: flowsdn-operator}}
  template:
    metadata: {labels: {app: flowsdn-operator}}
    spec: {containers: [{name: op, image: /pallets/flowsdn}]}
---
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: flowsdn}
rules: []
---
apiVersion: v1
kind: ConfigMap
metadata: {name: someone-elses, namespace: kube-system}
YAML

# 1. A flowsdn node over Cilium's kept objects.
apply cil "${cil[@]}"; apply fsd "$W/flowsdn.yaml"
n=$(wc -l < "$W/cil"); exists /apis/apps/v1/namespaces/kube-system/daemonsets/cilium || fail "Cilium's DaemonSet did not apply"
run 0 1
grep -q 'this node is flowsdn: clearing' "$W/run.log" || fail "it did not see a flowsdn node: $(cat "$W/run.log")"
left=0
while read -r i coll item kind; do
    if [ "$kind" = CustomResourceDefinition ]; then exists "$item" || fail "a CRD went: $item (CRDs are kept, #668)"; continue; fi
    exists "$item" && { echo "   left: $item"; left=$((left + 1)); }
done < "$W/cil"
[ "$left" = 0 ] || fail "$left of Cilium's objects are still there: $(cat "$W/run.log")"
for o in /apis/apps/v1/namespaces/kube-system/daemonsets/flowsdn /api/v1/namespaces/kube-system/configmaps/someone-elses \
         /api/v1/namespaces/kube-system /api/v1/namespaces/default; do
    exists "$o" || fail "it deleted $o, which is not Cilium's"
done
grep -q 'refused' "$W/run.log" && fail "a delete was refused: $(cat "$W/run.log")"
echo "   flowsdn node: all $n of Cilium's documents gone but its 2 CRDs; flowsdn's DaemonSet, kube-system, default and an unrelated ConfigMap stay"

# 2. Again: idempotent.
run 0 1
grep -q 'flavour-cleanup: done: 0 deleted$' "$W/run.log" || fail "the second run deleted something or was refused: $(cat "$W/run.log")"
echo "   second run: nothing left to delete, done"

# 3. A cilium node over flowsdn's kept objects.
# (cilium-secrets is still Terminating from 1: no controller-manager here.)
apply cil2 deploy/manifests/50-cilium-config.yaml deploy/manifests/60-cilium-agent.yaml deploy/manifests/70-cilium-operator.yaml
run 1 0
grep -q 'this node is cilium: clearing' "$W/run.log" || fail "it did not see a cilium node: $(cat "$W/run.log")"
for o in /apis/apps/v1/namespaces/kube-system/daemonsets/flowsdn /apis/apps/v1/namespaces/kube-system/deployments/flowsdn-operator \
         /api/v1/namespaces/kube-system/configmaps/flowsdn-config /api/v1/namespaces/kube-system/serviceaccounts/flowsdn \
         /apis/rbac.authorization.k8s.io/v1/clusterroles/flowsdn; do
    exists "$o" && fail "flowsdn's $o is still there: $(cat "$W/run.log")"
done
for o in /apis/apps/v1/namespaces/kube-system/daemonsets/cilium /apis/apps/v1/namespaces/kube-system/deployments/cilium-operator \
         /api/v1/namespaces/kube-system/configmaps/someone-elses; do
    exists "$o" || fail "a cilium node lost $o"
done
echo "   cilium node: flowsdn's agent, operator, config, ServiceAccount and ClusterRole gone; Cilium's and the rest stay"

# 4. Both images, or neither: nothing.
for both in "1 1" "0 0"; do
    run $both
    grep -q 'not one flavour, nothing to clear' "$W/run.log" || fail "images $both: $(cat "$W/run.log")"
done
exists /apis/apps/v1/namespaces/kube-system/daemonsets/cilium || fail "both/neither deleted Cilium's DaemonSet"
echo "   both images or neither: nothing touched"
# 4b. As PID 1 runs it (#1662): no FLC_ONESHOT, so once done it stays up and
# never exits (stormpump restarts anything that exits, an exit 0 included).
rm -rf "$W/node"; mkdir -p "$W/node/cil" "$W/node/fsd"; printf '%s' "$root" > "$W/node/token"
rc=0; FLC_CILIUM="$W/node/cil" FLC_FLOWSDN="$W/node/fsd" FLC_WAIT_SECS=30 FLC_API="$A" FLC_CA="$W/ca.crt" \
    FLC_TOKEN_FILE="$W/node/token" timeout 5 bash deploy/node/flavour-cleanup.sh > "$W/run.log" 2>&1 || rc=$?
[ "$rc" = 124 ] || fail "as a boot unit, nothing to do: it exited $rc instead of staying up (#1662): $(cat "$W/run.log")"
grep -q 'nothing to clear' "$W/run.log" || fail "as a boot unit: $(cat "$W/run.log")"
echo "   as a boot unit: done, and it stays up rather than exiting into a restart (#1662)"
# 5. An SNO's earlier installs' Nodes (server8: server8b beside storm-84ae30).
mknode() { printf '{"apiVersion":"v1","kind":"Node","metadata":{"name":"%s"},"spec":{"podCIDR":"10.115.0.0/16"}}' "$1" > "$W/node-$1.json"
    c=$(code POST /api/v1/nodes --data-binary "@$W/node-$1.json"); [ "$c" = 201 ] || [ "$c" = 409 ] || fail "Node $1: HTTP $c: $(cat "$W/body")"; }
runnodes() { printf '%s' "$root" > "$W/node/token"
    FLC_ONESHOT=1 FLC_NODE="$1" FLC_WAIT_SECS=10 FLC_API="$A" FLC_CA="$W/ca.crt" FLC_TOKEN_FILE="$W/node/token" \
        bash deploy/node/flavour-cleanup.sh nodes > "$W/run.log" 2>&1 || fail "nodes: the script exited $?"; }
mknode server8b; mknode storm-84ae30
runnodes storm-ghost                     # no Node of its own name: nothing may go
exists /api/v1/nodes/server8b && exists /api/v1/nodes/storm-84ae30 || fail "Nodes went with no Node of this machine's name: $(cat "$W/run.log")"
grep -q 'no Node storm-ghost' "$W/run.log" || fail "a name that matches no Node did not wait and leave: $(cat "$W/run.log")"
runnodes storm-84ae30
exists /api/v1/nodes/server8b && fail "the earlier install's Node server8b is still there: $(cat "$W/run.log")"
exists /api/v1/nodes/storm-84ae30 || fail "it deleted this machine's own Node"
runnodes storm-84ae30
grep -q 'no earlier install' "$W/run.log" || fail "a second run found more to retire: $(cat "$W/run.log")"
echo "   SNO: an earlier install's Node retired, its own kept; none touched while no Node of its name exists; a second run is quiet"
echo "flavour-cleanup: PASS"
