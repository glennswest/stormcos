#!/usr/bin/env bash
# The console's identity and its sign-in path against a real rustkube (#802).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/console-users-rbac.sh
#
# Applies the shipped 47-storage-rbac.yaml, 89-storm-users.yaml and
# 89-stormconsole.yaml, then does what the console does, as
# storm-console/stormconsole (stormconsole#266): seeds `admin-password` in
# storm-users, reads it back and replaces it, reads the `admin` account, mints
# its token with a TokenRequest and reads the bindings. That token is admin,
# which may do anything (cluster-admin): it makes a storage-admin user, as the
# Users page does, and the console signs that user in too. The console's own
# token may not read another namespace's Secrets, mint a token for a
# kube-system account, make or delete a user, or bind a role.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/conusr.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: console-users-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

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

# The shipped manifests, in manifests.d's order (the namespace before its Roles).
python3 - "$W" deploy/manifests/47-storage-rbac.yaml deploy/manifests/89-storm-users.yaml deploy/manifests/89-stormconsole.yaml << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "Namespace": return "/api/v1/namespaces"
    if k == "ServiceAccount": return f"/api/v1/namespaces/{ns}/serviceaccounts"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    if k in ("Role", "RoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/{k.lower()}s"
    raise SystemExit(f"unexpected kind {k}")
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
PY
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
echo "   applied 47-storage-rbac, 89-storm-users, 89-stormconsole ($(wc -l < "$W/paths") objects)"

# The console's token, as stormcert-sa-stormconsole mints it on the node.
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$root" POST /api/v1/namespaces/storm-console/serviceaccounts/stormconsole/token -d "$tr")
ok2 "$c" || fail "no token for storm-console/stormconsole: HTTP $c"
con=$(field status.token)
U=/api/v1/namespaces/storm-users

# Seeding admin-password from the install's hash, as the console does at start (RBAC can
# take a moment to see new bindings, so the first call is retried).
hash='$argon2id$v=19$m=19456,t=2,p=1$c2FsdHNhbHRzYWx0$aGFzaGhhc2hoYXNoaGFzaGhhc2hoYXNoaGFzaGhhc2g'
b64=$(printf '%s' "$hash" | base64 -w0)
sec="{\"apiVersion\":\"v1\",\"kind\":\"Secret\",\"type\":\"storm.io/user-password\",\"metadata\":{\"name\":\"admin-password\",\"namespace\":\"storm-users\",\"labels\":{\"storm.io/user\":\"admin\"},\"annotations\":{\"storm.io/seeded-by\":\"n1\"}},\"data\":{\"hash\":\"$b64\"}}"
for _ in $(seq 60); do c=$(code "$con" POST "$U/secrets" -d "$sec"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "the console could not seed admin-password: HTTP $c: $(cat "$W/body")"
c=$(code "$con" GET "$U/secrets/admin-password"); [ "$c" = 200 ] || fail "the console could not read admin-password: HTTP $c"
[ "$(field data.hash | base64 -d)" = "$hash" ] || fail "admin-password's hash did not come back as written"
python3 -I -c "
import json; o=json.load(open('$W/body')); o['metadata']['annotations']['storm.io/seeded-by']='n2'
json.dump(o, open('$W/upd.json','w'))"
c=$(code "$con" PUT "$U/secrets/admin-password" --data-binary "@$W/upd.json"); [ "$c" = 200 ] || fail "the console could not replace its seeding: HTTP $c: $(cat "$W/body")"
echo "   seeding: the console creates, reads and replaces storm-users/admin-password"

# Sign-in: the account, its token, its roles.
c=$(code "$con" GET "$U/serviceaccounts/admin"); [ "$c" = 200 ] || fail "the console could not read storm-users/admin: HTTP $c"
c=$(code "$con" POST "$U/serviceaccounts/admin/token" -d "$tr"); ok2 "$c" || fail "the console could not mint admin's token: HTTP $c: $(cat "$W/body")"
adm=$(field status.token)
c=$(code "$con" GET /apis/rbac.authorization.k8s.io/v1/clusterrolebindings); [ "$c" = 200 ] || fail "the console could not list bindings: HTTP $c"
python3 -I -c "
import json
b=[x for x in json.load(open('$W/body'))['items'] if any(s.get('name')=='admin' and s.get('namespace')=='storm-users' for s in x.get('subjects') or [])]
assert [x['roleRef']['name'] for x in b]==['cluster-admin'], b" || fail "admin's bindings are not exactly cluster-admin"
echo "   sign-in: the console reads storm-users/admin, mints its token, and sees it bound to cluster-admin"

# admin can do anything, and makes a storage-admin user as the Users page does.
c=$(code "$adm" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 200 ] || fail "admin may not read kube-system's Secrets: HTTP $c"
c=$(code "$adm" POST "$U/serviceaccounts" -d '{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"alice","labels":{"storm.io/user":"alice"}}}')
[ "$c" = 201 ] || fail "admin could not make user alice: HTTP $c: $(cat "$W/body")"
c=$(code "$adm" POST /apis/rbac.authorization.k8s.io/v1/clusterrolebindings -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"storm-user:alice:storage-admin","labels":{"storm.io/user":"alice"}},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"storage-admin"},"subjects":[{"kind":"ServiceAccount","name":"alice","namespace":"storm-users"}]}')
[ "$c" = 201 ] || fail "admin could not bind alice to storage-admin: HTTP $c: $(cat "$W/body")"
c=$(code "$con" POST "$U/serviceaccounts/alice/token" -d "$tr"); ok2 "$c" || fail "the console could not mint alice's token: HTTP $c"
ali=$(field status.token)
sar() { code "$1" POST /apis/authorization.k8s.io/v1/selfsubjectaccessreviews \
    -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SelfSubjectAccessReview\",\"spec\":{\"resourceAttributes\":{\"group\":\"storage.storm.io\",\"resource\":\"$2\",\"verb\":\"$3\"}}}" > /dev/null
    field status.allowed; }
