#!/usr/bin/env bash
# A worker's storage tokens issued at the cluster, against a real rustkube (#838,
# stormcluster#99, stormblock#557 option A).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/worker-tokens-rbac.sh
#
# stormcluster asks the cluster's apiserver for the tokens of kube-system's
# stormblock, stormcluster, stormdrive and stormstorage ServiceAccounts and writes
# them into the worker's tier-0. Reading the manifest shows nothing about whether
# rustkube matches `serviceaccounts/token` with resourceNames, so the shipped
# objects go into a real one: stormcluster's identity gets those four and nothing
# else, and what it gets is what the engine then accepts: stormblock's issued token
# reviews stormdrive's and stormstorage's issued tokens, and both are storage-admin.
# Also stormcluster's other grants: DaemonSets for a join's pod-network check (#840),
# claims, PVs and node room for a drain's claim moves (#841).
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/wtok.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: worker-tokens-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null
openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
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
for _ in $(seq 360); do curl -sf --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" "$A/readyz" > /dev/null && break; sleep 1; done
curl -sf --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" "$A/readyz" > /dev/null || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# Status code of a call as <token>; the body in $W/body.
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; v=json.load(open(sys.argv[1])); [v:=v[k] for k in sys.argv[2].split('.')]; print(v if not isinstance(v,bool) else str(v).lower())" "$W/body" "$1"; }

# The shipped objects: stormcluster's (87), the storage identities (88) and
# storage-admin (47); plus a namespace `other` holding a ServiceAccount of the
# same name as one of the four.
python3 - "$W" << 'PY' || fail "cannot read the manifests"
import json, sys, yaml
W = sys.argv[1]
objs = [{"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "kube-system"}},
        {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "other"}},
        {"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "default"}},
        {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": "stormdrive", "namespace": "other"}},
        {"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": "default", "namespace": "kube-system"}}]
for f in ("deploy/manifests/87-stormcluster.yaml", "deploy/manifests/88-storage-identities.yaml", "deploy/manifests/98-vmimages.yaml"):
    objs += [o for o in yaml.safe_load_all(open(f)) if o]
objs += [o for o in yaml.safe_load_all(open("deploy/manifests/47-storage-rbac.yaml"))
         if o and o["kind"] == "ClusterRole" and o["metadata"]["name"] in ("storage-admin", "storage-user")]
assert any(o["kind"] == "Role" and o["metadata"]["name"] == "stormcos:stormcluster-tokens" for o in objs), "no tokens Role in 87"
path = lambda o: {
    "Namespace": "/api/v1/namespaces",
    "ServiceAccount": f"/api/v1/namespaces/{o['metadata'].get('namespace')}/serviceaccounts",
    "Role": f"/apis/rbac.authorization.k8s.io/v1/namespaces/{o['metadata'].get('namespace')}/roles",
    "RoleBinding": f"/apis/rbac.authorization.k8s.io/v1/namespaces/{o['metadata'].get('namespace')}/rolebindings",
    "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
    "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}[o["kind"]]
for i, o in enumerate(objs):
    json.dump(o, open(f"{W}/o{i}.json", "w"))
    print(i, path(o), file=open(f"{W}/paths", "a"))
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json")
    case "$c" in 201) ;; 409) [[ "$p" == /api/v1/namespaces ]] || fail "applying $p: 409: $(cat "$W/body")" ;;
        *) fail "applying $p: HTTP $c: $(cat "$W/body")" ;; esac
done < "$W/paths"

tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":604800}}'
KS=/api/v1/namespaces/kube-system/serviceaccounts
# stormcluster's own token, as the node's mint gives it (the admin asks here).
# rustkube answers a TokenRequest 200 (upstream 201); either is a token. A
# failure says the status only: the body is a token.
ok() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
c=$(code "$admin" POST "$KS/stormcluster/token" -d "$tr"); ok "$c" || fail "no token for stormcluster itself: HTTP $c"
sc=$(field status.token)

# What stormcluster issues for a worker: the six, each its own subject (vmimages: #241;
# vm-migration: #1047, the kubelet's live-migration credential).
for sa in stormblock stormcluster stormdrive stormstorage vmimages vm-migration; do
    c=$(code "$sc" POST "$KS/$sa/token" -d "$tr")
    ok "$c" || fail "stormcluster may not issue $sa's token: HTTP $c: $(cat "$W/body")"
    field status.token > "$W/$sa.token"
done
echo "   stormcluster issues kube-system's stormblock, stormcluster, stormdrive, stormstorage, vmimages and vm-migration tokens (7-day life)"

# And nothing else: another kube-system ServiceAccount, the same name elsewhere.
c=$(code "$sc" POST "$KS/default/token" -d "$tr"); [ "$c" = 403 ] || fail "kube-system/default's token: HTTP $c, want 403"
c=$(code "$sc" POST /api/v1/namespaces/other/serviceaccounts/stormdrive/token -d "$tr"); [ "$c" = 403 ] || fail "other/stormdrive's token: HTTP $c, want 403"
c=$(code "$sc" GET "$KS/stormdrive"); [ "$c" = 403 ] || fail "reading a ServiceAccount: HTTP $c, want 403"
echo "   and no other: kube-system/default 403, other/stormdrive 403"

