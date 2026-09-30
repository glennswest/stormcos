#!/usr/bin/env bash
# The release scripts send the engine's token (#89, stormblock#107).
#
#   sc-build deploy/test/engine-token.sh
#
# A stand-in engine that, like stormblock v17, answers 401 to anything but
# /api/v1/health without `Authorization: Bearer <token>`, and records what
# each request carried. Each client's own code is run against it:
# compose-release.py's Engine and set_boothost (boothost.py uses the same
# Engine), scripts/_release_meta.py's engine_get (which-release.py,
# release-notes.py), build-goldens.sh's gv_api, and publish-to-forge.sh's http.
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/engine-token.XXXXXX")
trap 'kill $ENGINE_PID 2>/dev/null || true; rm -rf "$WORK"' EXIT
TOKEN=sekrit-engine-token
PORT=$((20000 + RANDOM % 20000))

cat > "$WORK/engine.py" << 'PY'
import http.server, json, os, sys
work, token, port = sys.argv[1], sys.argv[2], int(sys.argv[3])
synonyms = {}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def answer(self, code, body):
        b = json.dumps(body).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def handle_any(self):
        auth = self.headers.get("Authorization", "-")
        with open(os.path.join(work, "requests"), "a") as f:
            f.write(f"{self.command} {self.path} {auth}\n")
        n = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(n) if n else b""
        if self.path == "/api/v1/health":
            return self.answer(200, {"status": "ok"})
        if auth != f"Bearer {token}":
            return self.answer(401, {"error": "unauthorized"})
        if self.path == "/api/v1/volumes":
            return self.answer(200, {"items": [{"id": "v1", "name": "rel-vol"}]})
        if self.path.startswith("/api/v1/synonyms/boothost/"):
            if self.command == "PUT":
                synonyms[self.path] = json.loads(body)
            return self.answer(200, synonyms.get(self.path, {}))
        if self.path == "/api/v1/releases":
            return self.answer(200, {"items": []})
        return self.answer(404, {"error": "no such path"})
    do_GET = do_POST = do_PUT = do_DELETE = handle_any
http.server.HTTPServer(("127.0.0.1", port), H).serve_forever()
PY
python3 "$WORK/engine.py" "$WORK" "$TOKEN" "$PORT" &
ENGINE_PID=$!
ENGINE="http://127.0.0.1:$PORT"
for _ in $(seq 50); do curl -sf "$ENGINE/api/v1/health" > /dev/null && break; sleep 0.1; done

fails=0
ok()   { echo "   [ok] $*"; }
bad()  { echo "   [FAIL] $*"; fails=$((fails + 1)); }
# The last request the engine saw carried the token.
sent() { tail -1 "$WORK/requests" | grep -q "Bearer $TOKEN\$"; }
echo "$TOKEN" > "$WORK/token"
# Nothing on this host may answer for the defaults, or the no-token case lies.
defaults_absent() { [ ! -e /etc/stormblock/api_token ] && [ ! -e /var/lib/stormblock/api_token ]; }

# 1. compose-release.py's Engine, from $STORMBLOCK_API_TOKEN and from a file.
py_engine() {
    python3 - "$ENGINE" << 'PY'
import importlib.util, sys
spec = importlib.util.spec_from_file_location("compose", "deploy/compose-release.py")
c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
e = c.Engine(sys.argv[1])
print(e.volume_named("rel-vol")["id"])
PY
}
unset STORMBLOCK_API_TOKEN STORMBLOCK_TOKEN_FILE
out=$(STORMBLOCK_API_TOKEN="$TOKEN" py_engine 2>&1) \
    && [ "$out" = v1 ] && sent && ok "compose Engine: \$STORMBLOCK_API_TOKEN" || bad "compose Engine, env: $out"
out=$(STORMBLOCK_TOKEN_FILE="$WORK/token" py_engine 2>&1) \
    && [ "$out" = v1 ] && sent && ok "compose Engine: \$STORMBLOCK_TOKEN_FILE" || bad "compose Engine, file: $out"
if defaults_absent; then
    out=$(py_engine 2>&1 || true)
    grep -q '401.*STORMBLOCK_API_TOKEN' <<< "$out" && tail -1 "$WORK/requests" | grep -q ' -$' \
        && ok "compose Engine: no token → no header, and a 401 that says where to put one" || bad "compose Engine, none: $out"
else
    echo "   [skip] no-token case: this host has a default token file"
fi

