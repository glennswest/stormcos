#!/usr/bin/env bash
# The image's copy of the Cluster CRD against a real rustkube (#833, stormcluster#92).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/cluster-crd.sh
#
# What a schema does not declare is pruned as the object is written, and an object
# can be posted before stormcluster has applied its own definitions. So what the
# multi-node test posts must survive the copy alone: only this file is applied here.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/ccrd.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: cluster-crd: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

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
code() { local m="$1" p="$2"; shift 2
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
for _ in $(seq 360); do [ "$(code GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code GET /readyz)" = 200 ] || fail "the apiserver never became ready"

python3 - deploy/manifests/81-cluster-storm-io-crd.yaml "$W" << 'PY' || fail "cannot split the manifest"
import json, sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
assert sorted(d["metadata"]["name"] for d in docs) == ["clustermembers.cluster.storm.io", "clusters.cluster.storm.io"], docs
for i, d in enumerate(docs):
    json.dump(d, open(f"{sys.argv[2]}/crd{i}.json", "w"))
PY
for f in "$W"/crd*.json; do
    c=$(code POST /apis/apiextensions.k8s.io/v1/customresourcedefinitions --data-binary "@$f")
    [ "$c" = 201 ] || fail "applying $f: HTTP $c: $(cat "$W/body")"
done

C=/apis/cluster.storm.io/v1alpha1/clusters
obj='{"apiVersion":"cluster.storm.io/v1alpha1","kind":"Cluster","metadata":{"name":"cluster"},"spec":{"paused":false,"forge":true,"endpoint":{"mode":"vip","vip":"192.0.2.96","port":7443,"vrid":51},"notInTheSchema":"x"}}'
for _ in $(seq 60); do c=$(code POST "$C" -d "$obj"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "posting a Cluster: HTTP $c: $(cat "$W/body")"
[ "$(code GET "$C/cluster")" = 200 ] || fail "reading it back: $(cat "$W/body")"
python3 -I -c "
import json,sys
s=json.load(open('$W/body'))['spec']
assert s.get('forge') is True, s
assert s.get('endpoint')=={'mode':'vip','vip':'192.0.2.96','port':7443,'vrid':51}, s
assert 'notInTheSchema' not in s, ('pruning is off, so this test shows nothing', s)
" || fail "the Cluster did not come back as written: $(cat "$W/body")"
# status.operation.progress: each claim's move state while a drain waits
# (stormcluster#104, #841). Written through /status, as stormcluster does.
python3 -I -c "
import json,sys
o=json.load(open('$W/body')); o['status']={'operation':{'progress':'c1: copying'}}
json.dump(o,open('$W/st.json','w'))"
c=$(code PUT "$C/cluster/status" --data-binary "@$W/st.json"); [ "$c" = 200 ] || fail "writing the Cluster's status: HTTP $c: $(cat "$W/body")"
[ "$(code GET "$C/cluster")" = 200 ] || fail "reading it back: $(cat "$W/body")"
python3 -I -c "
import json
s=json.load(open('$W/body')).get('status',{})
assert s.get('operation',{}).get('progress')=='c1: copying', ('status.operation.progress pruned', s)
" || fail "status.operation.progress did not come back: $(cat "$W/body")"
python3 - deploy/manifests/81-cluster-storm-io-crd.yaml << 'PY' || fail "a kind's status.operation has no progress"
import sys, yaml
for d in yaml.safe_load_all(open(sys.argv[1])):
    if not d: continue
    for v in d["spec"]["versions"]:
        op = v["schema"]["openAPIV3Schema"]["properties"]["status"]["properties"]["operation"]["properties"]
        assert op.get("progress") == {"type": "string"}, (d["metadata"]["name"], op)
PY
echo "cluster-crd: PASS (spec.endpoint and spec.forge kept, status.operation.progress kept on both kinds, an undeclared field pruned)"
