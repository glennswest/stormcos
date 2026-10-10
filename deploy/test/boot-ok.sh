#!/usr/bin/env bash
# deploy/node/boot-ok.sh against a stand-in engine (#130).
#
#   sc-build deploy/test/boot-ok.sh
#
# The stand-in answers /api/v1/health and POST /api/v1/pallets/<id>/successful
# the way stormblock does, and records every request, so each case checks what
# the script asked for and not only what it printed. busybox as on the node.
set -euo pipefail
cd "$(dirname "$0")/../.."
BB=$(command -v busybox || true)
[ -n "$BB" ] || { echo "SKIP: no busybox on this host"; exit 0; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/boot-ok.XXXXXX")
trap 'kill $ENGINE_PID 2>/dev/null || true; rm -rf "$WORK"' EXIT

GUID=2d3e02c2-3a11-402c-aebb-02f18ca1f6e1
DISK=6a707593-689c-4216-bd20-be94b37739b6
echo "sekrit-token" > "$WORK/token"

# The stand-in. $WORK/mode says how the next POST is answered (200/404/401),
# $WORK/health the health answers to come.
cat > "$WORK/engine.py" << 'PY'
import http.server, json, os, sys
work = sys.argv[1]
def read(n, d):
    try: return open(os.path.join(work, n)).read().strip()
    except OSError: return d
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def rec(self):
        with open(os.path.join(work, "requests"), "a") as f:
            f.write(f"{self.command} {self.path} {self.headers.get('Authorization', '-')}\n")
    def answer(self, code, body):
        b = json.dumps(body).encode()
        self.send_response(code); self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def do_GET(self):
        self.rec()
        if self.path == "/api/v1/health":
            # $WORK/health: the answers to come, e.g. "bad ok bad ok ok"; then ok.
            seq = read("health", "").split()
            open(os.path.join(work, "health"), "w").write(" ".join(seq[1:]))
            if seq and seq[0] == "bad":
                return self.answer(503, {"status": "starting"})
            return self.answer(200, {"status": "ok", "auth": "required"})
        self.answer(404, {"error": "no route"})
    def do_POST(self):
        self.rec()
        n = int(self.headers.get("Content-Length", "0") or 0)
        self.rfile.read(n)
        if not self.path.endswith("/successful"):
            return self.answer(404, {"error": "no route"})
        if self.headers.get("Authorization") != "Bearer " + read("token", ""):
            return self.answer(401, {"error": "token required"})
        mode = int(read("mode", "200"))
        if mode == 200:
            return self.answer(200, {"id": self.path.split("/")[4], "successful": True, "tries_left": 0})
        self.answer(mode, {"error": f"pallet not found ({mode})"})
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(os.path.join(work, "port"), "w").write(str(s.server_address[1]))
s.serve_forever()
PY
python3 "$WORK/engine.py" "$WORK" & ENGINE_PID=$!
for _ in $(seq 50); do [ -s "$WORK/port" ] && break; sleep 0.1; done
PORT=$(cat "$WORK/port")

fail() { echo "FAIL: $*"; echo "--- requests"; cat "$WORK/requests" 2>/dev/null || true; exit 1; }
# run <case> <cmdline> -> sets OUT and RC
run() {
    : > "$WORK/requests"
    echo "$2" > "$WORK/cmdline"
    set +e
    OUT=$(BOOT_OK_ONESHOT=1 BOOT_OK_CMDLINE="$WORK/cmdline" BOOT_OK_ENGINE="http://127.0.0.1:$PORT" \
        BOOT_OK_TOKEN="$WORK/token.client" BOOT_OK_RUNDIR="$WORK/run" BOOT_OK_SETTLE=2 BOOT_OK_STEP=1 \
        "$BB" sh deploy/node/boot-ok.sh 2>&1)
    RC=$?
    set -e
    echo "   [$1] rc=$RC: $(tail -1 <<< "$OUT")"
}
posts() { grep -c '^POST ' "$WORK/requests" || true; }
CMD="console=ttyS0 root=/dev/ublkb0 rw stormuefi.pallet=$GUID stormuefi.disk=$DISK"
cp "$WORK/token" "$WORK/token.client"

echo "== boot-ok cases (busybox: $("$BB" | head -1 | cut -d' ' -f1-2))"

run "older loader" "console=ttyS0 root=/dev/ublkb0 rw"
[ "$RC" = 0 ] || fail "no stormuefi.pallet: want rc 0"
grep -q 'nothing to mark' <<< "$OUT" || fail "no stormuefi.pallet: not said"
[ "$(posts)" = 0 ] || fail "no stormuefi.pallet: it POSTed"
[ ! -s "$WORK/requests" ] || fail "no stormuefi.pallet: it asked the engine anything at all"

# stormuefi >= 0.8.1 drops its own words from a line they would overflow and
# still counts (#381): said as an error, never "nothing to mark".
run "pallet left out for length" "console=ttyS0 root=/dev/ublkb0 rw $(printf 'x%.0s' $(seq 1995))"
[ "$RC" = 0 ] || fail "dropped for length: want rc 0"
grep -q 'ERROR: no stormuefi.pallet= on a 20[0-9][0-9]-byte command line' <<< "$OUT" || fail "dropped for length: not said as an error: $OUT"
! grep -q 'nothing to mark' <<< "$OUT" || fail "dropped for length: called harmless"
[ "$(posts)" = 0 ] || fail "dropped for length: it POSTed"
run "pallet left out, newer loader" "console=ttyS0 root=/dev/ublkb0 rw stormuefi.version=0.11.0 stormuefi.disk=$GUID"
grep -q 'ERROR: no stormuefi.pallet=.*from a stormuefi that writes its own words' <<< "$OUT" || fail "newer loader without pallet: not said as an error: $OUT"

echo 200 > "$WORK/mode"
run "marked" "$CMD"
[ "$RC" = 0 ] || fail "200: want rc 0"
grep -q "^POST /api/v1/pallets/$GUID/successful Bearer sekrit-token$" "$WORK/requests" || fail "200: wrong POST or no token"
[ "$(posts)" = 1 ] || fail "200: want exactly one POST"
[ -e "$WORK/run/boot-ok.$GUID" ] || fail "200: no marker"
grep -q "marked pallet $GUID successful" <<< "$OUT" || fail "200: not said"

run "restart, same boot" "$CMD"
[ "$RC" = 0 ] || fail "marker: want rc 0"
[ ! -s "$WORK/requests" ] || fail "marker: it asked the engine again"
rm -rf "$WORK/run"

# SETTLE=2, STEP=1: two good answers in a row. A bad one in between starts
# the count again, so "ok bad ok ok" marks after the fourth check, not the third.
echo "bad bad ok bad ok ok" > "$WORK/health"; echo 200 > "$WORK/mode"
run "waits for health" "$CMD"
[ "$RC" = 0 ] || fail "health: want rc 0"
h=$(sed -n '/^POST /q;p' "$WORK/requests" | grep -c '^GET /api/v1/health')
[ "$h" = 6 ] || fail "health: marked after $h health checks; want 6 (the count restarts at every bad answer)"
rm -rf "$WORK/run"

echo 404 > "$WORK/mode"
run "network boot" "$CMD"
[ "$RC" = 0 ] || fail "404: want rc 0"
grep -q 'network boot' <<< "$OUT" || fail "404: not said"
[ -e "$WORK/run/boot-ok.$GUID" ] || fail "404: no marker"
rm -rf "$WORK/run"

echo wrong > "$WORK/token.client"; echo 200 > "$WORK/mode"
run "refused" "$CMD"
[ "$RC" = 1 ] || fail "401: want rc 1"
grep -q 'could not mark' <<< "$OUT" || fail "401: not said"
[ ! -e "$WORK/run/boot-ok.$GUID" ] || fail "401: left a marker, so it would never retry"

echo "PASS: boot-ok (8 cases)"
