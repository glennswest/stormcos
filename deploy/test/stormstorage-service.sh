#!/usr/bin/env bash
# The Service stormstorage's leader publishes to, against a real rustkube (#354).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormstorage-service.sh
#
# stormstorage's own tests met a mock apiserver for this. Here the shipped
# manifest goes into a real one, and stormstorage's identity does what the leader
# does: creates, reads and updates the Endpoints. It may not write them anywhere
# else, or touch the Service, and the applied Service has no selector.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/ssvc.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormstorage-service: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
ss=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
{ printf '%s,admin,admin,"system:masters"\n' "$admin"
  printf '%s,system:serviceaccount:kube-system:stormstorage,stormstorage,"system:serviceaccounts"\n' "$ss"; } > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32479 \
    --advertise-client-urls http://127.0.0.1:32479 --listen-peer-urls http://127.0.0.1:32480 \
    --listen-metrics-url 127.0.0.1:32481 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32479) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36543 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32479 \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36543
for _ in $(seq 360); do curl -sf --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" "$A/readyz" > /dev/null && break; sleep 1; done
curl -sf --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" "$A/readyz" > /dev/null || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# Status code of a call as <token>.
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }

python3 - deploy/manifests/88-stormstorage-service.yaml "$W" << 'PY' || fail "cannot split the manifest"
import json, sys, yaml
for i, o in enumerate(yaml.safe_load_all(open(sys.argv[1]))):
    json.dump(o, open(f"{sys.argv[2]}/o{i}.json", "w"))
    k, md = o["kind"], o["metadata"]
    ns = md.get("namespace")
    path = {"Namespace": "/api/v1/namespaces", "Service": f"/api/v1/namespaces/{ns}/services",
            "Role": f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/roles",
            "RoleBinding": f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/rolebindings",
            "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
            "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}[k]
    print(i, path, file=open(f"{sys.argv[2]}/paths", "a"))
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json")
    [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

N=/api/v1/namespaces/stormblock-system
[ "$(code "$admin" GET "$N/services/stormstorage")" = 200 ] || fail "no Service"
python3 -I -c "
import json,sys
s=json.load(open('$W/body'))['spec']
assert not s.get('selector'), s
assert [p.get('name') for p in s['ports']] in ([None],['']) and s['ports'][0]['port']==9093, s
assert s.get('clusterIP') not in (None,''), s
" || fail "the Service is not selectorless with one unnamed 9093: $(cat "$W/body")"
echo "   Service: no selector, one unnamed port 9093, a ClusterIP"

ep='{"apiVersion":"v1","kind":"Endpoints","metadata":{"name":"stormstorage","namespace":"stormblock-system","annotations":{"stormstorage.storm.io/leader":"a"}},"subsets":[{"addresses":[{"ip":"192.0.2.10"}],"ports":[{"port":9093}]}]}'
[ "$(code "$ss" GET "$N/endpoints/stormstorage")" = 404 ] || fail "stormstorage cannot read the absent Endpoints: $(cat "$W/body")"
c=$(code "$ss" POST "$N/endpoints" -d "$ep"); [ "$c" = 201 ] || fail "the leader cannot create the Endpoints: HTTP $c: $(cat "$W/body")"
[ "$(code "$ss" GET "$N/endpoints/stormstorage")" = 200 ] || fail "the leader cannot read them"
rv=$(python3 -I -c "import json; print(json.load(open('$W/body'))['metadata']['resourceVersion'])")
up=$(python3 -I -c "
import json,sys
e=json.loads(sys.argv[1]); e['metadata']['resourceVersion']='$rv'; e['subsets'][0]['addresses'][0]['ip']='192.0.2.11'; print(json.dumps(e))" "$ep")
c=$(code "$ss" PUT "$N/endpoints/stormstorage" -d "$up"); [ "$c" = 200 ] || fail "a new leader cannot update them: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$N/endpoints/stormstorage" > /dev/null; grep -q '192.0.2.11' "$W/body" || fail "the update did not stick: $(cat "$W/body")"
echo "   Endpoints: the leader's identity creates, reads and updates them"

c=$(code "$ss" POST /api/v1/namespaces/default/endpoints -d "${ep/stormblock-system/default}"); [ "$c" = 403 ] || fail "Endpoints in another namespace: HTTP $c, want 403"
c=$(code "$ss" DELETE "$N/services/stormstorage"); [ "$c" = 403 ] || fail "the Service itself: HTTP $c, want 403"
c=$(code "$ss" DELETE "$N/endpoints/stormstorage"); [ "$c" = 403 ] || fail "deleting the Endpoints: HTTP $c, want 403"
c=$(code "$ss" GET /apis/cluster.storm.io/v1alpha1/clustermembers); [ "$c" != 403 ] || fail "ClusterMembers refused: $(cat "$W/body")"
echo "   stormstorage: nothing else (other namespaces, the Service, delete: 403); ClusterMembers not refused (HTTP $c, no CRD here)"
echo "stormstorage-service: PASS"
