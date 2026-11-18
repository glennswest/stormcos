#!/usr/bin/env bash
# KubeVirt's MigrationPolicy on a real rustkube (#1038, rustkube-node#397).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/migrationpolicy-crd.sh
#
# Applies the shipped 90-migrationpolicy-crd.yaml. The documented post-copy
# policy is accepted and read back whole; a mistyped field (allowPostCopy: "yes")
# is refused; an unknown newer field is kept; the list is a MigrationPolicyList.
# The kubelet, as its client certificate names it (system:node:<node>, group
# system:nodes), may list policies, since it resolves a migration's settings
# from them.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/migpol.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: migrationpolicy-crd: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
tok() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }
admin=$(tok) node=$(tok)
{ printf '%s,admin,admin,"system:masters"\n' "$admin"
  printf '%s,system:node:n1,n1,"system:nodes"\n' "$node"; } > "$W/tokens.csv"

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
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"

python3 -c 'import json, sys, yaml; json.dump(yaml.safe_load(open(sys.argv[1])), open(sys.argv[2], "w"))' \
    deploy/manifests/90-migrationpolicy-crd.yaml "$W/crd.json" || fail "cannot read the CRD"
c=$(code "$admin" POST /apis/apiextensions.k8s.io/v1/customresourcedefinitions --data-binary "@$W/crd.json")
[ "$c" = 201 ] || fail "applying the CRD: HTTP $c: $(cat "$W/body")"

G=/apis/migrations.kubevirt.io/v1alpha1/migrationpolicies
pol='{"apiVersion":"migrations.kubevirt.io/v1alpha1","kind":"MigrationPolicy","metadata":{"name":"allow-post-copy"},"spec":{"allowPostCopy":true,"completionTimeoutPerGiB":150,"bandwidthPerMigration":"64Mi","selectors":{"virtualMachineInstanceSelector":{"storm.io/post-copy":"true"},"namespaceSelector":{"team":"a"}},"futureField":{"x":1}}}'
for _ in $(seq 60); do c=$(code "$admin" POST "$G" -d "$pol"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "the documented policy was refused: HTTP $c: $(cat "$W/body")"
c=$(code "$admin" GET "$G/allow-post-copy"); [ "$c" = 200 ] || fail "reading the policy back: HTTP $c"
python3 -I -c "
import json; s=json.load(open('$W/body'))['spec']
assert s['allowPostCopy'] is True and s['completionTimeoutPerGiB']==150 and s['bandwidthPerMigration']=='64Mi', s
assert s['selectors']['virtualMachineInstanceSelector']=={'storm.io/post-copy':'true'} and s['selectors']['namespaceSelector']=={'team':'a'}, s
assert s['futureField']=={'x':1}, ('an unknown field was pruned', s)" || fail "the policy did not come back whole: $(cat "$W/body")"
bad='{"apiVersion":"migrations.kubevirt.io/v1alpha1","kind":"MigrationPolicy","metadata":{"name":"typo"},"spec":{"allowPostCopy":"yes"}}'
c=$(code "$admin" POST "$G" -d "$bad"); [ "$c" = 422 ] || [ "$c" = 400 ] || fail "allowPostCopy: \"yes\" was accepted (HTTP $c), so the schema is not applied"
c=$(code "$admin" GET "$G"); [ "$c" = 200 ] || fail "listing policies: HTTP $c"
grep -q '"kind":"MigrationPolicyList"' "$W/body" || fail "the list is not a MigrationPolicyList: $(cat "$W/body")"
echo "   MigrationPolicy: the post-copy policy kept whole (selectors, bandwidth, an unknown field); a mistyped field refused; MigrationPolicyList"
c=$(code "$node" GET "$G"); [ "$c" = 200 ] || fail "the kubelet (system:node:n1, system:nodes) may not list policies: HTTP $c"
echo "   the kubelet's identity lists them"
echo "migrationpolicy-crd: PASS"
