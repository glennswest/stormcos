#!/usr/bin/env bash
# A reinstall keeps the node's identity (#44, stormpump#12).
#
#   deploy/test/identity-survives.sh record  <node> <state.json>   # before
#   ...install a release over the node the ordinary way (not a wipe)...
#   deploy/test/identity-survives.sh compare <node> <state.json>   # after
#
# Through the node's APIs only (sessions do not ssh to nodes). What must not
# change, and how each is read:
#
#   node CA        sha256 fingerprint of kube-root-ca.crt (the node CA from
#                  /data/stormcert, published by the controller-manager)
#   signing key    a ServiceAccount token minted before the reinstall still
#                  passes TokenReview after it; there is no JWKS endpoint, so
#                  the key is tested by what it does (tokens last 24 h)
#   control        a ConfigMap with a random value, written by hand: it lives
#                  in fastetcd's data volume, and a fresh install would not
#                  recreate it
#   slabs          the engine reports a `system` and a `data` slab (only when
#                  its API answers: STORMBLOCK_API_TOKEN, or an open engine)
#
# Pass: same CA, the old token still valid, the control intact, two slabs.
# The fingerprints are printed so they can be pasted into the issue.
#
# KUBE_TOKEN (a bearer token for the apiserver) is optional: an sno node
# still admits anonymous admin (#76 step 2). The apiserver's certificate is
# not verified here (-k): what this compares is the CA itself.
set -euo pipefail
mode="${1:-}"; node="${2:-}"; state="${3:-}"
[ -n "$mode" ] && [ -n "$node" ] && [ -n "$state" ] || {
    echo "usage: $0 record|compare <node> <state.json>" >&2; exit 2; }
API="${KUBE_API:-https://$node:6443}"
ENGINE="${STORMBLOCK_ENGINE:-http://$node:9090}"
NS=stormcos-identity
SA=identity-probe

kube() {  # method path [body]
    local auth=()
    [ -n "${KUBE_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $KUBE_TOKEN")
    curl -sk --max-time 20 "${auth[@]}" -X "$1" -H 'Content-Type: application/json' \
        ${3:+-d "$3"} "$API$2"
}
engine() {
    local auth=()
    [ -n "${STORMBLOCK_API_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $STORMBLOCK_API_TOKEN")
    curl -s --max-time 10 "${auth[@]}" "$ENGINE$1"
}
ca_fingerprint() {
    kube GET "/api/v1/namespaces/default/configmaps/kube-root-ca.crt" \
        | python3 -c 'import sys,json; print(json.load(sys.stdin)["data"]["ca.crt"])' \
        | openssl x509 -noout -fingerprint -sha256 | sed 's/^.*=//'
}
slab_roles() {  # "data,system", or empty when the engine does not answer
    engine /api/v1/slabs 2>/dev/null | python3 -c '
import sys, json
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(0)
items = d.get("items", d) if isinstance(d, dict) else d
if isinstance(items, list):
    print(",".join(sorted({str(s.get("role")) for s in items if isinstance(s, dict)})))' || true
}

case "$mode" in
record)
    ca=$(ca_fingerprint)
    [ -n "$ca" ] || { echo "FAIL: no kube-root-ca.crt on $API" >&2; exit 1; }
    kube POST /api/v1/namespaces "{\"apiVersion\":\"v1\",\"kind\":\"Namespace\",\"metadata\":{\"name\":\"$NS\",\"labels\":{\"storm.io/test\":\"identity-survives\"}}}" > /dev/null
    kube POST "/api/v1/namespaces/$NS/serviceaccounts" "{\"apiVersion\":\"v1\",\"kind\":\"ServiceAccount\",\"metadata\":{\"name\":\"$SA\"}}" > /dev/null
    token=$(kube POST "/api/v1/namespaces/$NS/serviceaccounts/$SA/token" '{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{}}' \
        | python3 -c 'import sys,json; print(json.load(sys.stdin)["status"]["token"])')
    control=$(head -c 16 /dev/urandom | od -An -tx1 | tr -d ' \n')
    kube DELETE "/api/v1/namespaces/$NS/configmaps/identity-control" > /dev/null || true
    kube POST "/api/v1/namespaces/$NS/configmaps" "{\"apiVersion\":\"v1\",\"kind\":\"ConfigMap\",\"metadata\":{\"name\":\"identity-control\"},\"data\":{\"control\":\"$control\"}}" > /dev/null
    got=$(kube GET "/api/v1/namespaces/$NS/configmaps/identity-control" | python3 -c 'import sys,json; print(json.load(sys.stdin)["data"]["control"])')
    [ "$got" = "$control" ] || { echo "FAIL: the control ConfigMap did not read back" >&2; exit 1; }
    slabs=$(slab_roles)
    python3 - "$state" "$node" "$ca" "$token" "$control" "$slabs" << 'PY'
import json, sys, time
path, node, ca, token, control, slabs = sys.argv[1:7]
json.dump({"node": node, "recorded": int(time.time()), "ca_sha256": ca, "token": token,
           "control": control, "slabs": slabs}, open(path, "w"), indent=1)
PY
    chmod 600 "$state"
    echo "recorded $node: CA sha256 $ca"
    echo "  control identity-control=$control; a token of $NS/$SA (valid 24 h); slabs: ${slabs:-not read}"
    ;;
compare)
    read -r ca0 token control0 slabs0 < <(python3 -c '
import json, sys; s = json.load(open(sys.argv[1]))
print(s["ca_sha256"], s["token"], s["control"], s.get("slabs") or "-")' "$state")
    fails=0
    ok()  { echo "   [ok] $*"; }
    bad() { echo "   [FAIL] $*"; fails=$((fails + 1)); }
    ca=$(ca_fingerprint || true)
    [ "$ca" = "$ca0" ] && ok "node CA unchanged: sha256 $ca" \
        || bad "node CA changed: before $ca0, after ${ca:-unreadable}"
    auth=$(kube POST /apis/authentication.k8s.io/v1/tokenreviews \
        "{\"apiVersion\":\"authentication.k8s.io/v1\",\"kind\":\"TokenReview\",\"spec\":{\"token\":\"$token\"}}" \
        | python3 -c 'import sys,json; s=json.load(sys.stdin).get("status",{}); print(s.get("authenticated"), (s.get("user") or {}).get("username",""))' || true)
    [ "${auth%% *}" = True ] && ok "signing key unchanged: the token minted before still authenticates (${auth#* })" \
        || bad "signing key changed: the token minted before is refused ($auth)"
    control=$(kube GET "/api/v1/namespaces/$NS/configmaps/identity-control" \
        | python3 -c 'import sys,json; print(json.load(sys.stdin)["data"]["control"])' 2>/dev/null || true)
    [ "$control" = "$control0" ] && ok "control intact: $control" \
        || bad "control gone or changed: before $control0, after ${control:-absent}"
    slabs=$(slab_roles)
    if [ -z "$slabs" ]; then
        echo "   [skip] slabs: the engine did not answer (set STORMBLOCK_API_TOKEN)"
    elif [ "$slabs" = "data,system" ]; then
        ok "slabs: system and data"
    else
        bad "slabs: $slabs (want system and data; before: $slabs0)"
    fi
    [ "$fails" -eq 0 ] || { echo "FAIL: identity did not survive ($fails)"; exit 1; }
    echo "PASS: identity survived on $node (CA sha256 $ca)"
    ;;
*) echo "usage: $0 record|compare <node> <state.json>" >&2; exit 2 ;;
esac
