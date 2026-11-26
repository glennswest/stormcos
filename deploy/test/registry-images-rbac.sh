#!/usr/bin/env bash
# The registry's Image CRD and its identity against a real rustkube (#1043,
# stormblock-registry#187).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/registry-images-rbac.sh
#
# Applies the shipped 95-registry-image-crd.yaml and 95-registry.yaml (with the
# engine's admin verbs, #905), mints
# storm-registry/registry's token as stormcert-sa-registry does on the node, and
# does what the registry's Image controller does (stormblock-registry
# src/imageobj.rs): creates an Image for a push in a project, lists and reads
# it, and writes its node's entry through /status. The Image reads back whole,
# with its printer columns. The registry may not delete an Image, read
# another namespace's Secrets or bind a role.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/regimg.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: registry-images-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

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
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'):
    o=(o[int(k)] if isinstance(o,list) and k.isdigit() and int(k)<len(o) else {}) if isinstance(o,list) else (o.get(k,{}) if isinstance(o,dict) else {})
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$root" || fail "cannot make the projects (#1240)"

# The shipped manifests, the CRD first, as manifests.d orders them.
python3 - "$W" deploy/manifests/95-registry-image-crd.yaml deploy/manifests/95-registry.yaml << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "CustomResourceDefinition": return "/apis/apiextensions.k8s.io/v1/customresourcedefinitions"
    if k == "ServiceAccount": return f"/api/v1/namespaces/{ns}/serviceaccounts"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    raise SystemExit(f"unexpected kind {k}")
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
PY
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
echo "   applied 95-registry-image-crd, 95-registry ($(wc -l < "$W/paths") objects)"
for _ in $(seq 60); do [ "$(code "$root" GET /apis/registry.storm.io/v1/images)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /apis/registry.storm.io/v1/images)" = 200 ] || fail "registry.storm.io/v1 images is not served: $(cat "$W/body")"
[ "$(field kind)" = ImageList ] || fail "listing images gives kind $(field kind), not ImageList"

# The registry's token, as stormcert-sa-registry mints it on the node.
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$root" POST /api/v1/namespaces/storm-registry/serviceaccounts/registry/token -d "$tr")
ok2 "$c" || fail "no token for storm-registry/registry: HTTP $c"
reg=$(field status.token)
c=$(code "$root" POST /api/v1/namespaces -d '{"apiVersion":"v1","kind":"Namespace","metadata":{"name":"proj"}}')
ok2 "$c" || fail "making the project: HTTP $c"

# A push to node-a's registry, as the controller writes it (#187).
D=sha256:$(printf x | sha256sum | cut -d' ' -f1)
img='{"apiVersion":"registry.storm.io/v1","kind":"Image","metadata":{"name":"web-1-0","namespace":"proj"},
 "spec":{"source":{"pushed":{"repository":"proj/web","reference":"1.0","digest":"'$D'","node":"node-a"}}}}'
for _ in $(seq 30); do c=$(code "$reg" POST /apis/registry.storm.io/v1/namespaces/proj/images -d "$img"); [ "$c" = 403 ] || break; sleep 1; done
ok2 "$c" || fail "the registry cannot create an Image: HTTP $c: $(cat "$W/body")"
c=$(code "$reg" GET /apis/registry.storm.io/v1/images); [ "$c" = 200 ] || fail "the registry cannot list Images in every project: HTTP $c"
c=$(code "$reg" GET /apis/registry.storm.io/v1/namespaces/proj/images/web-1-0); [ "$c" = 200 ] || fail "the registry cannot read its Image: HTTP $c"
[ "$(field spec.source.pushed.digest)" = "$D" ] || fail "the Image's spec did not read back whole: $(cat "$W/body")"
python3 -I - "$W/body" "$D" > "$W/status.json" << 'PY'
import json, sys
o = json.load(open(sys.argv[1]))
o["status"] = {"source": "pushed", "digest": sys.argv[2], "repository": "proj/web", "placement": "where it landed",
               "nodeNames": "node-a", "nodes": [{"node": "node-a", "state": "Ready", "golden": "img-x", "digest": sys.argv[2],
               "allocatedBytes": 1048576, "virtualBytes": 4194304}], "newField": "kept"}
print(json.dumps(o))
PY
c=$(code "$reg" PUT /apis/registry.storm.io/v1/namespaces/proj/images/web-1-0/status --data-binary "@$W/status.json")
ok2 "$c" || fail "the registry cannot write the Image's status: HTTP $c: $(cat "$W/body")"
code "$root" GET /apis/registry.storm.io/v1/namespaces/proj/images/web-1-0 > /dev/null
[ "$(field status.nodes.0.state)" = Ready ] && [ "$(field status.nodes.0.allocatedBytes)" = 1048576 ] \
    || fail "status.nodes did not read back: $(cat "$W/body")"
[ "$(field status.newField)" = kept ] || fail "status drops a field the CRD does not name (x-kubernetes-preserve-unknown-fields)"
echo "   storm-registry/registry: created an Image for a push, listed every project's, wrote its node's status entry; it reads back whole"

