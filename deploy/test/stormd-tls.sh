#!/usr/bin/env bash
# stormd-tls.sh <golden root> <config in it> (#371, stormd#32/#59/#71): the
# golden's stormd, stormcert-agent and [api], as the build user, with paths and
# port moved to this job's scratch. A first boot: the pair isn't there, and the
# mints that make it run under this very stormd.
#   - no pair: stormd stays up, its children run, nothing answers in the clear
#   - the mint runs: https answers with no restart, /healthz open
#   - no certificate: 401 on data paths and /metrics; a node-CA client pair: 200
#   - a certificate from another CA: refused, until forge's CA appears
set -euo pipefail
root="$1"; conf="$2"
W=$(mktemp -d "${TMPDIR:-/tmp}/sdtls.XXXXXX")
pid=
fail() { echo "FAIL: stormd-tls: $*" >&2; [ -f "$W/stormd.log" ] && tail -n 20 "$W/stormd.log" >&2; exit 1; }
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "${W:?}"' EXIT
PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
C="$W/stormcert"; F="$W/forge"; mkdir -p "$C" "$F" "$W/log"

python3 -I - "$root" "$conf" "$W" "$PORT" << 'PY' > "$W/config.toml" || fail "the golden's [api] does not name the node's pair and both client CAs"
import json, sys, tomllib
root, conf, w, port = sys.argv[1:]
c = tomllib.load(open(conf, "rb"))
api = c["api"]
want = {"tls_cert_file": "/data/stormcert/stormd.crt", "tls_key_file": "/data/stormcert/stormd.key",
        "client_ca_file": ["/data/stormcert/ca.crt", "/run/stormblock/forge/ca.crt"]}
bad = {k: api.get(k) for k, v in want.items() if api.get(k) != v}
if bad: sys.exit(f"[api] differs: {bad}")
def moved(a):
    return (a.replace("/data/stormcert", f"{w}/stormcert").replace("${NODE_NAME}", "stage-node")
             .replace("${NODE_IP}", "192.0.2.10"))
out = ['[general]', 'name = "stormd-tls"', f'log_dir = {json.dumps(w + "/log")}', '', '[api]',
       f'bind = "127.0.0.1:{port}"',
       f'tls_cert_file = {json.dumps(w + "/stormcert/stormd.crt")}',
       f'tls_key_file = {json.dumps(w + "/stormcert/stormd.key")}',
       f'client_ca_file = {json.dumps([w + "/stormcert/ca.crt", w + "/forge/ca.crt"])}', '']
agent = f"{root}/usr/bin/stormcert-agent"
procs = {p["name"]: p for p in c["process"]}
# Held back a moment by a child that stays up, so "no pair" is seen before the mint.
out += ['[[process]]', 'name = "worker"', 'command = "/bin/sleep"', 'args = ["600"]', 'on_failure = "ignore"', '']
for name in ["stormcert-serving-stormd", "stormcert-client-stormconsole"]:
    args = " ".join(json.dumps(moved(a)) for a in procs[name]["args"])
    cmd = f'until [ -e {w}/go ]; do sleep 0.2; done; exec {agent} {args}'
    out += ['[[process]]', f'name = "{name}"', 'command = "/bin/sh"', f'args = ["-c", {json.dumps(cmd)}]',
            'on_failure = "ignore"', 'on_exit = "stop"', '']
print("\n".join(out))
PY

"$root/stormd" --config "$W/config.toml" > "$W/stormd.log" 2>&1 &
pid=$!
S="https://127.0.0.1:$PORT"
code() { curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$@" || true; }

# No pair: up, its child running, the port bound, nothing answered either way.
for _ in $(seq 40); do grep -q 'worker\|TLS\|pair' "$W/stormd.log" && break; sleep 0.25; done
sleep 1
kill -0 "$pid" 2>/dev/null || fail "stormd exited with no pair on disk (stormd#71): the stormd input is older than 64c7080"
pgrep -P "$pid" -x sleep > /dev/null || fail "no pair: stormd did not start its processes"
[ "$(code "http://127.0.0.1:$PORT/healthz")" = 000 ] || fail "no pair: a plain request got an HTTP answer"
[ "$(code -k "$S/healthz")" = 000 ] || fail "no pair: https answered"
echo "   no pair: stormd up, processes running, nothing answers in the clear or over TLS"

# The mints, under this stormd.
touch "$W/go"
for _ in $(seq 120); do [ "$(code --cacert "$C/ca.crt" "$S/healthz")" = 200 ] && break; sleep 0.5; done
[ "$(code --cacert "$C/ca.crt" "$S/healthz")" = 200 ] || fail "the pair is minted, but https does not answer on /healthz, verified against the node CA"
kill -0 "$pid" 2>/dev/null || fail "stormd restarted"
[ "$(code "http://127.0.0.1:$PORT/healthz")" = 000 ] || fail "with the pair: a plain request got an HTTP answer"
echo "   the mint ran under this stormd: https verified against the node CA, 127.0.0.1 named, no restart, still no plain"

A=(--cacert "$C/ca.crt"); M=(--cert "$C/stormconsole-client.crt" --key "$C/stormconsole-client.key")
for _ in $(seq 40); do [ -s "$C/stormconsole-client.key" ] && break; sleep 0.25; done
for p in /api/v1/processes "/api/v1/logs?limit=1" /metrics; do
    [ "$(code "${A[@]}" "$S$p")" = 401 ] || fail "$p with no certificate: not 401"
done
for _ in $(seq 40); do [ "$(code "${A[@]}" "${M[@]}" "$S/api/v1/processes")" = 200 ] && break; sleep 0.25; done
for p in /api/v1/processes /metrics; do
    [ "$(code "${A[@]}" "${M[@]}" "$S$p")" = 200 ] || fail "$p with the console's node-CA pair: not 200"
done
curl -sf "${A[@]}" "${M[@]}" "$S/api/v1/processes" | grep -q worker || fail "the process list does not show the worker"
echo "   no certificate 401 on processes, logs, metrics; the console's pair 200"

# forge's CA: another CA fails the handshake until the file appears.
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/forge-ca.key" -out "$W/forge-ca.crt" -days 2 -subj /CN=forge-ca 2> /dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/f.key" -out "$W/f.csr" -subj /CN=stormcentral 2> /dev/null
printf 'extendedKeyUsage=clientAuth\n' > "$W/f.ext"
openssl x509 -req -in "$W/f.csr" -CA "$W/forge-ca.crt" -CAkey "$W/forge-ca.key" -CAcreateserial -days 2 -extfile "$W/f.ext" -out "$W/f.crt" 2> /dev/null
FM=(--cert "$W/f.crt" --key "$W/f.key")
[ "$(code "${A[@]}" "${FM[@]}" "$S/api/v1/processes")" = 000 ] || fail "a certificate from a CA not yet trusted got an answer"
cp "$W/forge-ca.crt" "$F/ca.crt"
for _ in $(seq 40); do [ "$(code "${A[@]}" "${FM[@]}" "$S/api/v1/processes")" = 200 ] && break; sleep 0.25; done
[ "$(code "${A[@]}" "${FM[@]}" "$S/api/v1/processes")" = 200 ] || fail "forge's CA appeared, but its client is not let in with no restart"
echo "   forge's CA: refused while absent, let in when it appears, no restart"
echo "stormd-tls: PASS"
