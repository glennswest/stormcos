#!/usr/bin/env bash
# Live migration's credential for the cluster stormstorage against a real
# rustkube (#682, stormstorage#117).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/vm-migration-rbac.sh
#
# Applies the shipped 88-storage-identities.yaml, mints kube-system/vm-migration's
# token (the kubelet's --stormstorage-token-file) and kube-system/stormstorage's,
# and does what the leader does with the kubelet's bearer (stormstorage
# src/api/kubeauth.rs): a TokenReview, then SubjectAccessReviews on
# storage.storm.io vmmigrations, create to start and update for a step. The
# kubelet's token may do exactly that: not delete, not other storage objects,
# not Secrets.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/vmmig.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: vm-migration-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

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

# The shipped manifest.
python3 -I - "$W" deploy/manifests/88-storage-identities.yaml << 'SPLIT' || fail "cannot split the manifest"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "ServiceAccount": return f"/api/v1/namespaces/{ns}/serviceaccounts"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    raise SystemExit(f"unexpected kind {k}")
docs = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
SPLIT
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
echo "   applied 88-storage-identities ($(wc -l < "$W/paths") objects)"

tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$root" POST /api/v1/namespaces/kube-system/serviceaccounts/vm-migration/token -d "$tr"); ok2 "$c" || fail "no token for kube-system/vm-migration: HTTP $c"
mig=$(field status.token)
c=$(code "$root" POST /api/v1/namespaces/kube-system/serviceaccounts/stormstorage/token -d "$tr"); ok2 "$c" || fail "no token for kube-system/stormstorage: HTTP $c"
ss=$(field status.token)

# The leader's review of the kubelet's bearer, on stormstorage's own token.
review() { code "$ss" POST /apis/authentication.k8s.io/v1/tokenreviews \
    -d "{\"apiVersion\":\"authentication.k8s.io/v1\",\"kind\":\"TokenReview\",\"spec\":{\"token\":\"$mig\"}}"; }
for _ in $(seq 30); do c=$(review); [ "$c" = 403 ] || break; sleep 1; done
ok2 "$c" || fail "stormstorage may not review a token (stormcos:token-reviewer): HTTP $c: $(cat "$W/body")"
[ "$(field status.authenticated)" = true ] || fail "the kubelet's token does not authenticate: $(cat "$W/body")"
user=$(field status.user.username)
[ "$user" = system:serviceaccount:kube-system:vm-migration ] || fail "the kubelet's token is $user"
echo "   stormstorage reviews the kubelet's bearer: $user"
sar() { code "$ss" POST /apis/authorization.k8s.io/v1/subjectaccessreviews \
    -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"$user\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:kube-system\"],\"resourceAttributes\":{\"group\":\"storage.storm.io\",\"resource\":\"$1\",\"verb\":\"$2\"${3:-}}}}" > /dev/null
    field status.allowed; }
[ "$(sar vmmigrations create)" = true ] || fail "the kubelet may not start a migration (create vmmigrations): $(cat "$W/body")"
[ "$(sar vmmigrations update ',"name":"m-1"')" = true ] || fail "the kubelet may not step a migration (update vmmigrations m-1): $(cat "$W/body")"
[ "$(sar vmmigrations delete)" != true ] || fail "the kubelet may delete vmmigrations"
[ "$(sar volumes delete)" != true ] || fail "the kubelet may delete volumes"
[ "$(sar arrays create)" != true ] || fail "the kubelet may create arrays"
c=$(code "$mig" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "the kubelet's token reads kube-system's Secrets: HTTP $c"
echo "   vm-migration may create and update vmmigrations; not delete them, delete volumes, create arrays or read Secrets"
echo "vm-migration-rbac: PASS"