# The printer columns, as `sc get images` asks for them.
c=$(code "$root" GET /apis/registry.storm.io/v1/namespaces/proj/images -H 'Accept: application/json;as=Table;v=v1;g=meta.k8s.io')
[ "$c" = 200 ] || fail "no Table for images: HTTP $c"
python3 -I - "$W/body" << 'PY' || fail "the Table's columns are not the CRD's printer columns: $(cat "$W/body")"
import json, sys
t = json.load(open(sys.argv[1]))
names = [c["name"] for c in t["columnDefinitions"]]
assert names[:1] == ["Name"] and {"Source", "Digest", "Placement", "Nodes", "Age"} <= set(names), names
row = dict(zip(names, t["rows"][0]["cells"]))
assert row["Source"] == "pushed" and row["Nodes"] == "node-a", row
PY
echo "   printer columns: Name, Source, Digest, Placement, Nodes, Age (Source pushed, Nodes node-a)"

# What it may not do.
c=$(code "$reg" DELETE /apis/registry.storm.io/v1/namespaces/proj/images/web-1-0); [ "$c" = 403 ] || fail "the registry may delete an Image: HTTP $c"
c=$(code "$reg" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "the registry may read kube-system's Secrets: HTTP $c"
bind='{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"x"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"cluster-admin"},"subjects":[{"kind":"ServiceAccount","name":"registry","namespace":"kube-system"}]}'
c=$(code "$reg" POST /apis/rbac.authorization.k8s.io/v1/clusterrolebindings -d "$bind"); [ "$c" = 403 ] || fail "the registry may bind cluster-admin: HTTP $c"
echo "   it may not delete an Image, read kube-system's Secrets or bind a role"
# A cluster user's token (#1627, stormblock-registry#188): the registry checks it
# with a TokenReview, then the request's right with a SubjectAccessReview,
# both with its own token (system:auth-delegator).
code "$root" POST /api/v1/namespaces/default/serviceaccounts -d '{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"dev"}}' > /dev/null
c=$(code "$root" POST /api/v1/namespaces/default/serviceaccounts/dev/token -d "$tr"); case "$c" in 200|201) ;; *) fail "no token for default/dev: HTTP $c" ;; esac
dev=$(field status.token)
for _ in $(seq 30); do
    c=$(code "$reg" POST /apis/authentication.k8s.io/v1/tokenreviews -d "{\"apiVersion\":\"authentication.k8s.io/v1\",\"kind\":\"TokenReview\",\"spec\":{\"token\":\"$dev\"}}")
    [ "$c" = 403 ] || break; sleep 1
done
case "$c" in 200|201) ;; *) fail "the registry cannot review a cluster user's token: HTTP $c: $(cat "$W/body")" ;; esac
[ "$(field status.authenticated)" = true ] && [ "$(field status.user.username)" = system:serviceaccount:default:dev ] \
    || fail "the TokenReview did not name default/dev: $(cat "$W/body")"
sar='{"apiVersion":"authorization.k8s.io/v1","kind":"SubjectAccessReview","spec":{"user":"system:serviceaccount:default:dev","resourceAttributes":{"group":"image.openshift.io","resource":"imagestreams","subresource":"layers","verb":"get","namespace":"proj"}}}'
c=$(code "$reg" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "$sar")
case "$c" in 200|201) ;; *) fail "the registry cannot ask a SubjectAccessReview: HTTP $c: $(cat "$W/body")" ;; esac
echo "   a cluster user's token: the registry's TokenReview names default/dev, and its SubjectAccessReview is answered (#1627)"

# The engine's admin verbs (#905): the engine reviews a destructive call as
# `destroy` on the resource its path names (`create` on goldens for a golden from
# a disk). The registry may make its own, and none of storage-admin's others.
ssar() { code "$reg" POST /apis/authorization.k8s.io/v1/selfsubjectaccessreviews \
    -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SelfSubjectAccessReview\",\"spec\":{\"resourceAttributes\":{\"group\":\"storage.storm.io\",\"resource\":\"$1\",\"verb\":\"$2\"}}}" > /dev/null
    field status.allowed; }
for rv in fstemplates:destroy volumes:destroy images:destroy pallets:destroy goldens:destroy goldens:create volumes:delete exports:delete; do
    [ "$(ssar "${rv%:*}" "${rv#*:}")" = true ] || fail "the registry may not ${rv#*:} ${rv%:*} on the engine (#905): $(cat "$W/body")"
done
for rv in drives:destroy slabs:destroy arrays:destroy forge:destroy synonyms:destroy drives:delete slabs:delete arrays:delete; do
    [ "$(ssar "${rv%:*}" "${rv#*:}")" != true ] || fail "the registry may ${rv#*:} ${rv%:*}: more than its own engine verbs (#905)"
done
echo "   the engine's admin verbs: destroy fstemplates/volumes/images/pallets/goldens, create goldens, delete volumes and exports (#1643, #1644); not drives, slabs, arrays, forge, synonyms (#905)"

# rustkube's system:registry, the second binding (#325); said, not required.
if [ "$(code "$root" GET /apis/rbac.authorization.k8s.io/v1/clusterroles/system:registry)" = 200 ]; then
    echo "   system:registry is served by this rustkube; storm-registry/registry is bound to it"
else
    echo "   system:registry is not served by this rustkube (rustkube#325); its binding waits for it"
fi
echo "registry-images-rbac: PASS"
