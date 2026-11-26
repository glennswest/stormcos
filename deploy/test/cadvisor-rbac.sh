#!/usr/bin/env bash
# cadvisor's review identities against a real rustkube (#143, cadvisor#27).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/cadvisor-rbac.sh
#
# cadvisor reviews each caller's bearer (TokenReview, then a SubjectAccessReview
# for `get nodes/metrics`), as itself. So: cadvisor's token may create both
# reviews and nothing else of note; ironprom and the apiserver's scraper are
# allowed `get nodes/metrics`; an unbound ServiceAccount is not. Done here the
# way cadvisor does it, with its token.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/cadrbac.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: cadvisor-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,admin,admin,"system:masters"\n' "$admin" > "$W/tokens.csv"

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
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# The shipped 96-cadvisor.yaml, 95-ironprom.yaml's ServiceAccount, and an unbound one.
python3 - "$W" << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
P = {"ServiceAccount": "/api/v1/namespaces/{ns}/serviceaccounts",
     "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
     "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}
docs = [d for d in yaml.safe_load_all(open("deploy/manifests/96-cadvisor.yaml")) if d]
docs += [d for d in yaml.safe_load_all(open("deploy/manifests/95-ironprom.yaml")) if d and d["kind"] == "ServiceAccount"]
docs.append({"apiVersion": "v1", "kind": "ServiceAccount", "metadata": {"name": "nobody", "namespace": "kube-system"}})
with open(f"{sys.argv[1]}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{sys.argv[1]}/o{i}.json", "w")); print(i, P[d["kind"]].format(ns=d["metadata"].get("namespace", "")), file=out)  # its own project (#1240)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

# Tokens as the node's mints give them (a TokenRequest; rustkube answers 200 or 201).
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
# Each in its project since #1452 (release 2: no kube-system twin); the unbound one in kube-system.
sans() { case "$1" in cadvisor|cadvisor-scraper) echo storm-cadvisor ;; ironprom) echo storm-ironprom ;; *) echo kube-system ;; esac; }
for sa in cadvisor cadvisor-scraper ironprom nobody; do
    c=$(code "$admin" POST "/api/v1/namespaces/$(sans $sa)/serviceaccounts/$sa/token" -d "$tr")
    [ "$c" = 200 ] || [ "$c" = 201 ] || fail "no token for $sa: HTTP $c"
    field status.token > "$W/$sa.token"
done
cad=$(cat "$W/cadvisor.token")

# cadvisor's review of a caller, as it does it: TokenReview, then the SAR.
review() { local t; t=$(cat "$W/$1.token")
    c=$(code "$cad" POST /apis/authentication.k8s.io/v1/tokenreviews -d "{\"apiVersion\":\"authentication.k8s.io/v1\",\"kind\":\"TokenReview\",\"spec\":{\"token\":\"$t\"}}")
    { [ "$c" = 201 ] || [ "$c" = 200 ]; } || fail "cadvisor may not review a token: HTTP $c: $(cat "$W/body")"
    [ "$(field status.authenticated)" = true ] && [ "$(field status.user.username)" = "system:serviceaccount:$(sans $1):$1" ] || fail "$1's token did not review as itself: $(cat "$W/body")"
    c=$(code "$cad" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"system:serviceaccount:$(sans $1):$1\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:$(sans $1)\"],\"resourceAttributes\":{\"resource\":\"nodes\",\"subresource\":\"metrics\",\"name\":\"n1\",\"verb\":\"get\"}}}")
    { [ "$c" = 201 ] || [ "$c" = 200 ]; } || fail "cadvisor may not ask a SubjectAccessReview: HTTP $c: $(cat "$W/body")"
    field status.allowed; }
[ "$(review ironprom)" = true ] || fail "ironprom may not get nodes/metrics"
[ "$(review cadvisor-scraper)" = true ] || fail "the apiserver's scraper may not get nodes/metrics"
[ "$(review nobody)" != true ] || fail "an unbound ServiceAccount may get nodes/metrics"
echo "   cadvisor's token reviews callers: ironprom and cadvisor-scraper get nodes/metrics, an unbound ServiceAccount does not"
c=$(code "$cad" GET /api/v1/nodes); [ "$c" = 403 ] || fail "cadvisor's token reads nodes: HTTP $c, want 403"
c=$(code "$cad" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "cadvisor's token reads secrets: HTTP $c, want 403"
echo "   and cadvisor's token reaches nothing else (nodes, secrets: 403)"
echo "cadvisor-rbac: PASS"