for _ in $(seq 30); do [ "$(sar "$ali" drives update)" = true ] && break; sleep 1; done
[ "$(sar "$ali" drives update)" = true ] || fail "alice (storage-admin) may not update drives: $(cat "$W/body")"
c=$(code "$ali" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "alice (storage-admin) reads kube-system's Secrets: HTTP $c"
echo "   admin reads kube-system's Secrets and makes alice, bound to storage-admin; alice signs in, may update drives, not read Secrets"

# What the console's own token may not do.
c=$(code "$con" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "the console reads kube-system's Secrets: HTTP $c"
c=$(code "$con" POST /api/v1/namespaces/kube-system/serviceaccounts/node-admin/token -d "$tr"); [ "$c" = 403 ] || fail "the console mints node-admin's token: HTTP $c"
c=$(code "$con" POST "$U/serviceaccounts" -d '{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"mallory"}}'); [ "$c" = 403 ] || fail "the console makes a user on its own credential: HTTP $c"
c=$(code "$con" DELETE "$U/serviceaccounts/alice"); [ "$c" = 403 ] || fail "the console deletes a user on its own credential: HTTP $c"
c=$(code "$con" POST /apis/rbac.authorization.k8s.io/v1/clusterrolebindings -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"x"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"cluster-admin"},"subjects":[{"kind":"ServiceAccount","name":"stormconsole","namespace":"kube-system"}]}')
[ "$c" = 403 ] || fail "the console binds itself to cluster-admin: HTTP $c"
echo "   the console's token may not read kube-system's Secrets, mint node-admin's token, make or delete a user, or bind a role (403)"

# A node's host ports (#959, stormconsole#336): the Network page reads them on
# the console's own role; a setting is a spec patch made as the signed-in user.
sarg() { code "$1" POST /apis/authorization.k8s.io/v1/selfsubjectaccessreviews \
    -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SelfSubjectAccessReview\",\"spec\":{\"resourceAttributes\":{\"group\":\"$2\",\"resource\":\"$3\",\"verb\":\"$4\"}}}" > /dev/null
    field status.allowed; }
for v in get list watch; do
    [ "$(sarg "$con" network.storm.io networkports "$v")" = true ] || fail "the console may not $v networkports (#959): $(cat "$W/body")"
done
for v in patch update create delete; do
    [ "$(sarg "$con" network.storm.io networkports "$v")" != true ] || fail "the console may $v networkports on its own credential (#959)"
done
echo "   the console may get/list/watch networkports, and may not patch, update, create or delete them (#959)"
echo "console-users-rbac: PASS"
