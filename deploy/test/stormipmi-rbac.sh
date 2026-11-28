#!/usr/bin/env bash
# stormipmi's identity (#380), on a real rustkube: 86-stormipmi.yaml applied, a
# token for storm-ipmi/stormipmi, and exactly what stormipmi does: its four
# kinds and their status, its CRDs by name, Nodes get/patch, Events, its Lease
# in kube-system, and Secrets get/create in `metal` only. No delete, no Secrets
# anywhere else (kube-system's bootstrap tokens, #1026), no list of Secrets.
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormipmi-rbac.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sipmi.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormipmi-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
root=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,root,root,"system:masters"\n' "$root" > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32579 \
    --advertise-client-urls http://127.0.0.1:32579 --listen-peer-urls http://127.0.0.1:32580 \
    --listen-metrics-url 127.0.0.1:32581 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32579) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36643 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32579 \
    --service-account-key-file "$W/sa.pub" --service-account-signing-key-file "$W/sa.key" \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36643
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$root" || fail "cannot make the projects (#1240)"
python3 -I - "$W" deploy/manifests/86-stormipmi.yaml << 'SPLIT' || fail "cannot split the manifest"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "Namespace": return "/api/v1/namespaces"
    if k == "ServiceAccount": return f"/api/v1/namespaces/{ns}/serviceaccounts"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    if k in ("Role", "RoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/{k.lower()}s"
    raise SystemExit(f"unexpected kind {k}")
docs = [d for d in yaml.safe_load_all(open(sys.argv[2])) if d]
want = ["Namespace", "ServiceAccount", "ClusterRole", "ClusterRoleBinding", "Role", "RoleBinding", "Role", "RoleBinding"]
assert [d["kind"] for d in docs] == want, [d["kind"] for d in docs]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
SPLIT
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$root" POST /api/v1/namespaces/storm-ipmi/serviceaccounts/stormipmi/token -d "$tr"); ok2 "$c" || fail "no token for storm-ipmi/stormipmi: HTTP $c"
ipmi=$(field status.token)
user=system:serviceaccount:storm-ipmi:stormipmi
# sar <group> <resource> <verb> [namespace] [name] [subresource]
sar() { local extra=""
    [ -n "${4:-}" ] && extra="$extra,\"namespace\":\"$4\""
    [ -n "${5:-}" ] && extra="$extra,\"name\":\"$5\""
    [ -n "${6:-}" ] && extra="$extra,\"subresource\":\"$6\""
    code "$root" POST /apis/authorization.k8s.io/v1/subjectaccessreviews \
    -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"$user\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:storm-ipmi\"],\"resourceAttributes\":{\"group\":\"$1\",\"resource\":\"$2\",\"verb\":\"$3\"$extra}}}" > /dev/null
    field status.allowed; }
for _ in $(seq 30); do [ "$(sar metal3.io baremetalhosts watch)" = true ] && break; sleep 1; done
# "-" is an empty field.
yes_=(
  "metal3.io baremetalhosts list" "metal3.io baremetalhosts watch" "metal3.io baremetalhosts get metal h1"
  "metal3.io baremetalhosts create metal" "metal3.io baremetalhosts patch metal h1" "metal3.io baremetalhosts update metal h1"
  "metal3.io baremetalhosts patch metal h1 status" "metal3.io baremetalhosts update metal h1 status" "metal3.io baremetalhosts get metal h1 status"
  "metal.storm.io bmcdiscoveries list" "metal.storm.io bmcdiscoveries patch - d1 status"
  "metal.storm.io machineboots list" "metal.storm.io machineboots patch metal m1" "metal.storm.io machineboots patch metal m1 status"
  "metal.storm.io nodethermals get - n1" "metal.storm.io nodethermals create" "metal.storm.io nodethermals patch - n1 status"
  "apiextensions.k8s.io customresourcedefinitions create"
  "apiextensions.k8s.io customresourcedefinitions patch - baremetalhosts.metal3.io"
  "apiextensions.k8s.io customresourcedefinitions patch - nodethermals.metal.storm.io"
  "- nodes get - n1" "- nodes patch - n1"
  "events.k8s.io events create metal" "events.k8s.io events patch metal e1"
  "coordination.k8s.io leases create kube-system" "coordination.k8s.io leases get kube-system stormipmi" "coordination.k8s.io leases update kube-system stormipmi"
  "- secrets get metal h1-bmc" "- secrets create metal"
)
no_=(
  "metal3.io baremetalhosts delete metal h1" "metal.storm.io machineboots delete metal m1" "metal.storm.io nodethermals delete - n1"
  "apiextensions.k8s.io customresourcedefinitions patch - clusters.cluster.storm.io"
  "apiextensions.k8s.io customresourcedefinitions delete - baremetalhosts.metal3.io"
  "- nodes delete - n1" "- nodes create" "- pods list" "- configmaps list"
  "coordination.k8s.io leases update kube-system kube-scheduler" "coordination.k8s.io leases create metal"
  "- secrets get kube-system bootstrap-token-abcdef" "- secrets list kube-system" "- secrets get default x"
  "- secrets get storm-ipmi x" "- secrets list metal" "- secrets watch metal" "- secrets delete metal h1-bmc" "- secrets update metal h1-bmc"
  "- serviceaccounts/token create kube-system node-admin"
)
for w in "${yes_[@]}"; do
    set -- $w; a=(); for f in "$@"; do [ "$f" = - ] && a+=("") || a+=("$f"); done
    [ "$(sar "${a[@]}")" = true ] || fail "stormipmi may not: $w: $(cat "$W/body")"
done
for w in "${no_[@]}"; do
    set -- $w; a=(); for f in "$@"; do [ "$f" = - ] && a+=("") || a+=("$f"); done
    [ "$(sar "${a[@]}")" != true ] || fail "stormipmi may (it should not): $w"
done
# The token itself, on real objects: a BMC Secret in metal (adopt's), its Lease,
# and no Secret outside metal.
# The token's secret is made here, not committed (secret scans, #1697).
tsec=$(od -An -N8 -tx1 /dev/urandom | tr -d ' \n')
c=$(code "$root" POST /api/v1/namespaces/kube-system/secrets -d "{\"apiVersion\":\"v1\",\"kind\":\"Secret\",\"metadata\":{\"name\":\"bootstrap-token-abcdef\"},\"type\":\"bootstrap.kubernetes.io/token\",\"stringData\":{\"token-id\":\"abcdef\",\"token-secret\":\"$tsec\"}}")
ok2 "$c" || fail "root cannot make the bootstrap token: HTTP $c"
c=$(code "$ipmi" POST /api/v1/namespaces/metal/secrets -d '{"apiVersion":"v1","kind":"Secret","metadata":{"name":"h1-bmc"},"stringData":{"username":"u","password":"p"}}')
ok2 "$c" || fail "stormipmi cannot create metal/h1-bmc: HTTP $c: $(cat "$W/body")"
c=$(code "$ipmi" GET /api/v1/namespaces/metal/secrets/h1-bmc); [ "$c" = 200 ] || fail "stormipmi cannot read metal/h1-bmc: HTTP $c"
c=$(code "$ipmi" GET /api/v1/namespaces/kube-system/secrets/bootstrap-token-abcdef); [ "$c" = 403 ] || fail "stormipmi reads kube-system's bootstrap token: HTTP $c"
c=$(code "$ipmi" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "stormipmi lists kube-system's Secrets: HTTP $c"
c=$(code "$ipmi" GET /api/v1/namespaces/metal/secrets); [ "$c" = 403 ] || fail "stormipmi lists metal's Secrets: HTTP $c"
c=$(code "$ipmi" POST /apis/coordination.k8s.io/v1/namespaces/kube-system/leases -d '{"apiVersion":"coordination.k8s.io/v1","kind":"Lease","metadata":{"name":"stormipmi"},"spec":{"holderIdentity":"t","leaseDurationSeconds":15}}')
ok2 "$c" || fail "stormipmi cannot create its Lease: HTTP $c: $(cat "$W/body")"
c=$(code "$ipmi" GET /apis/coordination.k8s.io/v1/namespaces/kube-system/leases/stormipmi); [ "$c" = 200 ] || fail "stormipmi cannot read its Lease: HTTP $c"
cp "$W/body" "$W/lease.json"
c=$(code "$ipmi" PUT /apis/coordination.k8s.io/v1/namespaces/kube-system/leases/stormipmi --data-binary "@$W/lease.json")
ok2 "$c" || fail "stormipmi cannot renew its Lease: HTTP $c: $(cat "$W/body")"
echo "   storm-ipmi/stormipmi: its kinds + status, its CRDs by name, nodes get/patch, events, its Lease; Secrets get/create in metal only; no delete, no kube-system Secrets (#380)"
echo "stormipmi-rbac: PASS"
