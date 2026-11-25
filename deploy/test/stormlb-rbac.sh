#!/usr/bin/env bash
# stormlb's identity (#395), on a real rustkube: 85-stormlb.yaml applied, a
# token for storm-lb/stormlb, and exactly the router's rights: list HTTPRoutes,
# ReferenceGrants, Services, Endpoints, EndpointSlices; patch HTTPRoutes'
# status. Nothing more (no get, watch or writes elsewhere, no Secrets).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormlb-rbac.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sfwlb.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormlb-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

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
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$root" || fail "cannot make the projects (#1240)"


python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$root" || fail "cannot make the projects (#1240)"
python3 -I - "$W" deploy/manifests/85-stormlb.yaml << 'SPLIT' || fail "cannot split the manifest"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "ServiceAccount": return f"/api/v1/namespaces/{ns}/serviceaccounts"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    raise SystemExit(f"unexpected kind {k}")
docs = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
assert [d["kind"] for d in docs] == ["ServiceAccount", "ClusterRole", "ClusterRoleBinding"], [d["kind"] for d in docs]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
SPLIT
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$root" POST /api/v1/namespaces/storm-lb/serviceaccounts/stormlb/token -d "$tr"); ok2 "$c" || fail "no token for storm-lb/stormlb: HTTP $c"
lb=$(field status.token)
user=system:serviceaccount:storm-lb:stormlb
sar() { code "$root" POST /apis/authorization.k8s.io/v1/subjectaccessreviews \
    -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"$user\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:storm-lb\"],\"resourceAttributes\":{\"group\":\"$1\",\"resource\":\"$2\",\"verb\":\"$3\"${4:-}}}}" > /dev/null
    field status.allowed; }
for _ in $(seq 30); do [ "$(sar gateway.networking.k8s.io httproutes list)" = true ] && break; sleep 1; done
for want in "gateway.networking.k8s.io httproutes list" "gateway.networking.k8s.io referencegrants list" \
            "'' services list" "'' endpoints list" "discovery.k8s.io endpointslices list"; do
    set -- $want; g=$1; [ "$g" = "''" ] && g=""
    [ "$(sar "$g" "$2" "$3")" = true ] || fail "stormlb may not $3 $2: $(cat "$W/body")"
done
[ "$(sar gateway.networking.k8s.io httproutes patch ',"subresource":"status"')" = true ] || fail "stormlb may not patch httproutes/status: $(cat "$W/body")"
[ "$(sar route.openshift.io routes list)" = true ] || fail "stormlb may not list OpenShift Routes (stormlb#48, #1491): $(cat "$W/body")"
[ "$(sar route.openshift.io routes patch ',"subresource":"status"')" = true ] || fail "stormlb may not patch routes/status (stormlb#48, #1491): $(cat "$W/body")"
for no in "gateway.networking.k8s.io httproutes patch" "gateway.networking.k8s.io httproutes delete" "gateway.networking.k8s.io httproutes watch" \
          "route.openshift.io routes patch" "route.openshift.io routes delete" "route.openshift.io routes create" \
          "'' services create" "'' secrets list" "'' configmaps list" "'' pods list"; do
    set -- $no; g=$1; [ "$g" = "''" ] && g=""
    [ "$(sar "$g" "$2" "$3")" != true ] || fail "stormlb may $3 $2 (it should not)"
done
c=$(code "$lb" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "stormlb's token reads kube-system's Secrets: HTTP $c"
echo "   storm-lb/stormlb: list httproutes/routes/referencegrants/services/endpoints/endpointslices, patch httproutes/status and routes/status; nothing else, no Secrets (#395, #1491)"
echo "stormlb-rbac: PASS"
