#!/usr/bin/env bash
# The image's NetworkPort CRD and stormport's role against a real rustkube
# (#960, stormpump#236).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormport-rbac.sh
#
# stormport, as kube-system/stormport, does what its controller does: lists a
# node's objects by label, creates one per port, and patches status. It may not
# delete one, replace one, or touch another kind. A person's spec.fec survives
# the schema; a FEC outside its enum is refused; `np` is the short name.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sport.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormport-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
tok() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }
admin=$(tok) sp=$(tok) nobody=$(tok)
{ printf '%s,admin,admin,"system:masters"\n' "$admin"
  printf '%s,system:serviceaccount:kube-system:stormport,stormport,"system:serviceaccounts"\n' "$sp"
  printf '%s,nobody,nobody\n' "$nobody"; } > "$W/tokens.csv"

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
# Status code of a call as <token>; the body in $W/body.
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# The shipped CRD and role, as the apiserver's manifests.d applies them.
python3 - "$W" deploy/manifests/99-networkport-crds.yaml deploy/manifests/99-stormport.yaml << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
P = {"CustomResourceDefinition": "/apis/apiextensions.k8s.io/v1/customresourcedefinitions",
     "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
     "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d and d["kind"] in P]
assert sorted(d["kind"] for d in docs) == ["ClusterRole", "ClusterRoleBinding", "CustomResourceDefinition"], docs
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, P[d["kind"]], file=out)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

G=/apis/network.storm.io/v1alpha1/networkports
obj='{"apiVersion":"network.storm.io/v1alpha1","kind":"NetworkPort","metadata":{"name":"n1-ens1f0np0","labels":{"network.storm.io/node":"n1","network.storm.io/ifname":"ens1f0np0"}},"spec":{"node":"n1","ifname":"ens1f0np0","mac":"e8:eb:d3:94:a2:80"}}'
# The controller's own calls, as stormport makes them.
for _ in $(seq 60); do c=$(code "$sp" POST "$G" -d "$obj"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "stormport could not create its port's object: HTTP $c: $(cat "$W/body")"
c=$(code "$sp" GET "$G?labelSelector=network.storm.io%2Fnode%3Dn1"); [ "$c" = 200 ] || fail "stormport could not list its node's objects: $c"
python3 -I -c "import json; assert [o['metadata']['name'] for o in json.load(open('$W/body'))['items']]==['n1-ens1f0np0']" || fail "the label list: $(cat "$W/body")"
st='{"status":{"observedGeneration":1,"present":true,"link":"up","speed":25000,"fec":{"want":"rs","source":"table","configured":"rs","active":"rs"},"conditions":[{"type":"Applied","status":"True","reason":"NodeSetting","message":"","lastTransitionTime":"2026-11-14T00:00:00Z"}]}}'
c=$(code "$sp" PATCH "$G/n1-ens1f0np0/status" -H 'Content-Type: application/merge-patch+json' -d "$st"); [ "$c" = 200 ] || fail "stormport could not patch status: HTTP $c: $(cat "$W/body")"
# A person sets the FEC; it is kept, and a value outside the enum is refused.
c=$(code "$admin" PATCH "$G/n1-ens1f0np0" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"fec":"rs"}}'); [ "$c" = 200 ] || fail "a person's spec.fec: HTTP $c: $(cat "$W/body")"
c=$(code "$admin" GET "$G/n1-ens1f0np0"); [ "$c" = 200 ] || fail "reading the object back: $c"
python3 -I -c "
import json
o=json.load(open('$W/body'))
assert o['spec']['fec']=='rs', ('spec.fec pruned', o)
assert o['status']['fec']['active']=='rs' and o['status']['link']=='up', ('status not kept', o['status'])
# The Applied condition keeps its timestamp (#1515, finding cf33fae68b27): a
# field the schema does not declare is pruned on write.
assert o['status']['conditions'][0].get('lastTransitionTime')=='2026-11-14T00:00:00Z', ('lastTransitionTime pruned (#1515)', o['status']['conditions'])
" || fail "the object did not come back as written: $(cat "$W/body")"
c=$(code "$admin" PATCH "$G/n1-ens1f0np0" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"fec":"bogus"}}')
[ "$c" = 422 ] || [ "$c" = 400 ] || fail "spec.fec=bogus was accepted (HTTP $c), the enum is not enforced"
# What stormport may not do.
c=$(code "$sp" DELETE "$G/n1-ens1f0np0"); [ "$c" = 403 ] || fail "stormport may delete a NetworkPort (HTTP $c)"
c=$(code "$sp" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "stormport may read Secrets (HTTP $c)"
c=$(code "$nobody" GET "$G"); [ "$c" = 403 ] || fail "an unbound user may read NetworkPorts (HTTP $c)"
grep -q '"shortNames"' "$W"/o*.json && grep -q '"np"' "$W"/o*.json || fail "the CRD has no short name np"
echo "PASS: stormport-rbac: stormport creates, lists by node and patches status of NetworkPorts on a real rustkube; may not delete or read Secrets; spec.fec kept, its enum enforced; np"
