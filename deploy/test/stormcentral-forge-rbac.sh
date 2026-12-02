#!/usr/bin/env bash
# stormcentral:forge's CSR rights, against a real rustkube (#1553, stormcentral#1676).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormcentral-forge-rbac.sh
#
# The shipped role and binding go into a real apiserver. Then the checks:
# - stormcentral in group stormcentral:forge may create and get a CSR, the
#   renewal path;
# - it may not list, watch, delete or approve one;
# - the same user without the group may do none of it.
# - on the engine (stormblock#731) the issuer group is storage-admin;
# - a named client has only its read/map/seal scope grants (#1709), with no
#   ordinary storage verb or issuer permission;
# - sc-cred seal may destroy volumes, but map-only cannot (#1710).
# Last, a real create: a certificate from the test CA with
# O=stormcentral:forge files a CSR over mTLS and reads it back.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/scforge.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormcentral-forge-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,admin,admin,"system:masters"\n' "$admin" > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32579 \
    --advertise-client-urls http://127.0.0.1:32579 --listen-peer-urls http://127.0.0.1:32580 \
    --listen-metrics-url 127.0.0.1:32581 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32579) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36643 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32579 \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36643
for _ in $(seq 360); do curl -sf --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" "$A/readyz" > /dev/null && break; sleep 1; done
curl -sf --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" "$A/readyz" > /dev/null || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

code() { local m="$1" p="$2"; shift 2
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }

python3 - "$W" << 'PY' || fail "cannot read the manifest"
import json, sys, yaml
W = sys.argv[1]
objs = [o for o in yaml.safe_load_all(open("deploy/manifests/47-storage-rbac.yaml"))
        if o and o["kind"] == "ClusterRole" and o["metadata"]["name"] == "storage-admin"]
objs += [o for o in yaml.safe_load_all(open("deploy/manifests/99-stormcentral-forge.yaml")) if o]
assert len(objs) == 12, objs
assert sum(o["kind"] == "ClusterRole" for o in objs) == 6, objs
assert sum(o["kind"] == "ClusterRoleBinding" for o in objs) == 6, objs
for i, o in enumerate(objs):
    json.dump(o, open(f"{W}/o{i}.json", "w"))
    print(i, o["kind"].lower() + "s", file=open(f"{W}/paths", "a"))
PY
while read -r i k; do
    c=$(code POST "/apis/rbac.authorization.k8s.io/v1/$k" --data-binary "@$W/o$i.json")
    [ "$c" = 201 ] || fail "applying $k: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

# allowed? <groups json> <verb> [subresource]
allowed() {
    local sub='' sar c
    [ -n "${3:-}" ] && sub=',"subresource":"'"$3"'"'
    sar='{"apiVersion":"authorization.k8s.io/v1","kind":"SubjectAccessReview","spec":{"user":"stormcentral","groups":'"$1"',"resourceAttributes":{"group":"certificates.k8s.io","resource":"certificatesigningrequests","verb":"'"$2"'"'"$sub"'}}}'
    c=$(code POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "$sar")
    [ "$c" = 201 ] || [ "$c" = 200 ] || fail "SubjectAccessReview: HTTP $c: $(cat "$W/body")"
    python3 -I -c "import json; print('yes' if json.load(open('$W/body'))['status'].get('allowed') else 'no')"
}
expect() { # groups verb subresource yes|no
    local got
    for _ in $(seq 20); do got=$(allowed "$1" "$2" "$3"); [ "$got" = "$4" ] && break; sleep 0.5; done
    [ "$got" = "$4" ] || fail "stormcentral $1: $2 ${3:+$3 }on CSRs: allowed=$got, want $4"
    echo "   stormcentral $1: $2${3:+ $3} on CSRs: $got"
}
G='["stormcentral:forge","system:authenticated"]'
N='["stormcentral:checks","system:authenticated"]'
expect "$G" create '' yes
expect "$G" get '' yes
expect "$G" list '' no
expect "$G" watch '' no
expect "$G" delete '' no
expect "$G" update approval no
expect "$N" create '' no
expect "$N" get '' no