# 2. set_boothost: the PUT and its read-back both carry it.
out=$(STORMBLOCK_API_TOKEN="$TOKEN" python3 - "$ENGINE" << 'PY' 2>&1
import importlib.util, sys
spec = importlib.util.spec_from_file_location("compose", "deploy/compose-release.py")
c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
c.set_boothost(c.Engine(sys.argv[1]), "TESTTAG", "rel-vol", "11.99", deadline_s=10)
PY
) && [ "$(grep -c "boothost/TESTTAG Bearer $TOKEN\$" "$WORK/requests")" -ge 2 ] \
    && ok "set_boothost: PUT and read-back" || bad "set_boothost: $out"

# 3. _release_meta.engine_get (which-release.py, release-notes.py).
out=$(env -u STORMBLOCK_API_TOKEN STORMBLOCK_TOKEN_FILE="$WORK/token" python3 - "$ENGINE" << 'PY' 2>&1
import sys
sys.path.insert(0, "scripts")
from _release_meta import engine_get
print(len(engine_get(sys.argv[1], "/releases")["items"]))
PY
) && [ "$out" = 0 ] && sent && ok "scripts engine_get: \$STORMBLOCK_TOKEN_FILE" || bad "engine_get: $out"
out=$(STORMBLOCK_API_TOKEN="$TOKEN" STORMBLOCK_ENGINE="$ENGINE" python3 scripts/which-release.py --help 2>&1 >/dev/null; echo rc=$?)
grep -q 'rc=0' <<< "$out" && ok "which-release.py imports" || bad "which-release.py: $out"

# 4. build-goldens.sh's gv_api, lifted from the script as it is.
defs=$(sed -n '/^engine_token() {/,/^}/p; /^gv_api() {/,/^}/p' deploy/build-goldens.sh)
[ -n "$defs" ] || bad "gv_api/engine_token not found in build-goldens.sh"
out=$(env -u STORMBLOCK_API_TOKEN STORMBLOCK_TOKEN_FILE="$WORK/token" GOLDEN_ENGINE="$ENGINE" \
      bash -c "set -euo pipefail; $defs; gv_api GET /volumes" 2>&1) \
    && grep -q rel-vol <<< "$out" && sent && ok "build-goldens gv_api: GET" || bad "gv_api GET: $out"
out=$(STORMBLOCK_API_TOKEN="$TOKEN" GOLDEN_ENGINE="$ENGINE" \
      bash -c "set -euo pipefail; $defs; gv_api PUT /synonyms/boothost/GV '{\"label\":\"x\"}'" 2>&1) \
    && sent && ok "build-goldens gv_api: with a body" || bad "gv_api PUT: $out"

if defaults_absent; then
    out=$(GOLDEN_ENGINE="$ENGINE" bash -c "set -euo pipefail; $defs; gv_api GET /health" 2>&1) \
        && grep -q ok <<< "$out" && tail -1 "$WORK/requests" | grep -q ' -$' \
        && ok "build-goldens gv_api: no token → no header (an open engine, as forge is today)" || bad "gv_api, none: $out"
fi

# 5. publish-to-forge.sh's http(): its engine calls carry the token, others not.
awk '/^def engine_token\(\):/,/^def head_ok/' deploy/publish-to-forge.sh | sed '$d' > "$WORK/pub.py"
[ -s "$WORK/pub.py" ] || bad "publish-to-forge.sh: engine_token/http not found"
out=$(STORMBLOCK_API_TOKEN="$TOKEN" python3 - "$WORK/pub.py" "$ENGINE" << 'PY' 2>&1
import sys, urllib.request
g = {"urllib": urllib}; exec(open(sys.argv[1]).read(), g)
e = sys.argv[2]
status, _ = g["http"]("GET", f"{e}/api/v1/volumes", auth=True); print(status)
try:
    g["http"]("GET", f"{e}/api/v1/releases")
except Exception as x:
    print("unauth", getattr(x, "code", x))
PY
)
[ "$(head -1 <<< "$out")" = 200 ] && grep -q 'unauth 401' <<< "$out" \
    && ok "publish-to-forge http: auth=True sends it, the registry calls do not" || bad "publish http: $out"

# The token is never on a command line.
if grep -n 'Bearer' deploy/build-goldens.sh | grep -v 'printf' | grep -qv '^\s*[0-9]*:\s*#'; then
    bad "build-goldens.sh puts the token somewhere other than curl's stdin config"
else
    ok "build-goldens.sh passes the token on curl's stdin, never argv"
fi

[ "$fails" -eq 0 ] || { echo "FAIL: $fails case(s)"; exit 1; }
echo "PASS: engine-token"
