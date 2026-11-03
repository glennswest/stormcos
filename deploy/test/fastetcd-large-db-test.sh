#!/usr/bin/env bash
# fastetcd-large-db-test.sh — fastetcd-large-db.sh against a stand-in apiserver
# and metrics endpoint (#523): fill stops once the store's in-use bytes reach
# the target, a second fill adds nothing, size reads the gauge, clean deletes,
# an apiserver refusal fails the fill.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
work=$(mktemp -d "${TMPDIR:-/tmp}/fe523t.XXXXXX")
cat > "$work/stand-in.py" << 'PY'
import http.server, json, sys, threading
store = {}            # name -> bytes
ns = set()
refuse = {"on": False}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def reply(self, code, body=b"{}"):
        self.send_response(code); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        if self.path == "/metrics":
            n = sum(store.values())
            self.reply(200, f"# TYPE x gauge\netcd_mvcc_db_total_size_in_bytes {n + 4096}\netcd_mvcc_db_total_size_in_use_in_bytes {n}\n".encode())
        elif self.path == "/refuse":
            refuse["on"] = True; self.reply(200)
        else: self.reply(404)
    def do_POST(self):
        body = self.rfile.read(int(self.headers["Content-Length"]))
        o = json.loads(body)
        if self.path == "/api/v1/namespaces":
            name = o["metadata"]["name"]
            self.reply(409 if name in ns else 201); ns.add(name); return
        if refuse["on"]: return self.reply(403)
        name = o["metadata"]["namespace"] + "/" + o["metadata"]["name"]
        if name in store: return self.reply(409)
        store[name] = len(body); self.reply(201)
    def do_DELETE(self):
        ns.discard(self.path.rsplit("/", 1)[1]); store.clear(); self.reply(200)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
python3 -I "$work/stand-in.py" > "$work/port" &
pid=$!
trap 'kill $pid 2>/dev/null; rm -rf "$work"' EXIT
for _ in $(seq 50); do [ -s "$work/port" ] && break; sleep 0.1; done
port=$(cat "$work/port")
export KUBE_API="http://127.0.0.1:$port" ETCD_METRICS="http://127.0.0.1:$port/metrics" CM_KIB=64
fail() { echo "FAIL: $*" >&2; exit 1; }
run() { "$here/fastetcd-large-db.sh" "$@"; }

out=$(run fill stand-in 2) || fail "fill: $out"
grep -q 'the store holds >= 2 MiB in use' <<< "$out" || fail "fill did not reach 2 MiB: $out"
made=$(sed -n 's/^filled: \([0-9]*\) new.*/\1/p' <<< "$out")
# 64 KiB each, 2 MiB: 32 objects, overshooting by at most one check (16).
[ "$made" -ge 32 ] && [ "$made" -le 48 ] || fail "fill made $made ConfigMaps for 2 MiB at 64 KiB"
out=$(run fill stand-in 2) || fail "second fill: $out"
grep -q '^filled: 0 new' <<< "$out" || fail "a second fill to the same size added objects: $out"
run size stand-in | grep -q 'in use [0-9]* bytes (2 MiB)' || fail "size: $(run size stand-in)"
run clean stand-in | grep -q 'deleted (HTTP 200)' || fail "clean"
curl -s "http://127.0.0.1:$port/refuse" >/dev/null
if out=$(run fill stand-in 1 2>&1); then fail "fill passed against an apiserver that refuses: $out"; fi
grep -q 'HTTP 403' <<< "$out" || fail "refusal not named: $out"
echo "fastetcd-large-db: PASS (fill to target, idempotent, size, clean, refusal)"
