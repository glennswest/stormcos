#!/usr/bin/env bash
# The verb the engine reviews forge's trust with, against a real rustkube (#837).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/forge-trust-rbac.sh
#
# `settrust` is no Kubernetes verb, so reading the manifest shows nothing about
# whether the apiserver keeps it and matches it. The shipped roles go into a real
# one, and these are the SubjectAccessReviews the engine sends (stormblock#555):
# forge's stormcert may read the trust and set it, but not turn forge off or take
# the trust away, and storage-user, which holds `update`, may not set it.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/ftrust.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: forge-trust-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,admin,admin,"system:masters"\n' "$admin" > "$W/tokens.csv"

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

code() { local m="$1" p="$2"; shift 2
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }

# The ClusterRoles as shipped, and bindings for the two storage roles to compare.
python3 - "$W" << 'PY' || fail "cannot read the manifests"
import json, sys, yaml
W = sys.argv[1]
want = {"stormcos:forge-trust", "storage-user", "storage-admin"}
objs = [o for f in ("deploy/manifests/84-forge-signer.yaml", "deploy/manifests/47-storage-rbac.yaml")
        for o in yaml.safe_load_all(open(f)) if o and o["kind"] in ("ClusterRole", "ClusterRoleBinding") and o["metadata"]["name"] in want]
assert {o["metadata"]["name"] for o in objs if o["kind"] == "ClusterRole"} == want, objs
for n, role in (("t-user", "storage-user"), ("t-admin", "storage-admin")):
    objs.append({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": n},
                 "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": role},
                 "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": n}]})
for i, o in enumerate(objs):
    json.dump(o, open(f"{W}/o{i}.json", "w"))
    print(i, o["kind"].lower() + "s", file=open(f"{W}/paths", "a"))
PY
while read -r i k; do
    c=$(code POST "/apis/rbac.authorization.k8s.io/v1/$k" --data-binary "@$W/o$i.json")
    [ "$c" = 201 ] || fail "applying $k: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
code GET /apis/rbac.authorization.k8s.io/v1/clusterroles/stormcos:forge-trust > /dev/null
grep -q settrust "$W/body" || fail "the apiserver dropped the verb: $(cat "$W/body")"

# allowed? <user> <verb>: the review the engine sends, on forge named trust.
allowed() {
    local sar groups=''
    [ "$1" = t-user ] || [ "$1" = t-admin ] || groups=',"groups":["system:serviceaccounts","system:serviceaccounts:kube-system"]'
    sar='{"apiVersion":"authorization.k8s.io/v1","kind":"SubjectAccessReview","spec":{"user":"'"$1"'"'"$groups"',"resourceAttributes":{"group":"storage.storm.io","resource":"forge","name":"trust","verb":"'"$2"'"}}}'
    local c; c=$(code POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "$sar")
    [ "$c" = 201 ] || [ "$c" = 200 ] || fail "SubjectAccessReview: HTTP $c: $(cat "$W/body")"
    python3 -I -c "import json; print('yes' if json.load(open('$W/body'))['status'].get('allowed') else 'no')"
}
expect() { # user verb yes|no; the role may need a moment to be seen
    local got
    for _ in $(seq 20); do got=$(allowed "$1" "$2"); [ "$got" = "$3" ] && break; sleep 0.5; done
    [ "$got" = "$3" ] || fail "$1 $2 on forge: allowed=$got, want $3"
    echo "   $1: $2 on forge: $got"
}
F=system:serviceaccount:kube-system:stormcert-forge
expect "$F" settrust yes
expect "$F" get yes
expect "$F" update no
expect "$F" destroy no
expect "$F" delete no
expect t-user update yes
expect t-user settrust no
expect t-user destroy no
expect t-admin settrust yes
echo "forge-trust-rbac: PASS"
