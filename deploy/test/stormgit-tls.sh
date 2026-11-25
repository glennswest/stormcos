#!/usr/bin/env bash
# stormgit/stormgit-tls's writer (#1542, stormgit#80, stormcert#179) on a real
# rustkube, as the apiserver golden runs it: the staged stormcert-agent's
# `k8s-secret --wait-for-namespace` as kube-system/stormgit-certs
# (98-stormgit-certs.yaml), with a stormgit pair from a tier-0 it made.
#   1. the option is off (no namespace): it waits, writes nothing;
#   2. the namespace exists but not the option's Role: it still waits (403);
#   3. the option's Role and RoleBinding (stormgit's deploy/stormgit.yaml, as
#      stormcos-options' catalog entry applies them, stormcos-options#32)
#      arrive: it writes a kubernetes.io/tls Secret with the pair and exits 0.
#
#   Run by stage-build.sh with the staged golden's stormcert-agent:
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build 'ONLY=rustkube-apiserver deploy/test/stage-build.sh'
#   or alone: STORMCERT_AGENT_BIN=<a stormcert-agent with stormcert#179> deploy/test/stormgit-tls.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${STORMCERT_AGENT_BIN:?needs the staged stormcert-agent (stormcert#179: --wait-for-namespace)}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sgtls.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormgit-tls: $*" >&2; tail -20 "$W/writer.log" >&2 2>/dev/null || true; tail -10 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
root=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,root,root,"system:masters"\n' "$root" > "$W/tokens.csv"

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
print(o)" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
# A YAML document as the JSON body rustkube takes.
j() { python3 -I -c 'import json,sys,yaml; json.dump(yaml.safe_load(open(sys.argv[1])), open(sys.argv[2],"w"))' "$1" "$1.json"; echo "@$1.json"; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"

# The writer's identity, as shipped, and its token.
c=$(code "$root" POST /api/v1/namespaces/kube-system/serviceaccounts --data-binary "$(cp deploy/manifests/98-stormgit-certs.yaml "$W/sa.yaml"; j "$W/sa.yaml")")
ok2 "$c" || [ "$c" = 409 ] || fail "applying 98-stormgit-certs.yaml: HTTP $c: $(cat "$W/body")"
c=$(code "$root" POST /api/v1/namespaces/kube-system/serviceaccounts/stormgit-certs/token \
    -d '{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}')
ok2 "$c" || fail "no token for kube-system/stormgit-certs: HTTP $c"
field status.token | tr -d '\n' > "$W/stormgit-certs.token"

# stormgit's pair from a tier-0 of the agent's own making, as the golden's
# stormcert-serving-stormgit mints it.
T="$W/tier0"
"$STORMCERT_AGENT_BIN" --tier0 "$T" serving --cn stormgit --dns stormgit.stormgit.svc,stormgit.stormgit.svc.cluster.local --out-dir "$T" > "$W/mint.log" 2>&1 \
    || { cat "$W/mint.log"; fail "cannot mint the stormgit pair"; }

"$STORMCERT_AGENT_BIN" --tier0 "$T" k8s-secret --wait-for-namespace --wait-interval 1 \
    --name stormgit-tls --namespace stormgit --cert "$T/stormgit.crt" --key "$T/stormgit.key" --ca "$T/ca.crt" \
    --kube-api "$A" --kube-ca "$W/ca.crt" --token-file "$W/stormgit-certs.token" > "$W/writer.log" 2>&1 &
wp=$!; pids+=($wp)

# 1. The option is off: no namespace.
sleep 4
kill -0 "$wp" 2>/dev/null || fail "the writer exited while the namespace is absent: $(cat "$W/writer.log")"
echo "   option off (no namespace): the writer waits"

# 2. The namespace, but not yet the option's Role.
printf 'apiVersion: v1\nkind: Namespace\nmetadata:\n  name: stormgit\n' > "$W/ns.yaml"
c=$(code "$root" POST /api/v1/namespaces --data-binary "$(j "$W/ns.yaml")"); ok2 "$c" || fail "cannot make the stormgit namespace: HTTP $c"
sleep 4
kill -0 "$wp" 2>/dev/null || fail "the writer exited before the option's Role exists: $(cat "$W/writer.log")"
c=$(code "$root" GET /api/v1/namespaces/stormgit/secrets/stormgit-tls); [ "$c" = 404 ] || fail "a Secret was written with no Role: HTTP $c"
echo "   namespace but no Role (403): the writer waits"

# 3. The option's Role and RoleBinding, as stormgit's deploy/stormgit.yaml has them.
cat > "$W/role.yaml" << 'YAML'
apiVersion: rbac.authorization.k8s.io/v1
kind: Role
metadata: { name: stormgit-certs, namespace: stormgit }
rules:
  - { apiGroups: [""], resources: ["secrets"], resourceNames: ["stormgit-tls"], verbs: ["get", "update"] }
  - { apiGroups: [""], resources: ["secrets"], verbs: ["create"] }
YAML
cat > "$W/rb.yaml" << 'YAML'
apiVersion: rbac.authorization.k8s.io/v1
kind: RoleBinding
metadata: { name: stormgit-certs, namespace: stormgit }
roleRef: { apiGroup: rbac.authorization.k8s.io, kind: Role, name: stormgit-certs }
subjects: [ { kind: ServiceAccount, name: stormgit-certs, namespace: kube-system } ]
YAML
c=$(code "$root" POST /apis/rbac.authorization.k8s.io/v1/namespaces/stormgit/roles --data-binary "$(j "$W/role.yaml")"); ok2 "$c" || fail "Role: HTTP $c"
c=$(code "$root" POST /apis/rbac.authorization.k8s.io/v1/namespaces/stormgit/rolebindings --data-binary "$(j "$W/rb.yaml")"); ok2 "$c" || fail "RoleBinding: HTTP $c"
for _ in $(seq 60); do kill -0 "$wp" 2>/dev/null || break; sleep 1; done
! kill -0 "$wp" 2>/dev/null || fail "the writer never finished once the Role exists: $(cat "$W/writer.log")"
wait "$wp" || fail "the writer exited non-zero: $(cat "$W/writer.log")"

c=$(code "$root" GET /api/v1/namespaces/stormgit/secrets/stormgit-tls); ok2 "$c" || fail "no stormgit/stormgit-tls: HTTP $c"
python3 -I - "$W/body" "$T" << 'PY' || fail "stormgit/stormgit-tls is not the pair"
import base64, json, sys
s, t = json.load(open(sys.argv[1])), sys.argv[2]
assert s["type"] == "kubernetes.io/tls", s["type"]
d = {k: base64.b64decode(v) for k, v in s["data"].items()}
assert d["tls.crt"] == open(f"{t}/stormgit.crt", "rb").read(), "tls.crt"
assert d["tls.key"] == open(f"{t}/stormgit.key", "rb").read(), "tls.key"
open(f"{t}/from-secret.crt", "wb").write(d["tls.crt"])
PY
openssl verify -CAfile "$T/ca.crt" "$T/from-secret.crt" > /dev/null || fail "the Secret's tls.crt does not chain to tier-0's CA"
openssl x509 -in "$T/from-secret.crt" -noout -ext subjectAltName | grep -q 'DNS:stormgit.stormgit.svc' || fail "the Secret's tls.crt does not name stormgit.stormgit.svc"
echo "   option's Role applied: kubernetes.io/tls stormgit/stormgit-tls = tier-0's stormgit pair (chains to its CA, names stormgit.stormgit.svc); the writer exits 0"
echo "stormgit-tls: PASS"