# The engine's checks with what was issued: stormblock's token reviews the
# others and asks whether they are storage-admin (stormblock#274).
sb=$(cat "$W/stormblock.token")
for sa in stormdrive stormstorage stormcluster; do
    t=$(cat "$W/$sa.token")
    c=$(code "$sb" POST /apis/authentication.k8s.io/v1/tokenreviews -d "{\"apiVersion\":\"authentication.k8s.io/v1\",\"kind\":\"TokenReview\",\"spec\":{\"token\":\"$t\"}}")
    [ "$c" = 201 ] || [ "$c" = 200 ] || fail "the engine's TokenReview of $sa: HTTP $c"
    [ "$(field status.authenticated)" = true ] || fail "$sa's issued token does not authenticate"
    [ "$(field status.user.username)" = "system:serviceaccount:kube-system:$sa" ] || fail "$sa's token is someone else"
    c=$(code "$sb" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"system:serviceaccount:kube-system:$sa\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:kube-system\"],\"resourceAttributes\":{\"group\":\"storage.storm.io\",\"resource\":\"slabs\",\"verb\":\"destroy\"}}}")
    [ "$c" = 201 ] || [ "$c" = 200 ] || fail "the engine's SAR for $sa: HTTP $c: $(cat "$W/body")"
    [ "$(field status.allowed)" = true ] || fail "$sa is not storage-admin: $(cat "$W/body")"
done
echo "   the engine's checks with the issued tokens: stormblock reviews stormdrive, stormstorage, stormcluster; each is storage-admin"
# vmimages' issued token, as another node's engine sees a cross-node placement
# (#241, vmcloud-image-operator#47, stormblock#382): reviewed as itself, allowed
# the ordinary verbs (a clone is `update`), refused every destructive one.
t=$(cat "$W/vmimages.token")
c=$(code "$sb" POST /apis/authentication.k8s.io/v1/tokenreviews -d "{\"apiVersion\":\"authentication.k8s.io/v1\",\"kind\":\"TokenReview\",\"spec\":{\"token\":\"$t\"}}")
{ [ "$c" = 201 ] || [ "$c" = 200 ]; } && [ "$(field status.authenticated)" = true ] \
    && [ "$(field status.user.username)" = system:serviceaccount:kube-system:vmimages ] || fail "vmimages' issued token is not reviewed as vmimages: HTTP $c"
vsar() { code "$sb" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"system:serviceaccount:kube-system:vmimages\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:kube-system\"],\"resourceAttributes\":{\"group\":\"storage.storm.io\",\"resource\":\"volumes\",\"verb\":\"$1\"}}}" > /dev/null; field status.allowed; }
for v in get list create update delete; do [ "$(vsar $v)" = true ] || fail "vmimages may not $v volumes on another node's engine"; done
[ "$(vsar destroy)" != true ] || fail "vmimages reaches the engine's destructive verbs"
echo "   another node's engine with vmimages' issued token: reviewed as vmimages, storage-user (get/list/create/update/delete), destroy refused"
# stormcluster's other grants, by SubjectAccessReview: allowed <group> <resource> <verb>.
allowed() { code "$admin" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"system:serviceaccount:kube-system:stormcluster\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:kube-system\"],\"resourceAttributes\":{\"group\":\"$1\",\"resource\":\"$2\",\"namespace\":\"default\",\"verb\":\"$3\"}}}" > /dev/null; field status.allowed; }
want() { local g="$1" r="$2" yes="$3" no="$4" v
    for v in $yes; do [ "$(allowed "$g" "$r" "$v")" = true ] || fail "stormcluster may not $v ${g:-core}/$r: $(cat "$W/body")"; done
    for v in $no; do [ "$(allowed "$g" "$r" "$v")" = false ] || fail "stormcluster may $v ${g:-core}/$r"; done; }
# A join's pod-network check reads DaemonSets (stormcluster#103, #840).
want apps daemonsets "get list" "create update patch delete"
c=$(code "$sc" GET /apis/apps/v1/namespaces/kube-system/daemonsets); [ "$c" = 200 ] || fail "stormcluster's own list of DaemonSets: HTTP $c: $(cat "$W/body")"
echo "   DaemonSets: stormcluster may get and list them (its own list 200), not create, update, patch or delete (#840)"
# A drain's claim moves (stormcluster#104, #841): annotate a claim, read PVs and
# each node's room; nothing more.
want "" persistentvolumeclaims "get list patch" "create update delete"
want "" persistentvolumes "get list" "create update patch delete"
want storage.k8s.io csistoragecapacities "get list" "create update patch delete"
for p in /api/v1/persistentvolumes /api/v1/persistentvolumeclaims /apis/storage.k8s.io/v1/csistoragecapacities; do
    c=$(code "$sc" GET "$p"); [ "$c" = 200 ] || fail "stormcluster's own list of $p: HTTP $c: $(cat "$W/body")"
done
c=$(code "$admin" POST /api/v1/namespaces/default/persistentvolumeclaims -d '{"apiVersion":"v1","kind":"PersistentVolumeClaim","metadata":{"name":"c1"},"spec":{"accessModes":["ReadWriteOnce"],"resources":{"requests":{"storage":"1Mi"}}}}')
[ "$c" = 201 ] || fail "making a claim: HTTP $c: $(cat "$W/body")"
c=$(curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $sc" -H 'Content-Type: application/merge-patch+json' -X PATCH \
    -d '{"metadata":{"annotations":{"storm.io/move-to":"node2"}}}' "$A/api/v1/namespaces/default/persistentvolumeclaims/c1")
[ "$c" = 200 ] || fail "stormcluster annotating a claim: HTTP $c: $(cat "$W/body")"
python3 -I -c "import json,sys; assert json.load(open(sys.argv[1]))['metadata']['annotations']['storm.io/move-to'] == 'node2'" "$W/body" \
    || fail "the annotation did not stick: $(cat "$W/body")"
c=$(code "$sc" DELETE /api/v1/namespaces/default/persistentvolumeclaims/c1); [ "$c" = 403 ] || fail "stormcluster deleting a claim: HTTP $c, want 403"
echo "   claim moves: PVC get/list/patch (storm.io/move-to set on a real claim), PV and CSIStorageCapacity get/list; no other writes (#841)"
echo "worker-tokens-rbac: PASS"
