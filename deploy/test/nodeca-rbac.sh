#!/usr/bin/env bash
# stormcert's NodeCertificateAuthority (#1736, stormcert#205), on a real
# rustkube: 84-csr-signer.yaml applied, a client certificate for
# User stormcert:csr-signer (as the apiserver golden mints it), and exactly
# what stormcert's nodeca.rs does: GET the CRD (404, not 403), POST it, PUT it
# for this build's columns, then POST, GET and PUT the node's object whole.
# Not: another CRD by name, deleting either, or the CSR rights beyond #286.
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/nodeca-rbac.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/nodeca.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: nodeca-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
# The signer's client pair, as build-goldens.sh mints stormcert-signer.crt.
openssl req -newkey rsa:2048 -nodes -keyout "$W/c.key" -out "$W/c.csr" -subj "/CN=stormcert:csr-signer" 2>/dev/null
printf 'extendedKeyUsage=clientAuth\n' > "$W/c.ext"
openssl x509 -req -in "$W/c.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/c.ext" -out "$W/c.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
root=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,root,root,"system:masters"\n' "$root" > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32679 \
    --advertise-client-urls http://127.0.0.1:32679 --listen-peer-urls http://127.0.0.1:32680 \
    --listen-metrics-url 127.0.0.1:32681 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32679) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36743 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32679 \
    --service-account-key-file "$W/sa.pub" --service-account-signing-key-file "$W/sa.key" \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36743
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
# As the signer: its client certificate, no bearer.
sig() { local m="$1" p="$2"; shift 2
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" --cert "$W/c.crt" --key "$W/c.key" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"

python3 -I - "$W" deploy/manifests/84-csr-signer.yaml << 'SPLIT' || fail "cannot split the manifest"
import json, sys, yaml
w = sys.argv[1]
docs = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
assert {d["kind"] for d in docs} == {"ClusterRole", "ClusterRoleBinding"}, [d["kind"] for d in docs]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w"))
        print(i, f"/apis/rbac.authorization.k8s.io/v1/{d['kind'].lower()}s", file=out)
# nodeca.rs's crd(), as registered: cluster-scoped, no status subresource.
cols = [{"name": "Escrow", "type": "string", "jsonPath": ".status.escrow.state"}]
crd = {"apiVersion": "apiextensions.k8s.io/v1", "kind": "CustomResourceDefinition",
       "metadata": {"name": "nodecertificateauthorities.storm.io"},
       "spec": {"group": "storm.io", "scope": "Cluster",
                "names": {"plural": "nodecertificateauthorities", "singular": "nodecertificateauthority",
                          "kind": "NodeCertificateAuthority", "shortNames": ["nodeca"]},
                "versions": [{"name": "v1alpha1", "served": True, "storage": True,
                              "schema": {"openAPIV3Schema": {"type": "object", "x-kubernetes-preserve-unknown-fields": True}},
                              "additionalPrinterColumns": cols}]}}
json.dump(crd, open(f"{w}/crd.json", "w"))
other = json.loads(json.dumps(crd))
other["metadata"]["name"] = "others.example.io"
other["spec"].update(group="example.io", names={"plural": "others", "singular": "other", "kind": "Other"})
json.dump(other, open(f"{w}/other.json", "w"))
json.dump({"apiVersion": "storm.io/v1alpha1", "kind": "NodeCertificateAuthority", "metadata": {"name": "stage-node"},
           "status": {"escrow": {"state": "Usable"}, "ca": {"subject": "CN=stage-node"}}}, open(f"{w}/ca.json", "w"))
SPLIT
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

CRDS=/apis/apiextensions.k8s.io/v1/customresourcedefinitions
CAS=/apis/storm.io/v1alpha1/nodecertificateauthorities
# RBAC may take a moment to be read: the first GET must come to 404, not 403.
for _ in $(seq 30); do c=$(sig GET "$CRDS/nodecertificateauthorities.storm.io"); [ "$c" = 404 ] && break; sleep 1; done
[ "$c" = 404 ] || fail "GET of the absent CRD as stormcert:csr-signer: HTTP $c (want 404; 14.17's was 403): $(cat "$W/body")"
c=$(sig POST "$CRDS" --data-binary "@$W/crd.json"); ok2 "$c" || fail "registering the CRD: HTTP $c: $(cat "$W/body")"
c=$(sig GET "$CRDS/nodecertificateauthorities.storm.io"); [ "$c" = 200 ] || fail "reading its CRD: HTTP $c"
python3 -I -c "import json,sys; o=json.load(open(sys.argv[1])); o['spec']['versions'][0]['additionalPrinterColumns'].append({'name':'Age','type':'date','jsonPath':'.metadata.creationTimestamp'}); json.dump(o,open(sys.argv[1],'w'))" "$W/body"
cp "$W/body" "$W/crd-put.json"
c=$(sig PUT "$CRDS/nodecertificateauthorities.storm.io" --data-binary "@$W/crd-put.json"); ok2 "$c" || fail "updating its CRD's columns: HTTP $c: $(cat "$W/body")"
echo "   CRD: GET 404, POST, GET, PUT as stormcert:csr-signer"

# The node's object (the resource may take a moment to be served).
for _ in $(seq 30); do c=$(sig POST "$CAS" --data-binary "@$W/ca.json"); ok2 "$c" && break; sleep 1; done
ok2 "$c" || fail "creating the NodeCertificateAuthority: HTTP $c: $(cat "$W/body")"
c=$(sig GET "$CAS/stage-node"); [ "$c" = 200 ] || fail "reading it: HTTP $c"
python3 -I -c "import json,sys; o=json.load(open(sys.argv[1])); o['status']['escrow']['state']='Degraded'; json.dump(o,open(sys.argv[1],'w'))" "$W/body"
cp "$W/body" "$W/ca-put.json"
c=$(sig PUT "$CAS/stage-node" --data-binary "@$W/ca-put.json"); ok2 "$c" || fail "writing it whole: HTTP $c: $(cat "$W/body")"
c=$(code "$root" GET "$CAS"); [ "$c" = 200 ] || fail "listing NodeCertificateAuthorities (oc get nodeca): HTTP $c"
grep -q '"escrow"' "$W/body" && grep -q Degraded "$W/body" || fail "the list has no escrow status: $(cat "$W/body")"
echo "   NodeCertificateAuthority: POST, GET, PUT as stormcert:csr-signer; the list carries escrow"

# Not more than that.
c=$(code "$root" POST "$CRDS" --data-binary "@$W/other.json"); ok2 "$c" || fail "root cannot make another CRD: HTTP $c"
c=$(sig GET "$CRDS/others.example.io"); [ "$c" = 403 ] || fail "the signer reads another CRD: HTTP $c"
c=$(sig PUT "$CRDS/others.example.io" --data-binary "@$W/other.json"); [ "$c" = 403 ] || fail "the signer updates another CRD: HTTP $c"
c=$(sig DELETE "$CRDS/nodecertificateauthorities.storm.io"); [ "$c" = 403 ] || fail "the signer deletes its CRD: HTTP $c"
c=$(sig DELETE "$CAS/stage-node"); [ "$c" = 403 ] || fail "the signer deletes the NodeCertificateAuthority: HTTP $c"
c=$(sig GET "$CRDS"); [ "$c" = 403 ] || fail "the signer lists CRDs: HTTP $c"
c=$(sig GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "the signer lists Secrets: HTTP $c"
echo "   not: another CRD, delete of either, list of CRDs, Secrets"
echo "nodeca-rbac: PASS"
