#!/usr/bin/env bash
# SQLair's serving signer, end to end on a real rustkube (#1764,
# sqlair-operator#2, stormcert#220).
#
#   sqlair-signer.sh <stormcert> <stormcert-agent> <kube-apiserver> <fastetcd> \
#                    <stormcert-server.toml> <84-csr-signer.yaml>
#
# stage-build.sh runs it on the rustkube-apiserver golden's binaries and files,
# with a staged fastetcd. A scratch tier-0 is minted by the image's agent, as on
# a node: the node CA, the apiserver's serving pair, and the signer's client
# pair CN stormcert:csr-signer. The apiserver gets 84-csr-signer.yaml, and the
# image's stormcert runs on the golden's stormcert-server.toml, pointed at it.
# CSRs are filed with real ServiceAccount tokens, so the requester's username
# and groups are what the apiserver records, not what the test claims.
#
#   1. kube-system/sqlair-operator files db.ns1.svc + db.ns1.svc.cluster.local
#      (CN db.ns1.svc, the operator's usages): approved and signed, a server
#      certificate chained to the node CA, both names, at most 720 h.
#   2. Denied, each one: kube-system/other asking the same; the operator asking
#      for kubernetes.default.svc, kubernetes.default.svc.cluster.local, a deeper
#      name (a.b.ns1.svc), a name outside .svc (db.ns1.example), clientAuth.
set -euo pipefail
STORMCERT=${1:?usage: sqlair-signer.sh <stormcert> <stormcert-agent> <kube-apiserver> <fastetcd> <stormcert-server.toml> <84-csr-signer.yaml>}
AGENT=${2:?}; APISERVER=${3:?}; FASTETCD=${4:?}; CONF=${5:?}; RBAC=${6:?}
W=$(mktemp -d "${TMPDIR:-/tmp}/sqlair-signer.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: sqlair-signer: $*" >&2; tail -15 "$W/stormcert.log" >&2 2>/dev/null || true; exit 1; }
T=$W/t0; mkdir -p "$T"

# The tier-0 a node has, minted by the image's agent.
"$AGENT" --tier0 "$T" serving --cn apiserver --dns localhost --ip 127.0.0.1 --out-dir "$T" > "$W/agent.log" 2>&1 \
    || fail "the agent could not mint the node CA and the apiserver's pair: $(tail -3 "$W/agent.log")"
"$AGENT" --tier0 "$T" client --name stormcert-signer --cn stormcert:csr-signer --out-dir "$T" >> "$W/agent.log" 2>&1 \
    || fail "the agent could not mint the signer's client pair: $(tail -3 "$W/agent.log")"
for f in ca.crt apiserver.crt apiserver.key stormcert-signer.crt stormcert-signer.key; do
    [ -s "$T/$f" ] || fail "no $f in the scratch tier-0: $(ls "$T")"
done
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
root=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,root,root,"system:masters"\n' "$root" > "$W/tokens.csv"

port=$((20000 + RANDOM % 10000))
"$FASTETCD" --name t --data-dir "$W/etcd" --listen-client-urls "http://127.0.0.1:$port" \
    --advertise-client-urls "http://127.0.0.1:$port" --listen-peer-urls "http://127.0.0.1:$((port + 1))" \
    --listen-metrics-url "127.0.0.1:$((port + 2))" > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>"/dev/tcp/127.0.0.1/$port") 2>/dev/null && break; sleep 0.2; done
"$APISERVER" --bind-addr 127.0.0.1 --secure-port $((port + 3)) --tls-cert-file "$T/apiserver.crt" \
    --tls-private-key-file "$T/apiserver.key" --client-ca-file "$T/ca.crt" --token-auth-file "$W/tokens.csv" \
    --etcd-servers "http://127.0.0.1:$port" --service-account-key-file "$W/sa.pub" \
    --service-account-signing-key-file "$W/sa.key" --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:$((port + 3))
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$T/ca.crt" -H "Authorization: Bearer $t" \
        -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(o if o != {} else '')" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready: $(tail -5 "$W/apiserver.log")"

# The signer's RBAC as the golden ships it; two ServiceAccounts that may file
# CSRs (sqlair-operator's deploy/rbac.yaml grants it get, list, create, delete).
python3 -I - "$W" "$RBAC" << 'PY' || fail "cannot write the objects"
import json, sys, yaml
w = sys.argv[1]
objs = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
objs += [{"apiVersion": "v1", "kind": "Namespace", "metadata": {"name": "kube-system"}}]
objs += [{"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": n, "namespace": "kube-system"}}
         for n in ("sqlair-operator", "other")]
