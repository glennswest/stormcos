#!/usr/bin/env bash
# The aggregated APIs' wiring (#1637, #1557), on a real rustkube:
# 95-apiservice-cabundle.yaml, 96-registry-openshift-images.yaml and
# 99-stormupdate-api.yaml applied as shipped.
#   - the Service storm-registry/registry (no selector, https 5100, Local) and
#     the APIService v1.image.openshift.io naming it, EnsureExists; both
#     registry ServiceAccounts may keep EndpointSlices in storm-registry and
#     get a Node (its address), and nothing wider (#1557);
#   - the Service storm-update/stormupdate (no selector, https 443 -> 9087,
#     internalTrafficPolicy Local) and the APIService v1alpha1.update.storm.io
#     naming it, stored as given and EnsureExists;
#   - the caBundle injector (storm-cert/stormcert-cabundle) may get and
#     merge-patch exactly the two aggregated APIServices, with its own token,
#     and no other APIService, nor list or create one;
#   - stormupdate's identity may create SubjectAccessReviews and get, create
#     and update Endpoints in storm-update, and not elsewhere.
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/aggregated-apis.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/aggapi.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: aggregated-apis: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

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
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H "Content-Type: ${CT:-application/json}" -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=(o[int(k)] if isinstance(o,list) else o.get(k,{})) if isinstance(o,(dict,list)) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$root" || fail "cannot make the projects (#1240)"

python3 -I - "$W" deploy/manifests/95-apiservice-cabundle.yaml deploy/manifests/96-registry-openshift-images.yaml deploy/manifests/99-stormupdate-api.yaml << 'SPLIT' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "ServiceAccount": return f"/api/v1/namespaces/{ns}/serviceaccounts"
    if k == "Service": return f"/api/v1/namespaces/{ns}/services"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    if k in ("Role", "RoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/{k.lower()}s"
    if k == "APIService": return "/apis/apiregistration.k8s.io/v1/apiservices"
    raise SystemExit(f"unexpected kind {k}")
i = 0
with open(f"{w}/paths", "w") as out:
    for f in sys.argv[2:]:
        for d in yaml.safe_load_all(open(f)):
            if not d: continue
            json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out); i += 1
SPLIT
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

# What was stored.
c=$(code "$root" GET /api/v1/namespaces/storm-update/services/stormupdate); ok2 "$c" || fail "no Service storm-update/stormupdate: HTTP $c"
[ "$(field spec.ports.0.port)" = 443 ] && [ "$(field spec.ports.0.targetPort)" = 9087 ] && [ "$(field spec.ports.0.name)" = https ] \
    || fail "storm-update/stormupdate's port is not https 443 -> 9087: $(cat "$W/body")"
[ "$(field spec.selector)" = "{}" ] || fail "storm-update/stormupdate has a selector; stormupdate writes its Endpoints: $(cat "$W/body")"
[ "$(field spec.internalTrafficPolicy)" = Local ] || fail "storm-update/stormupdate is not internalTrafficPolicy Local"
[ -n "$(field spec.clusterIP)" ] && [ "$(field spec.clusterIP)" != "{}" ] || fail "storm-update/stormupdate has no ClusterIP, which the aggregator dials"
c=$(code "$root" GET /apis/apiregistration.k8s.io/v1/apiservices/v1alpha1.update.storm.io); ok2 "$c" || fail "no APIService v1alpha1.update.storm.io: HTTP $c"
[ "$(field spec.group)/$(field spec.version)" = update.storm.io/v1alpha1 ] || fail "the APIService is not update.storm.io/v1alpha1"
[ "$(field spec.service.namespace)/$(field spec.service.name):$(field spec.service.port)" = storm-update/stormupdate:443 ] \
    || fail "the APIService does not name storm-update/stormupdate:443: $(cat "$W/body")"
python3 -I -c "import json,sys; d=json.load(open('$W/body')); assert d['metadata']['labels']['addonmanager.kubernetes.io/mode']=='EnsureExists', d['metadata']" \
    || fail "the APIService is not EnsureExists: a re-apply would wipe its caBundle"
c=$(code "$root" GET /api/v1/namespaces/storm-registry/services/registry); ok2 "$c" || fail "no Service storm-registry/registry: HTTP $c"
[ "$(field spec.ports.0.port)" = 5100 ] && [ "$(field spec.ports.0.name)" = https ] || fail "storm-registry/registry's port is not https 5100: $(cat "$W/body")"
[ "$(field spec.selector)" = "{}" ] && [ "$(field spec.internalTrafficPolicy)" = Local ] || fail "storm-registry/registry: a selector, or not Local: $(cat "$W/body")"
[ -n "$(field spec.clusterIP)" ] && [ "$(field spec.clusterIP)" != "{}" ] || fail "storm-registry/registry has no ClusterIP"
c=$(code "$root" GET /apis/apiregistration.k8s.io/v1/apiservices/v1.image.openshift.io); ok2 "$c" || fail "no APIService v1.image.openshift.io: HTTP $c"
[ "$(field spec.group)/$(field spec.version)" = image.openshift.io/v1 ] || fail "the APIService is not image.openshift.io/v1"
[ "$(field spec.service.namespace)/$(field spec.service.name):$(field spec.service.port)" = storm-registry/registry:5100 ] \
    || fail "v1.image.openshift.io does not name storm-registry/registry:5100: $(cat "$W/body")"
python3 -I -c "import json; d=json.load(open('$W/body')); assert d['metadata']['labels']['addonmanager.kubernetes.io/mode']=='EnsureExists', d['metadata']" \
    || fail "v1.image.openshift.io is not EnsureExists: a re-apply would wipe its caBundle"
echo "   storm-registry/registry: no selector, https 5100, Local, a ClusterIP; v1.image.openshift.io names it (EnsureExists)"
echo "   storm-update/stormupdate: no selector, https 443 -> 9087, Local, a ClusterIP; v1alpha1.update.storm.io names it (EnsureExists)"

# The injector's own token, and what it may do.
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$root" POST /api/v1/namespaces/storm-cert/serviceaccounts/stormcert-cabundle/token -d "$tr"); ok2 "$c" || fail "no token for storm-cert/stormcert-cabundle: HTTP $c"
inj=$(field status.token)
sar() { code "$root" POST /apis/authorization.k8s.io/v1/subjectaccessreviews \
    -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"$1\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:$2\"],\"resourceAttributes\":{$3}}}" > /dev/null
    field status.allowed; }
iu=system:serviceaccount:storm-cert:stormcert-cabundle
for _ in $(seq 30); do [ "$(sar $iu storm-cert '"group":"apiregistration.k8s.io","resource":"apiservices","verb":"patch","name":"v1alpha1.update.storm.io"')" = true ] && break; sleep 1; done
for n in v1alpha1.update.storm.io v1.image.openshift.io; do for v in get patch; do
    [ "$(sar $iu storm-cert "\"group\":\"apiregistration.k8s.io\",\"resource\":\"apiservices\",\"verb\":\"$v\",\"name\":\"$n\"")" = true ] \
        || fail "the injector may not $v apiservice $n"
done; done
for no in '"verb":"patch","name":"v1beta1.metrics.k8s.io"' '"verb":"list"' '"verb":"create"' '"verb":"delete","name":"v1alpha1.update.storm.io"' '"verb":"update","name":"v1alpha1.update.storm.io"'; do
    [ "$(sar $iu storm-cert "\"group\":\"apiregistration.k8s.io\",\"resource\":\"apiservices\",$no")" != true ] || fail "the injector may ($no): it should not"
done
# The injector's real write: a merge patch of spec.caBundle only, with its token.
cab=$(base64 -w0 < "$W/ca.crt")
c=$(CT=application/merge-patch+json code "$inj" PATCH /apis/apiregistration.k8s.io/v1/apiservices/v1alpha1.update.storm.io -d "{\"spec\":{\"caBundle\":\"$cab\"}}")
ok2 "$c" || fail "the injector's caBundle merge patch was refused: HTTP $c: $(cat "$W/body")"
c=$(code "$root" GET /apis/apiregistration.k8s.io/v1/apiservices/v1alpha1.update.storm.io)
[ "$(field spec.caBundle)" = "$cab" ] || fail "the caBundle was not stored"
[ "$(field spec.service.name)" = stormupdate ] || fail "the merge patch changed more than caBundle: $(cat "$W/body")"
c=$(CT=application/merge-patch+json code "$inj" PATCH /apis/apiregistration.k8s.io/v1/apiservices/v1.image.openshift.io -d "{\"spec\":{\"caBundle\":\"$cab\"}}")
ok2 "$c" || fail "the injector's caBundle merge patch of v1.image.openshift.io was refused: HTTP $c: $(cat "$W/body")"
c=$(code "$inj" GET /apis/apiregistration.k8s.io/v1/apiservices); [ "$c" = 403 ] || fail "the injector may list APIServices: HTTP $c"
echo "   storm-cert/stormcert-cabundle: get/patch v1alpha1.update.storm.io and v1.image.openshift.io only; its caBundle merge patch lands"

# stormupdate's aggregated rights.
for sa in storm-update; do   # its project alone since #1452
    su=system:serviceaccount:$sa:stormupdate
    [ "$(sar $su $sa '"group":"authorization.k8s.io","resource":"subjectaccessreviews","verb":"create"')" = true ] || fail "$sa/stormupdate may not create subjectaccessreviews"
    for v in get create update; do
        [ "$(sar $su $sa "\"namespace\":\"storm-update\",\"resource\":\"endpoints\",\"verb\":\"$v\"")" = true ] || fail "$sa/stormupdate may not $v endpoints in storm-update"
    done
    for no in '"namespace":"kube-system","resource":"endpoints","verb":"update"' '"namespace":"storm-update","resource":"endpoints","verb":"delete"' '"namespace":"storm-update","resource":"secrets","verb":"get"'; do
        [ "$(sar $su $sa "$no")" != true ] || fail "$sa/stormupdate may ($no) from these manifests: it should not"
    done
done
echo "   stormupdate: create subjectaccessreviews; get/create/update endpoints in storm-update only"
# The registry's EndpointSlice and its address (#1557, stormblock-registry#255).
for sa in storm-registry; do   # its project alone since #1452
    ru=system:serviceaccount:$sa:registry
    for v in get create update delete; do
        [ "$(sar $ru $sa "\"namespace\":\"storm-registry\",\"group\":\"discovery.k8s.io\",\"resource\":\"endpointslices\",\"verb\":\"$v\"")" = true ] \
            || fail "$sa/registry may not $v endpointslices in storm-registry"
    done
    [ "$(sar $ru $sa '"resource":"nodes","verb":"get","name":"stage-node"')" = true ] || fail "$sa/registry may not get its Node"
    for no in '"namespace":"kube-system","group":"discovery.k8s.io","resource":"endpointslices","verb":"create"' '"resource":"nodes","verb":"patch"' '"resource":"nodes","verb":"list"'; do
        [ "$(sar $ru $sa "$no")" != true ] || fail "$sa/registry may ($no) from these manifests: it should not"
    done
done
echo "   registry: get/create/update/delete endpointslices in storm-registry, get nodes; nothing wider"
# The kube-system names they had in release 1 hold none of it now (#1452).
[ "$(sar system:serviceaccount:kube-system:stormupdate kube-system '"group":"authorization.k8s.io","resource":"subjectaccessreviews","verb":"create"')" != true ] \
    || fail "kube-system/stormupdate may still create subjectaccessreviews: its twin is gone (#1452)"
[ "$(sar system:serviceaccount:kube-system:registry kube-system '"namespace":"storm-registry","group":"discovery.k8s.io","resource":"endpointslices","verb":"create"')" != true ] \
    || fail "kube-system/registry may still keep EndpointSlices: its twin is gone (#1452)"
echo "   kube-system/stormupdate and kube-system/registry: nothing (release 2, #1452)"
echo "aggregated-apis: PASS"
