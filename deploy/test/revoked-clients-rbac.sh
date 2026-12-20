#!/usr/bin/env bash
# The engine's revoked-client list (#1723, stormblock#773), on a real rustkube:
# 88-storage-identities.yaml and 99-stormcentral-forge.yaml applied.
#
#   - ServiceAccount stormblock (storm-block and kube-system): GET of the absent
#     ConfigMap is 404, not 403 (forge1 had 403, so every named client failed
#     closed); after it is made, 200. Not: another ConfigMap, list, update.
#   - stormcentral's forge identity (client certificate O=stormcentral:forge):
#     creates it, gets, updates and patches it. Not: delete, list, watch,
#     another ConfigMap's get or update, or a ConfigMap in another namespace.
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/revoked-clients-rbac.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/revoked.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: revoked-clients-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
# stormcentral's forge identity, as stormcert issues it (CN=stormcentral, O=stormcentral:forge).
openssl req -newkey rsa:2048 -nodes -keyout "$W/f.key" -out "$W/f.csr" -subj "/O=stormcentral:forge/CN=stormcentral" 2>/dev/null
printf 'extendedKeyUsage=clientAuth\n' > "$W/c.ext"
openssl x509 -req -in "$W/f.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/c.ext" -out "$W/f.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
root=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,root,root,"system:masters"\n' "$root" > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32779 \
    --advertise-client-urls http://127.0.0.1:32779 --listen-peer-urls http://127.0.0.1:32780 \
    --listen-metrics-url 127.0.0.1:32781 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32779) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36843 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32779 \
    --service-account-key-file "$W/sa.pub" --service-account-signing-key-file "$W/sa.key" \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36843
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
# As stormcentral: its client certificate, no bearer.
sc() { local m="$1" p="$2"; shift 2
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" --cert "$W/f.crt" --key "$W/f.key" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"

python3 -I - "$W" deploy/manifests/88-storage-identities.yaml deploy/manifests/99-stormcentral-forge.yaml << 'SPLIT' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d]
# Every namespace the manifests name (88's ServiceAccounts span the projects, #1240), and one more.
nss = sorted({d["metadata"]["namespace"] for d in docs if d["metadata"].get("namespace")} | {"storm-block", "other"})
objs = [{"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": n}} for n in nss] + docs
paths = {"Namespace": "/api/v1/namespaces", "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
         "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(objs):
        ns = d["metadata"].get("namespace")
        p = paths.get(d["kind"]) or {
            "ServiceAccount": f"/api/v1/namespaces/{ns}/serviceaccounts",
            "Role": f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/roles",
            "RoleBinding": f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/rolebindings"}[d["kind"]]
        json.dump(d, open(f"{w}/o{i}.json", "w"))
        print(i, p, file=out)
cm = lambda name, data: {"apiVersion": "v1", "kind": "ConfigMap", "metadata": {"name": name, "namespace": "storm-block"}, "data": data}
json.dump(cm("stormblock-revoked-clients", {"ab" * 32: "sc-cred-a"}), open(f"{w}/list.json", "w"))
json.dump(cm("other", {"k": "v"}), open(f"{w}/other.json", "w"))
SPLIT
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
declare -A tok
for ns in storm-block kube-system; do
    c=$(code "$root" POST "/api/v1/namespaces/$ns/serviceaccounts/stormblock/token" -d "$tr")
    ok2 "$c" || fail "no token for $ns/stormblock: HTTP $c: $(cat "$W/body")"
    tok[$ns]=$(python3 -I -c "import json; print(json.load(open('$W/body'))['status']['token'])")
done
CMS=/api/v1/namespaces/storm-block/configmaps
L=$CMS/stormblock-revoked-clients

# The engine, before the list exists: 404, which it reads as an empty list (RBAC may take a moment).
for ns in storm-block kube-system; do
    for _ in $(seq 30); do c=$(code "${tok[$ns]}" GET "$L"); [ "$c" = 404 ] && break; sleep 1; done
    [ "$c" = 404 ] || fail "$ns/stormblock GET of the absent list: HTTP $c (want 404; forge1's was 403): $(cat "$W/body")"
done
echo "   engine: the absent list reads 404 for storm-block/stormblock and kube-system/stormblock"

# stormcentral: makes it, reads, updates and patches it.
for _ in $(seq 30); do c=$(sc POST "$CMS" --data-binary "@$W/list.json"); ok2 "$c" && break; sleep 1; done
ok2 "$c" || fail "stormcentral could not create the list: HTTP $c: $(cat "$W/body")"
c=$(sc GET "$L"); [ "$c" = 200 ] || fail "stormcentral could not read the list: HTTP $c"
python3 -I -c "import json,sys; o=json.load(open(sys.argv[1])); o['data']['cd'*32]='sc-cred-b'; json.dump(o,open(sys.argv[1],'w'))" "$W/body"
cp "$W/body" "$W/put.json"
c=$(sc PUT "$L" --data-binary "@$W/put.json"); ok2 "$c" || fail "stormcentral could not update the list: HTTP $c: $(cat "$W/body")"
c=$(curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" --cert "$W/f.crt" --key "$W/f.key" \
    -H 'Content-Type: application/merge-patch+json' -X PATCH -d "{\"data\":{\"$(printf 'ef%.0s' $(seq 32))\":\"sc-cred-c\"}}" "$A$L")
ok2 "$c" || fail "stormcentral could not patch the list: HTTP $c: $(cat "$W/body")"
echo "   stormcentral:forge: create, get, update, patch on the list"

# The engine reads it.
for ns in storm-block kube-system; do
    c=$(code "${tok[$ns]}" GET "$L"); [ "$c" = 200 ] || fail "$ns/stormblock cannot read the list: HTTP $c"
    grep -q sc-cred-c "$W/body" || fail "$ns/stormblock read a list without the patched entry: $(cat "$W/body")"
done
echo "   engine: reads the list (three entries) as both ServiceAccounts"

# Not more than that.
c=$(code "$root" POST "$CMS" --data-binary "@$W/other.json"); ok2 "$c" || fail "root cannot make another ConfigMap: HTTP $c"
for ns in storm-block kube-system; do
    c=$(code "${tok[$ns]}" GET "$CMS/other"); [ "$c" = 403 ] || fail "$ns/stormblock reads another ConfigMap: HTTP $c"
    c=$(code "${tok[$ns]}" GET "$CMS"); [ "$c" = 403 ] || fail "$ns/stormblock lists ConfigMaps: HTTP $c"
    c=$(code "${tok[$ns]}" PUT "$L" --data-binary "@$W/put.json"); [ "$c" = 403 ] || fail "$ns/stormblock updates the list: HTTP $c"
done
c=$(sc GET "$CMS/other"); [ "$c" = 403 ] || fail "stormcentral reads another ConfigMap: HTTP $c"
c=$(sc PUT "$CMS/other" --data-binary "@$W/other.json"); [ "$c" = 403 ] || fail "stormcentral updates another ConfigMap: HTTP $c"
c=$(sc DELETE "$L"); [ "$c" = 403 ] || fail "stormcentral deletes the list: HTTP $c"
c=$(sc GET "$CMS"); [ "$c" = 403 ] || fail "stormcentral lists ConfigMaps: HTTP $c"
c=$(sc GET "$CMS?watch=true&timeoutSeconds=1"); [ "$c" = 403 ] || fail "stormcentral watches ConfigMaps: HTTP $c"
c=$(sc POST /api/v1/namespaces/other/configmaps --data-binary "@$W/other.json"); [ "$c" = 403 ] || fail "stormcentral creates a ConfigMap in another namespace: HTTP $c"
c=$(sc GET /api/v1/namespaces/storm-block/secrets); [ "$c" = 403 ] || fail "stormcentral lists Secrets in storm-block: HTTP $c"
echo "   not: another ConfigMap, list, update (engine); delete, list, watch, another ConfigMap, another namespace, Secrets (stormcentral)"
echo "revoked-clients-rbac: PASS"
