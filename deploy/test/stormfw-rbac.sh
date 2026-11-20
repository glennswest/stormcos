#!/usr/bin/env bash
# stormfw's CRD, default policy and role against a real rustkube (#877, stormcos#558).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormfw-rbac.sh
#
# The default policy must survive the shipped CRD's schema whole (a pruned rule
# would be a port quietly unguarded), and stormfw's token must do exactly what
# its controller does: read policies and the backend's CRD, render into the
# backend's cluster-wide policy, keep the policy's status; nothing else.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/fwrbac.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormfw-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,admin,admin,"system:masters"\n' "$admin" > "$W/tokens.csv"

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
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# The shipped 96-cadvisor.yaml, 95-ironprom.yaml's ServiceAccount, and an unbound one.

# The shipped files in order, as the applier takes them, plus a stand-in for
# Cilium's policy CRD (its real one ships with the cilium flavour).
python3 - "$W" << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
P = {"ServiceAccount": "/api/v1/namespaces/{ns}/serviceaccounts",
     "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
     "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings",
     "Role": "/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/roles",
     "RoleBinding": "/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/rolebindings",
     "CustomResourceDefinition": "/apis/apiextensions.k8s.io/v1/customresourcedefinitions"}
docs = []
for f in ("95-stormfw-crd.yaml", "95-stormfw.yaml"):
    docs += [d for d in yaml.safe_load_all(open("deploy/manifests/" + f)) if d]
docs.append({"apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition",
    "metadata": {"name": "ciliumclusterwidenetworkpolicies.cilium.io"},
    "spec": {"group": "cilium.io", "scope": "Cluster",
             "names": {"kind": "CiliumClusterwideNetworkPolicy", "plural": "ciliumclusterwidenetworkpolicies", "singular": "ciliumclusterwidenetworkpolicy"},
             "versions": [{"name": "v2", "served": True, "storage": True,
                           "schema": {"openAPIV3Schema": {"type": "object", "x-kubernetes-preserve-unknown-fields": True}}}]}})
with open(f"{sys.argv[1]}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{sys.argv[1]}/o{i}.json", "w")); print(i, P[d["kind"]].format(ns=d["metadata"].get("namespace", "")), file=out)  # its own project (#1240)
d = [x for x in yaml.safe_load_all(open("deploy/manifests/95-stormfw-default.yaml")) if x]
assert len(d) == 1 and d[0]["kind"] == "HostFirewallPolicy" and d[0]["spec"]["mode"] == "audit", d
assert d[0]["metadata"]["labels"]["addonmanager.kubernetes.io/mode"] == "EnsureExists", d[0]["metadata"]
json.dump(d[0], open(f"{sys.argv[1]}/default.json", "w"))
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

G=/apis/stormfw.storm.io/v1alpha1/hostfirewallpolicies
for _ in $(seq 60); do c=$(code "$admin" POST "$G" --data-binary "@$W/default.json"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "the default policy: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/default" > /dev/null
python3 -I -c "
import json
w=json.load(open('$W/default.json'))['spec']; g=json.load(open('$W/body'))['spec']
assert g == w, ('the CRD pruned the default policy', g, w)
names=[r['name'] for r in g['ingress']]
assert 'vm-migration' in names and g['mode']=='audit', names
" || fail "the default policy did not come back as written: $(cat "$W/body")"
echo "   default policy: applied through the shipped CRD and read back whole (audit, $(python3 -I -c "import json;print(len(json.load(open('$W/body'))['spec']['ingress']))") rules)"

tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$admin" POST /api/v1/namespaces/kube-system/serviceaccounts/stormfw/token -d "$tr"); [ "$c" = 200 ] || [ "$c" = 201 ] || fail "no token for stormfw: HTTP $c"
fw=$(field status.token)

# What its controller does, with its token.
[ "$(code "$fw" GET "$G")" = 200 ] || fail "stormfw cannot list policies: $(cat "$W/body")"
c=$(code "$fw" GET /apis/apiextensions.k8s.io/v1/customresourcedefinitions/ciliumclusterwidenetworkpolicies.cilium.io); [ "$c" = 200 ] || fail "stormfw cannot read the backend's CRD: HTTP $c"
C=/apis/cilium.io/v2/ciliumclusterwidenetworkpolicies
c=$(code "$fw" POST "$C" -d '{"apiVersion":"cilium.io/v2","kind":"CiliumClusterwideNetworkPolicy","metadata":{"name":"stormfw-default","labels":{"stormfw.storm.io/policy":"default"}},"spec":{"nodeSelector":{}}}'); [ "$c" = 201 ] || fail "stormfw cannot create the Cilium policy: HTTP $c: $(cat "$W/body")"
code "$fw" GET "$C/stormfw-default" > /dev/null; o=$(cat "$W/body")
c=$(code "$fw" PUT "$C/stormfw-default" -d "$o"); [ "$c" = 200 ] || fail "stormfw cannot replace the Cilium policy: HTTP $c: $(cat "$W/body")"
c=$(code "$fw" PATCH "$G/default/status" -H 'Content-Type: application/merge-patch+json' -d '{"status":{"ready":false,"backend":"cilium","message":"test"}}')
[ "$c" = 200 ] || fail "stormfw cannot patch a policy's status: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/default" > /dev/null
[ "$(field status.backend)" = cilium ] || fail "the policy's status was pruned: $(cat "$W/body")"
c=$(code "$fw" DELETE "$C/stormfw-default"); [ "$c" = 200 ] || fail "stormfw cannot delete an orphaned Cilium policy: HTTP $c"
echo "   stormfw's token: lists policies, reads the backend CRD, creates/replaces/deletes the Cilium policy, patches status (kept)"

# And nothing beyond it.
c=$(code "$fw" PUT "$G/default" --data-binary "@$W/default.json"); [ "$c" = 403 ] || fail "stormfw may rewrite a policy's spec: HTTP $c, want 403"
c=$(code "$fw" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "stormfw reads secrets: HTTP $c, want 403"
c=$(code "$fw" GET /api/v1/namespaces/kube-system/configmaps/coredns); [ "$c" = 403 ] || fail "stormfw reads a ConfigMap other than cilium-config: HTTP $c, want 403"
sar() { code "$admin" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"system:serviceaccount:kube-system:stormfw\",\"groups\":[\"system:serviceaccounts\"],\"resourceAttributes\":{$1}}}" > /dev/null; field status.allowed; }
[ "$(sar '"resource":"configmaps","namespace":"kube-system","name":"cilium-config","verb":"get"')" = true ] || fail "stormfw may not read cilium-config"
[ "$(sar '"group":"flowsdn.io","resource":"flowsdnclusterwidenetworkpolicies","verb":"create"')" = true ] || fail "stormfw may not create the flowsdn policy"
[ "$(sar '"resource":"nodes","verb":"get","name":"n1"')" = true ] || fail "stormfw may not get nodes"
echo "   and no more: a policy's spec, secrets and other ConfigMaps 403; cilium-config, nodes and the flowsdn kind by SAR"
echo "stormfw-rbac: PASS"
