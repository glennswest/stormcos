#!/usr/bin/env bash
# engine-tls.sh <stormblock binary> <the golden's stormblock.toml> (#374,
# stormblock#483/#524/#525): the engine, as the build user, on the config the
# golden seals, with only its paths and ports moved to this job's scratch.
#
# A node's engine starts long before stormcert mints its pair, so this starts it
# with no pair and adds one: plain until then, both after it with no restart, and
# the boot port beside them answering the boot verbs and nothing else.
set -euo pipefail
bin="$1"; conf="$2"
fail() { echo "FAIL: engine-tls: $*" >&2; [ -f "${W:-}/engine.log" ] && tail -n 20 "$W/engine.log" >&2; exit 1; }
W=$(mktemp -d "${TMPDIR:-/tmp}/etls.XXXXXX")
pid=
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$W"' EXIT

free_port() { python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
API=$(free_port); BOOT=$(free_port); NVME=$(free_port)
C="$W/stormcert"; mkdir -p "$C" "$W/data"

python3 -I - "$conf" << 'PY' || fail "the golden's config does not name the node's pair, CA, optional mode and boot port"
import sys, tomllib
m = tomllib.load(open(sys.argv[1], "rb"))["management"]
want = {"tls_cert": "/etc/stormcert/stormblock.crt", "tls_key": "/etc/stormcert/stormblock.key",
        "tls_client_ca": "/etc/stormcert/ca.crt", "tls_mode": "optional", "boot_listen": "0.0.0.0:9089"}
bad = {k: m.get(k) for k, v in want.items() if m.get(k) != v}
if bad: sys.exit(f"[management] differs: {bad}")
PY
sed -e "s#/etc/stormcert/#$C/#g" -e "s#0\.0\.0\.0:9090#127.0.0.1:$API#" -e "s#0\.0\.0\.0:9089#127.0.0.1:$BOOT#" \
    -e "s#^data_dir = .*#data_dir = \"$W/data\"#" "$conf" > "$W/config.toml"
"$bin" --config "$W/config.toml" --data-dir "$W/data" --no-iscsi --nvmeof-addr "127.0.0.1:$NVME" > "$W/engine.log" 2>&1 &
pid=$!

plain="http://127.0.0.1:$API"; tls="https://127.0.0.1:$API"
field() { python3 -I -c 'import json,sys; d=json.load(sys.stdin); print(eval(sys.argv[1], {"d": d}))' "$1"; }
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@" || true; }

for _ in $(seq 120); do
    kill -0 "$pid" 2>/dev/null || fail "the engine exited with no pair on disk (stormblock#483)"
    [ "$(code "$plain/api/v1/health")" = 200 ] && break
    sleep 0.5
done
h=$(curl -sf --max-time 10 "$plain/api/v1/health") || fail "no plain health with no pair"
[ "$(field 'd["tls"]["serving"]' <<< "$h")" = http ] || fail "no pair, but it does not say http: $h"
field 'd["tls"]["missing"]' <<< "$h" | grep -q tls_cert || fail "no pair, but tls_cert is not missing: $h"
echo "   no pair: the engine starts and serves plain"

# The boot port, whatever else is served (a bind is retried, so give it a moment).
for _ in $(seq 40); do [ "$(code "http://127.0.0.1:$BOOT/api/v1/health")" = 200 ] && break; sleep 0.5; done
[ "$(code "http://127.0.0.1:$BOOT/api/v1/health")" = 200 ] || fail "boot port: no health"
tok=$(cat "$W/data/api_token") || fail "no minted token in the data dir"
auth=(-H "Authorization: Bearer $tok")
[ "$(code "${auth[@]}" "http://127.0.0.1:$BOOT/api/v1/volumes?limit=1")" = 404 ] || fail "boot port serves the volumes API"

# stormcert's pair, late: as `stormcert-agent serving` lays it out in tier-0.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.pem" -days 2 -subj /CN=node-ca 2> /dev/null
pair() { # name, extension line
    openssl req -newkey rsa:2048 -nodes -keyout "$W/$1.key" -out "$W/$1.csr" -subj "/CN=$1" 2> /dev/null
    printf '%s\n' "$2" > "$W/$1.ext"
    openssl x509 -req -in "$W/$1.csr" -CA "$W/ca.pem" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/$1.ext" -out "$W/$1.crt" 2> /dev/null
}
pair stormblock 'subjectAltName=IP:127.0.0.1,DNS:localhost'
pair client 'extendedKeyUsage=clientAuth'
cp "$W/ca.pem" "$C/ca.crt"
install -m 0600 "$W/stormblock.key" "$C/stormblock.key"
cp "$W/stormblock.crt" "$C/stormblock.crt"

for _ in $(seq 120); do
    [ "$(code --cacert "$C/ca.crt" "$tls/api/v1/health")" = 200 ] && break
    kill -0 "$pid" 2>/dev/null || fail "the engine exited when the pair appeared"
    sleep 0.5
done
h=$(curl -sf --max-time 10 --cacert "$C/ca.crt" "$tls/api/v1/health") || fail "no https with the pair, no restart (stormblock#483)"
[ "$(field 'd["tls"]["serving"]' <<< "$h")" = https ] || fail "pair there, but it does not say https: $h"
[ "$(field 'd["tls"]["mode"]' <<< "$h")" = optional ] || fail "not optional: $h"
[ "$(field 'd["boot_listen"]["listening"]' <<< "$h")" = True ] || fail "boot port not listening: $h"

[ "$(code --cacert "$C/ca.crt" "${auth[@]}" "$tls/api/v1/volumes?limit=1")" = 200 ] || fail "https: the token is refused"
[ "$(code --cacert "$C/ca.crt" "$tls/api/v1/volumes?limit=1")" = 401 ] || fail "https: no credential is let in"
[ "$(code --cacert "$C/ca.crt" --cert "$W/client.crt" --key "$W/client.key" "$tls/api/v1/volumes?limit=1")" = 200 ] \
    || fail "https: the node CA's client certificate is not a credential"
# A caller that has not moved: the whole point of `optional` during the move.
[ "$(code "${auth[@]}" "$plain/api/v1/volumes?limit=1")" = 200 ] || fail "plain: a caller that has not moved is refused"
# Another CA's server view: an unverifiable engine is not reached by a checking client.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/o.key" -out "$W/o.pem" -days 2 -subj /CN=other 2> /dev/null
[ "$(code --cacert "$W/o.pem" "$tls/api/v1/health")" = 000 ] || fail "a client trusting another CA reached it"
curl -sf --max-time 10 --cacert "$C/ca.crt" "${auth[@]}" "$tls/metrics" | grep -q '^stormblock_mgmt_plain_requests_total{' \
    || fail "no plain-request count on /metrics: the exit test of the move"
[ "$(code "http://127.0.0.1:$BOOT/api/v1/health")" = 200 ] || fail "boot port went away with TLS on"
echo "engine-tls: PASS (no pair = plain; pair = https + plain, no restart; client cert, token, count; boot port verbs only)"
