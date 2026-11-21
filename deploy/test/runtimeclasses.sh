#!/usr/bin/env bash
# The real-time RuntimeClasses (#1477, stormpump#252), on a real rustkube.
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/runtimeclasses.sh
#
# Applies the shipped 48-runtimeclasses.yaml as manifests.d does, and reads
# back realtime-soft and realtime-hard with their handlers (the name, which is
# what the kubelet hands stormpump), and nothing else in the file.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/rtclass.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: runtimeclasses: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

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
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
for _ in $(seq 360); do [ "$(code GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code GET /readyz)" = 200 ] || fail "the apiserver never became ready"

python3 -I - "$W" << 'PY2' || fail "cannot split 48-runtimeclasses.yaml"
import json, sys, yaml
w = sys.argv[1]
docs = [d for d in yaml.safe_load_all(open("deploy/manifests/48-runtimeclasses.yaml")) if d]
assert [d["kind"] for d in docs] == ["RuntimeClass", "RuntimeClass"], [d["kind"] for d in docs]
for i, d in enumerate(docs):
    json.dump(d, open(f"{w}/rc{i}.json", "w"))
PY2
for i in 0 1; do
    c=$(code POST /apis/node.k8s.io/v1/runtimeclasses -d @"$W/rc$i.json"); [ "$c" = 201 ] || fail "posting rc$i: HTTP $c: $(cat "$W/body")"
done
for n in realtime-soft realtime-hard; do
    c=$(code GET /apis/node.k8s.io/v1/runtimeclasses/$n); [ "$c" = 200 ] || fail "$n: HTTP $c"
    [ "$(field handler)" = "$n" ] || fail "$n: handler is '$(field handler)', not $n"
done
c=$(code GET /apis/node.k8s.io/v1/runtimeclasses)
n=$(python3 -I -c 'import json,sys; print(len(json.load(open(sys.argv[1]))["items"]))' "$W/body")
[ "$n" = 2 ] || fail "$n RuntimeClasses, not 2"
echo "   RuntimeClasses: realtime-soft and realtime-hard, each its own handler (#1477)"
echo "runtimeclasses: PASS"
