#!/usr/bin/env bash
# deploy/test/identity-survives.sh against a stand-in apiserver and engine (#44).
#
#   sc-build deploy/test/identity-survives-test.sh
#
# The stand-in serves what the script reads: kube-root-ca.crt, namespaces,
# ServiceAccounts, TokenRequest, TokenReview, ConfigMaps and the engine's
# slabs. Between `record` and `compare` it simulates a reinstall that keeps
# identity, then each failure #44 names: a re-minted CA, a new signing key,
# the control gone, one slab where there were two.
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/identity.XXXXXX")
trap 'kill $PID 2>/dev/null || true; rm -rf "$WORK"' EXIT
PORT=$((20000 + RANDOM % 20000))
ca() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout /dev/null \
        -subj "/CN=$1" -days 1 -out "$WORK/$1.pem" 2>/dev/null; }
ca node-ca; ca other-ca
cp "$WORK/node-ca.pem" "$WORK/ca.pem"; echo key-1 > "$WORK/key"; echo "system data" > "$WORK/slabs"

cat > "$WORK/fake.py" << 'PY'
import http.server, json, os, sys
w, port = sys.argv[1], int(sys.argv[2])
cms = {}
def rd(n): return open(os.path.join(w, n)).read().strip()
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, body):
        b = json.dumps(body).encode(); self.send_response(code)
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def body(self):
        n = int(self.headers.get("Content-Length") or 0)
        return json.loads(self.rfile.read(n) or b"{}")
    def do_GET(self):
        p = self.path
        if p == "/api/v1/namespaces/default/configmaps/kube-root-ca.crt":
            return self.send(200, {"data": {"ca.crt": open(os.path.join(w, "ca.pem")).read()}})
        if p == "/api/v1/slabs":
            return self.send(200, {"items": [{"role": r} for r in rd("slabs").split()]})
        if p in cms and os.path.exists(os.path.join(w, "control-kept")):
            return self.send(200, cms[p])
        self.send(404, {"kind": "Status", "code": 404})
    def do_DELETE(self):
        cms.pop(self.path, None); self.send(200, {})
    def do_POST(self):
        p, b = self.path, self.body()
        if p.endswith("/token"):
            return self.send(201, {"status": {"token": "tok." + rd("key")}})
        if p == "/apis/authentication.k8s.io/v1/tokenreviews":
            ok = b["spec"]["token"] == "tok." + rd("key")
            return self.send(201, {"status": {"authenticated": ok,
                "user": {"username": "system:serviceaccount:stormcos-identity:identity-probe"} if ok else {}}})
        if p.endswith("/configmaps"):
            cms[p + "/" + b["metadata"]["name"]] = b
        self.send(201, b)
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
python3 "$WORK/fake.py" "$WORK" "$PORT" & PID=$!
for _ in $(seq 50); do curl -s "http://127.0.0.1:$PORT/api/v1/slabs" > /dev/null && break; sleep 0.1; done
export KUBE_API="http://127.0.0.1:$PORT" STORMBLOCK_ENGINE="http://127.0.0.1:$PORT"
S="$WORK/state.json"; T=deploy/test/identity-survives.sh
touch "$WORK/control-kept"

fails=0
expect() {  # what, want-rc, out
    if [ "$2" = "$3" ]; then echo "   [ok] $1"; else echo "   [FAIL] $1 (rc $3, want $2)"; echo "$4" | sed 's/^/        /'; fails=$((fails + 1)); fi
}
out=$(bash $T record node1 "$S" 2>&1); rc=$?
expect "record" 0 $rc "$out"
fp=$(openssl x509 -in "$WORK/node-ca.pem" -noout -fingerprint -sha256 | sed 's/^.*=//')
grep -q "$fp" <<< "$out" && echo "   [ok] record prints the CA fingerprint" || { echo "   [FAIL] no fingerprint: $out"; fails=$((fails + 1)); }
[ "$(stat -c %a "$S")" = 600 ] && echo "   [ok] state file is 0600 (it holds a token)" || { echo "   [FAIL] state mode"; fails=$((fails + 1)); }

set +e
out=$(bash $T compare node1 "$S" 2>&1); expect "a reinstall that kept identity passes" 0 $? "$out"
cp "$WORK/other-ca.pem" "$WORK/ca.pem"
out=$(bash $T compare node1 "$S" 2>&1); rc=$?; expect "a re-minted CA fails" 1 $rc "$out"
grep -q 'node CA changed' <<< "$out" || { echo "   [FAIL] no CA line"; fails=$((fails + 1)); }
cp "$WORK/node-ca.pem" "$WORK/ca.pem"; echo key-2 > "$WORK/key"
out=$(bash $T compare node1 "$S" 2>&1); rc=$?; expect "a new signing key fails" 1 $rc "$out"
grep -q 'signing key changed' <<< "$out" || { echo "   [FAIL] no key line"; fails=$((fails + 1)); }
echo key-1 > "$WORK/key"; rm "$WORK/control-kept"
out=$(bash $T compare node1 "$S" 2>&1); rc=$?; expect "the control gone fails" 1 $rc "$out"
grep -q 'control gone' <<< "$out" || { echo "   [FAIL] no control line"; fails=$((fails + 1)); }
touch "$WORK/control-kept"; echo "system" > "$WORK/slabs"
out=$(bash $T compare node1 "$S" 2>&1); rc=$?; expect "one slab where there were two fails" 1 $rc "$out"
set -e

[ "$fails" -eq 0 ] || { echo "FAIL: $fails case(s)"; exit 1; }
echo "PASS: identity-survives (8 cases)"