# The engine's review of a destructive call (stormblock#731): user = CN, groups =
# every O plus system:authenticated, on storage.storm.io.
eng() { # groups verb resource [user] -> yes|no
    local sar c user="${4:-stormcentral}"
    sar='{"apiVersion":"authorization.k8s.io/v1","kind":"SubjectAccessReview","spec":{"user":"'"$user"'","groups":'"$1"',"resourceAttributes":{"group":"storage.storm.io","resource":"'"$3"'","verb":"'"$2"'"}}}'
    c=$(code POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "$sar")
    [ "$c" = 201 ] || [ "$c" = 200 ] || fail "SubjectAccessReview: HTTP $c: $(cat "$W/body")"
    python3 -I -c "import json; print('yes' if json.load(open('$W/body'))['status'].get('allowed') else 'no')"
}
expect_eng() { local got
    for _ in $(seq 20); do got=$(eng "$1" "$2" "$3" "${5:-stormcentral}"); [ "$got" = "$4" ] && break; sleep 0.5; done
    [ "$got" = "$4" ] || fail "stormcentral $1: $2 $3 on the engine: allowed=$got, want $4"
    echo "   engine review, stormcentral $1: $2 $3: $got"
}
expect_eng "$G" delete volumes yes
expect_eng "$G" seal images yes
expect_eng "$G" destroy slabs yes
expect_eng "$N" delete volumes no
expect_eng '["system:authenticated"]' delete volumes no
R='["stormcentral:forge-client:read","system:authenticated"]'
M='["stormcentral:forge-client:map","system:authenticated"]'
S='["stormcentral:forge-client:seal","system:authenticated"]'
RMS='["stormcentral:forge-client:read","stormcentral:forge-client:map","stormcentral:forge-client:seal","system:authenticated"]'
for groups in "$R" "$M" "$S" "$RMS"; do
    expect "$groups" create '' no
    expect "$groups" get '' no
done
for scope in read map seal; do
    for groups in "$R" "$M" "$S" "$RMS"; do
        case "$groups" in *"forge-client:$scope"*) want=yes ;; *) want=no ;; esac
        expect_eng "$groups" "$scope" forge-clients "$want" forge-client:owner-tool
    done
done
for groups in "$R" "$M" "$S" "$RMS"; do
    expect_eng "$groups" destroy volumes no forge-client:owner-tool
    expect_eng "$groups" list volumes no forge-client:owner-tool
    expect_eng "$groups" settrust forge no forge-client:owner-tool
done

# The new sc-cred subject has a base group with no grant. Seal alone adds the
# engine's exact destructive review; a map-only certificate remains on the
# ordinary node-CA tier, which the engine does not review for these verbs.
C='["stormcentral:credential","system:authenticated"]'
CS='["stormcentral:credential","stormcentral:scope:seal","system:authenticated"]'
expect "$C" create '' no
expect "$CS" create '' no
for verb in destroy list; do
    expect_eng "$C" "$verb" volumes no sc-cred-drive-tool
done
expect_eng "$CS" destroy volumes yes sc-cred-drive-tool
expect_eng "$CS" destroy slabs no sc-cred-drive-tool
expect_eng "$CS" destroy images no sc-cred-drive-tool
expect_eng "$CS" settrust forge no sc-cred-drive-tool