objs += [{"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRole", "metadata": {"name": "test:csr-filer"},
          "rules": [{"apiGroups": ["certificates.k8s.io"], "resources": ["certificatesigningrequests"],
                     "verbs": ["get", "list", "create", "delete"]}]},
         {"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": "test:csr-filer"},
          "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "test:csr-filer"},
          "subjects": [{"kind": "ServiceAccount", "name": n, "namespace": "kube-system"} for n in ("sqlair-operator", "other")]}]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(objs):
        json.dump(d, open(f"{w}/o{i}.json", "w"))
        k = d["kind"]
        path = {"Namespace": "/api/v1/namespaces", "ServiceAccount": "/api/v1/namespaces/kube-system/serviceaccounts"} \
            .get(k, f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s")
        print(i, path, file=out)
PY
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "creating $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
declare -A tok
for sa in sqlair-operator other; do
    c=$(code "$root" POST "/api/v1/namespaces/kube-system/serviceaccounts/$sa/token" -d "$tr")
    ok2 "$c" || fail "no token for kube-system/$sa: HTTP $c: $(cat "$W/body")"
    tok[$sa]=$(field status.token); [ -n "${tok[$sa]}" ] || fail "an empty token for kube-system/$sa"
done
echo "   rustkube up; 84-csr-signer.yaml applied; tokens for kube-system/sqlair-operator and kube-system/other"

# The golden's own config, on the scratch tier-0 and this apiserver.
sed -e "s#/data/stormcert#$T#g" -e "s#https://127.0.0.1:6443#$A#" "$CONF" > "$W/server.toml"
grep -q '"storm.io/sqlair-serving" = "root"' "$W/server.toml" || fail "the golden's config does not map storm.io/sqlair-serving to root"
"$STORMCERT" --config "$W/server.toml" --tier cluster --data-dir "$T" --tier0 "$T" \
    --listen "127.0.0.1:$((port + 4))" --tls-name 127.0.0.1 > "$W/stormcert.log" 2>&1 &
pids+=($!)
sleep 3
kill -0 "${pids[-1]}" 2>/dev/null || fail "stormcert exited on the golden's config"
grep -q 'sqlair-operator-serving' "$W/stormcert.log" || fail "stormcert did not seed sqlair-operator-serving: $(grep -i polic "$W/stormcert.log" | head -3)"

SERVING='["digital signature", "key encipherment", "server auth"]'
CLIENT='["digital signature", "client auth"]'
file() { # NAME SA CN SANS USAGES
    local n="$1" sa="$2" cn="$3" sans="$4" usages="$5"
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$W/$n.key" -subj "/CN=$cn" \
        -addext "subjectAltName=$sans" -out "$W/$n.csr" 2>/dev/null || fail "openssl req for $n"
    python3 -I -c 'import base64, json, sys
n, csr, usages = sys.argv[1:]
print(json.dumps({"apiVersion": "certificates.k8s.io/v1", "kind": "CertificateSigningRequest", "metadata": {"name": n},
    "spec": {"request": base64.b64encode(open(csr, "rb").read()).decode(), "signerName": "storm.io/sqlair-serving",
             "usages": json.loads(usages), "expirationSeconds": 2592000}}))' "$n" "$W/$n.csr" "$usages" > "$W/$n.json"
    c=$(code "${tok[$sa]}" POST /apis/certificates.k8s.io/v1/certificatesigningrequests --data-binary "@$W/$n.json")
    ok2 "$c" || fail "kube-system/$sa could not file $n: HTTP $c: $(cat "$W/body")"
}
outcome() { # NAME -> signed | denied | failed | pending
    code "$root" GET "/apis/certificates.k8s.io/v1/certificatesigningrequests/$1" > /dev/null
    python3 -I -c 'import base64, json, sys
o = json.load(open(sys.argv[1])); st = o.get("status", {})
types = {c.get("type") for c in st.get("conditions", [])}
if st.get("certificate"):
    open(sys.argv[2], "wb").write(base64.b64decode(st["certificate"])); print("signed")
elif "Denied" in types: print("denied")
elif "Failed" in types: print("failed")
else: print("pending")' "$W/body" "$W/$1.crt"
}
wait_for() { local o; for _ in $(seq 90); do o=$(outcome "$1"); [ "$o" != pending ] && { echo "$o"; return; }; sleep 1; done; echo pending; }

file good sqlair-operator db.ns1.svc "DNS:db.ns1.svc,DNS:db.ns1.svc.cluster.local" "$SERVING"
file other other db.ns1.svc "DNS:db.ns1.svc,DNS:db.ns1.svc.cluster.local" "$SERVING"
file apiserver sqlair-operator kubernetes.default.svc "DNS:kubernetes.default.svc" "$SERVING"
file apiserver-long sqlair-operator db.ns1.svc "DNS:db.ns1.svc,DNS:kubernetes.default.svc.cluster.local" "$SERVING"
file deep sqlair-operator a.b.ns1.svc "DNS:a.b.ns1.svc" "$SERVING"
file outside sqlair-operator db.ns1.example "DNS:db.ns1.example" "$SERVING"
file client sqlair-operator db.ns1.svc "DNS:db.ns1.svc" "$CLIENT"

o=$(wait_for good); [ "$o" = signed ] || fail "the operator's CSR for db.ns1.svc was not signed: $o: $(cat "$W/body")"
openssl verify -CAfile "$T/ca.crt" "$W/good.crt" > /dev/null 2>&1 \
    || fail "the certificate does not chain to the node CA (the ServiceAccount ca.crt): $(openssl verify -CAfile "$T/ca.crt" "$W/good.crt" 2>&1 | tail -1)"
openssl x509 -in "$W/good.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "the certificate is not a server certificate"
san=$(openssl x509 -in "$W/good.crt" -noout -ext subjectAltName | tail -1)
grep -q 'DNS:db.ns1.svc\b' <<< "$san" && grep -q 'DNS:db.ns1.svc.cluster.local' <<< "$san" || fail "the certificate does not name both Service names: $san"
hours=$(( ($(date -d "$(openssl x509 -in "$W/good.crt" -noout -enddate | cut -d= -f2)" +%s) - $(date +%s)) / 3600 ))
[ "$hours" -le 721 ] || fail "the certificate lasts $hours h, over 720 h"
echo "   signed: kube-system/sqlair-operator, $san, chained to the node CA, ${hours} h"

for n in other apiserver apiserver-long deep outside client; do
    o=$(wait_for "$n"); [ "$o" = denied ] || fail "$n was $o, not denied: $(cat "$W/body")"
done
echo "   denied: another kube-system ServiceAccount, kubernetes.default.svc, kubernetes.default.svc.cluster.local, a.b.ns1.svc, db.ns1.example, clientAuth"
echo "sqlair-signer: PASS"
