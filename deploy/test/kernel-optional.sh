#!/usr/bin/env bash
# deploy/node/kernel-optional.sh against a stand-in engine (#571).
#
#   sc-build deploy/test/kernel-optional.sh
#
# The stand-in answers POST /api/v1/kernel/optional as stormblock does and records
# what it was asked and with which token. busybox as on the node. BB and SCRIPT_PATH
# as boot-ok.sh's: the stage runs this with the golden's own busybox and PATH.
set -euo pipefail
cd "$(dirname "$0")/../.."
BB=${BB:-$(command -v busybox || true)}
[ -n "$BB" ] || { echo "SKIP: no busybox on this host"; exit 0; }
SCRIPT_PATH=${SCRIPT_PATH:-$PATH}
W=$(mktemp -d "${TMPDIR:-/tmp}/kopt.XXXXXX")
trap 'kill $ENGINE_PID 2>/dev/null || true; rm -rf "$W"' EXIT
echo "sekrit-token" > "$W/token"
cat > "$W/engine.py" << 'PY'
import http.server, json, sys
work = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        open(work + "/asked", "a").write(f'{self.path} {body["images"]} {self.headers.get("Authorization")}\n')
        mode = open(work + "/mode").read().strip()
        code = int(mode.split()[0]); state = mode.split()[1]
        out = {"images": [{"image": i, "state": state} for i in body["images"]]} if code < 300 else {"code": code, "error": state}
        b = json.dumps(out, separators=(",", ":")).encode()
        self.send_response(code); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
print(s.server_address[1], flush=True)
s.serve_forever()
PY
echo "200 present" > "$W/mode"
python3 -I "$W/engine.py" "$W" > "$W/port" &
ENGINE_PID=$!
for _ in $(seq 50); do [ -s "$W/port" ] && break; sleep 0.1; done
PORT=$(cat "$W/port")
fail() { echo "FAIL: kernel-optional: $*" >&2; exit 1; }
run() { # once, with the current manifest
    : > "$W/asked"
    PATH="$SCRIPT_PATH" KOPT_BUSYBOX="$BB" KOPT_MANIFEST="$W/m.toml" KOPT_ENGINE="http://127.0.0.1:$PORT" \
        KOPT_TOKEN="$W/token" KOPT_ONCE=1 "$BB" sh deploy/node/kernel-optional.sh > "$W/out" 2>&1 || fail "exited $?: $(cat "$W/out")"
    grep -q 'not found' "$W/out" && fail "a tool is missing: $(cat "$W/out")"
    return 0
}

rm -f "$W/m.toml"; run; [ ! -s "$W/asked" ] || fail "no manifest, yet it asked: $(cat "$W/asked")"
printf '[node]\nrole = "sno"\n' > "$W/m.toml"; run; [ ! -s "$W/asked" ] || fail "no [kernel], yet it asked"
printf '[kernel]\nversion = "gpu"\n[other]\noptional = ["gpu"]\n' > "$W/m.toml"; run
[ ! -s "$W/asked" ] || fail "optional in another section was taken: $(cat "$W/asked")"
printf '[kernel]\noptional = ["gpu"]\n' > "$W/m.toml"; run
grep -q "/api/v1/kernel/optional \['gpu'\] Bearer sekrit-token" "$W/asked" || fail "did not ask for gpu with the token: $(cat "$W/asked")"
grep -q 'gpu: the engine holds it' "$W/out" || fail "present not said: $(cat "$W/out")"
printf '[node]\nrole = "sno"\n\n[kernel]\noptional = [\n  "misc",\n  "gpu",\n]\n\n[network]\ntype = "gpu"\n' > "$W/m.toml"; run
[ "$(wc -l < "$W/asked")" = 2 ] || fail "a list over lines, two images: $(cat "$W/asked")"
printf '[kernel]\noptional = ["evil\\"]; rm"]\n' > "$W/m.toml"; run; [ ! -s "$W/asked" ] || fail "an unknown image was asked for: $(cat "$W/asked")"
# A comment names nothing (#1495): an empty list with `# gpu` after it, and a
# commented-out line inside a list.
printf '[kernel]\noptional = [] # gpu\n' > "$W/m.toml"; run; [ ! -s "$W/asked" ] || fail "a comment was taken for a request: $(cat "$W/asked")"
printf '[kernel]\noptional = [\n  # "gpu",\n  "misc",\n]\n' > "$W/m.toml"; run; grep -q "misc" "$W/asked" && ! grep -q "gpu" "$W/asked" || fail "a commented-out entry was asked for, or misc was not: $(cat "$W/asked")"
printf '[kernel]\noptional = ["gpu"]\n' > "$W/m.toml"
echo "202 pulling" > "$W/mode"; run; grep -q 'gpu: .*pulling' "$W/out" || fail "pulling not said: $(cat "$W/out")"
echo "409 no-enrolled-certificate" > "$W/mode"; run; grep -q 'gpu: ' "$W/out" || fail "a refusal not said: $(cat "$W/out")"

# As a task: holds it, then asks no more until the manifest changes.
echo "200 present" > "$W/mode"; : > "$W/asked"
PATH="$SCRIPT_PATH" KOPT_BUSYBOX="$BB" KOPT_MANIFEST="$W/m.toml" KOPT_ENGINE="http://127.0.0.1:$PORT" \
    KOPT_TOKEN="$W/token" KOPT_STEP=1 "$BB" sh deploy/node/kernel-optional.sh > "$W/out" 2>&1 &
T=$!
sleep 3.5
[ "$(wc -l < "$W/asked")" = 1 ] || { kill $T; fail "asked again after present: $(cat "$W/asked")"; }
printf '[kernel]\noptional = ["misc"]\n' > "$W/m.toml"
sleep 2.5
kill $T 2>/dev/null || true
grep -q "\['misc'\]" "$W/asked" || fail "a changed manifest was not asked for: $(cat "$W/asked")"
echo "PASS: kernel-optional ($BB): nothing to ask, sections, a list over lines, unknown names, comments (#1495), pulling, refused, stops once held, follows the manifest"