# An actual node-CA certificate goes through rustkube's x509 authenticator.
# SelfSubjectAccessReview catches a mismatch between the intended O groups and
# the groups the apiserver reads from the certificate.
for mode in map seal; do
    subj='/O=stormcentral:credential/CN=sc-cred-drive-tool'
    [ "$mode" = seal ] && subj='/O=stormcentral:credential/O=stormcentral:scope:seal/CN=sc-cred-drive-tool'
    openssl req -newkey rsa:2048 -nodes -keyout "$W/$mode.key" -out "$W/$mode.csr" -subj "$subj" 2>/dev/null
    openssl x509 -req -in "$W/$mode.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial \
        -days 1 -out "$W/$mode.crt" 2>/dev/null
    c=$(curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" \
        --cert "$W/$mode.crt" --key "$W/$mode.key" -H 'Content-Type: application/json' \
        -X POST -d '{"apiVersion":"authorization.k8s.io/v1","kind":"SelfSubjectAccessReview","spec":{"resourceAttributes":{"group":"storage.storm.io","resource":"volumes","verb":"destroy"}}}' \
        "$A/apis/authorization.k8s.io/v1/selfsubjectaccessreviews")
    [ "$c" = 201 ] || [ "$c" = 200 ] || fail "$mode certificate self-review: HTTP $c: $(cat "$W/body")"
    got=$(python3 -I -c "import json; print('yes' if json.load(open('$W/body'))['status'].get('allowed') else 'no')")
    want=no; [ "$mode" = seal ] && want=yes
    [ "$got" = "$want" ] || fail "$mode certificate destroy volumes: allowed=$got, want $want"
    echo "   mTLS as sc-cred-drive-tool ($mode): destroy volumes $got"
done

# A real renewal's two calls, over mTLS as the certificate stormcentral holds.
openssl req -newkey rsa:2048 -nodes -keyout "$W/c.key" -out "$W/c.csr" -subj "/O=stormcentral:forge/CN=stormcentral" 2>/dev/null
openssl x509 -req -in "$W/c.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 1 -out "$W/c.crt" 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/n.key" -out "$W/n.csr" -subj "/O=stormcentral:forge/CN=stormcentral" 2>/dev/null
python3 -I - "$W" << 'PY'
import base64, json, sys
W = sys.argv[1]
req = base64.b64encode(open(f"{W}/n.csr", "rb").read()).decode()
json.dump({"apiVersion": "certificates.k8s.io/v1", "kind": "CertificateSigningRequest",
           "metadata": {"name": "stormcentral-renew-test"},
           "spec": {"request": req, "signerName": "kubernetes.io/kube-apiserver-client",
                    "usages": ["client auth", "digital signature", "key encipherment"]}}, open(f"{W}/csr.json", "w"))
PY
as_sc() { curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" --cert "$W/c.crt" --key "$W/c.key" \
    -H 'Content-Type: application/json' "$@"; }
c=$(as_sc -X POST --data-binary "@$W/csr.json" "$A/apis/certificates.k8s.io/v1/certificatesigningrequests")
[ "$c" = 201 ] || fail "stormcentral's certificate could not file its CSR: HTTP $c: $(cat "$W/body")"
c=$(as_sc "$A/apis/certificates.k8s.io/v1/certificatesigningrequests/stormcentral-renew-test")
[ "$c" = 200 ] || fail "stormcentral's certificate could not read its CSR back: HTTP $c: $(cat "$W/body")"
c=$(as_sc "$A/apis/certificates.k8s.io/v1/certificatesigningrequests")
[ "$c" = 403 ] || fail "stormcentral's certificate listed every CSR: HTTP $c"
echo "   mTLS as CN=stormcentral, O=stormcentral:forge: filed its CSR (201), read it back (200), list refused (403)"
openssl req -newkey rsa:2048 -nodes -keyout "$W/named.key" -out "$W/named.csr" \
    -subj "/O=stormcentral:forge-client:read/CN=forge-client:owner-tool" 2>/dev/null
openssl x509 -req -in "$W/named.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial \
    -days 1 -out "$W/named.crt" 2>/dev/null
c=$(curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" \
    --cert "$W/named.crt" --key "$W/named.key" -H 'Content-Type: application/json' \
    -X POST --data-binary "@$W/csr.json" "$A/apis/certificates.k8s.io/v1/certificatesigningrequests")
[ "$c" = 403 ] || fail "named client certificate can file a CSR: HTTP $c"
echo "   mTLS as CN=forge-client:owner-tool, O=stormcentral:forge-client:read: CSR create refused (403)"
echo "stormcentral-forge-rbac: PASS"
