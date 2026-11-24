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
# BB and SCRIPT_PATH (#587): the stormpump stage runs this with the golden's
# own busybox and a PATH of only what the golden carries, so a tool the script
# calls bare, which PID 1's root does not have, is "not found" here too.
BB=${BB:-$(command -v busybox || true)}
[ -n "$BB" ] || { echo "SKIP: no busybox on this host"; exit 0; }
SCRIPT_PATH=${SCRIPT_PATH:-$PATH}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/boot-ok.XXXXXX")
TLS_PID=
trap 'kill $ENGINE_PID $TLS_PID 2>/dev/null || true; rm -rf "$WORK"' EXIT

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
        # GET /api/v1/pallets/<id>: $WORK/listed says the engine has it.
        if self.path.startswith("/api/v1/pallets/") and read("listed", "") == "1":
            return self.answer(200, {"id": self.path.split("/")[4]})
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
portfile = "port"
if len(sys.argv) > 3:
    # The same engine over TLS (#1546): argv 2 and 3 are its pair.
    import ssl
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[2], sys.argv[3])
    s.socket = c.wrap_socket(s.socket, server_side=True); portfile = "tlsport"
open(os.path.join(work, portfile), "w").write(str(s.server_address[1]))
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
    OUT=$(PATH="$SCRIPT_PATH" BOOT_OK_BUSYBOX="$BB" BOOT_OK_ONESHOT=1 BOOT_OK_CMDLINE="$WORK/cmdline" BOOT_OK_ENGINE_PLAIN="http://127.0.0.1:$PORT" \
        BOOT_OK_ENGINE="https://127.0.0.1:${TLSPORT:-1}" BOOT_OK_CA="${CA_FILE:-$WORK/no-ca}" BOOT_OK_REQUEST="${REQUEST_BIN:-$WORK/no-request}" \
        BOOT_OK_TOKEN="$WORK/token.client" BOOT_OK_RUNDIR="$WORK/run" BOOT_OK_SETTLE="${SETTLE:-2}" BOOT_OK_STEP=1 \
        BOOT_OK_HEALTHD="$WORK/healthd" BOOT_OK_MODULES="${MODULES_DIR:-$WORK/modules}" BOOT_OK_HANDOVER="$WORK/handover.json" \
        "$BB" sh deploy/node/boot-ok.sh 2>&1)
    RC=$?
    set -e
    echo "   [$1] rc=$RC: $(tail -1 <<< "$OUT")"
    ! grep -q 'not found' <<< "$OUT" || fail "$1: a tool the script calls is not there (#587): $(grep 'not found' <<< "$OUT")"
}
posts() { grep -c '^POST ' "$WORK/requests" || true; }
CMD="console=ttyS0 root=/dev/ublkb0 rw stormuefi.pallet=$GUID stormuefi.disk=$DISK"
cp "$WORK/token" "$WORK/token.client"
# The running kernel's modules, as on a node whose kernel is its release's.
mkdir -p "$WORK/modules/$("$BB" uname -r)"; : > "$WORK/modules/$("$BB" uname -r)/modules.dep"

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
grep -q "no node CA at .* the engine is asked in plain" <<< "$OUT" || fail "200 without a CA: the plain way is not said: $OUT"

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

# #584: marked as soon as the engine is healthy and the apiserver answers, as
# stormd's state files say (keys in serde's order, not ours), whatever the
# fallback settle; a stalled apiserver is not an answer.
mkdir -p "$WORK/healthd"
SETTLE=100
api_state() {  # <file> <process> <api> <state>
    printf '{"updated":"2026-10-14T19:00:00Z","items":[{"api":"readyz","process":"stormcert","state":"healthy","url":"https://127.0.0.1:9098/readyz"},{"api":"%s","last_error":null,"process":"%s","state":"%s","url":"https://127.0.0.1:6443/x"}]}' \
        "$3" "$2" "$4" > "$WORK/healthd/$1"
}
for c in "rustkube-apiserver.json apiserver namespace-default healthy" \
         "stormcert.json stormcert apiserver-namespace-default slow" \
         "rustkube-node.json kubelet pods healthy"; do
    set -- $c
    rm -f "$WORK/healthd"/*; api_state "$@"
    echo "bad ok" > "$WORK/health"; echo 200 > "$WORK/mode"
    run "apiserver answers ($1 $3 $4)" "$CMD"
    [ "$RC" = 0 ] || fail "$1: want rc 0"
    h=$(sed -n '/^POST /q;p' "$WORK/requests" | grep -c '^GET /api/v1/health')
    [ "$h" = 2 ] && [ "$(posts)" = 1 ] || fail "$1 $3 $4: marked after $h health checks, $(posts) POST(s); want 2 and 1 (at the first healthy engine with the apiserver answering)"
    grep -q 'the engine is healthy and the apiserver answers' <<< "$OUT" || fail "$1: the reason not said: $OUT"
    rm -rf "$WORK/run"
done
# Stalled, or the kubelet's process name on another API: not an answer.
rm -f "$WORK/healthd"/*; api_state rustkube-apiserver.json apiserver namespace-default stalled
api_state other.json stormcert pods healthy
SETTLE=3; echo "" > "$WORK/health"
run "apiserver stalled: the fallback" "$CMD"
h=$(sed -n '/^POST /q;p' "$WORK/requests" | grep -c '^GET /api/v1/health')
[ "$h" = 3 ] || fail "stalled apiserver: marked after $h health checks; want 3 (the engine-health fallback)"
grep -q '3s of engine health, no apiserver answer seen' <<< "$OUT" || fail "stalled: the fallback not said: $OUT"
rm -rf "$WORK/run"
# The engine down: never marked on the apiserver alone.
rm -f "$WORK/healthd"/*; api_state rustkube-apiserver.json apiserver namespace-default healthy
SETTLE=2; echo "bad bad bad ok" > "$WORK/health"
run "engine down first" "$CMD"
h=$(sed -n '/^POST /q;p' "$WORK/requests" | grep -c '^GET /api/v1/health')
[ "$h" = 4 ] || fail "engine down: marked after $h health checks; want 4 (not before the engine answers)"
rm -rf "$WORK/run" "$WORK/healthd"; SETTLE=2

echo 404 > "$WORK/mode"
run "network boot" "$CMD"
[ "$RC" = 0 ] || fail "404: want rc 0"
grep -q 'network boot' <<< "$OUT" || fail "404: not said"
[ -e "$WORK/run/boot-ok.$GUID" ] || fail "404: no marker"
! grep -q 'ERROR' <<< "$OUT" || fail "404, not listed: called an error: $OUT"
rm -rf "$WORK/run"

# #828, stormblock#552: 404 to the mark, but the engine lists the pallet. A local
# disk the engine cannot mark, not a network boot.
echo 1 > "$WORK/listed"
run "listed, not markable" "$CMD"
[ "$RC" = 0 ] || fail "listed: want rc 0"
grep -q "ERROR: the engine lists pallet $GUID but answers 404" <<< "$OUT" || fail "listed: not said as an error: $OUT"
! grep -q 'network boot' <<< "$OUT" || fail "listed: called a network boot: $OUT"
grep -q "^GET /api/v1/pallets/$GUID Bearer sekrit-token$" "$WORK/requests" || fail "listed: did not ask the engine with its token"
[ -e "$WORK/run/boot-ok.$GUID" ] || fail "listed: no marker, so it would ask again all boot"
rm -rf "$WORK/run"

# The same on local slabs: still the error (the record's shape is stormblock's
# to_vec_pretty, with a remote device elsewhere in it, which must not count).
cat > "$WORK/handover.json" <<'J'
{
  "slabs": [
    "/dev/sda"
  ],
  "devices": [ { "dev_id": 0, "name": "x", "uri": "nvme-tcp://elsewhere" } ]
}
J
run "listed, local slabs" "$CMD"
grep -q "ERROR: the engine lists pallet $GUID but answers 404" <<< "$OUT" || fail "local slabs: not said as an error: $OUT"
rm -rf "$WORK/run"

# A network boot lists its clone too (12.64's first boot on pvetest1, a false
# ERROR on every install): nothing to mark, and no error.
cat > "$WORK/handover.json" <<'J'
{
  "slabs": [
    "nvme-tcp://192.0.2.1:4420/nqn.x:host:y?nsid=1"
  ],
  "devices": []
}
J
run "listed, remote slabs" "$CMD"
[ "$RC" = 0 ] || fail "remote slabs: want rc 0"
grep -q 'network boot' <<< "$OUT" || fail "remote slabs: not said: $OUT"
! grep -q 'ERROR' <<< "$OUT" || fail "remote slabs: called an error: $OUT"
[ -e "$WORK/run/boot-ok.$GUID" ] || fail "remote slabs: no marker"
rm -rf "$WORK/run" "$WORK/listed" "$WORK/handover.json"

# #828: a kernel from another release's pallet, under this release's modules.
# The engine and the apiserver answer on such a boot, so only this stops the
# wrong kernel being proven. Nothing is asked of the engine at all.
mkdir -p "$WORK/other/7.2.10-200.fc44.x86_64"; echo 200 > "$WORK/mode"
MODULES_DIR="$WORK/other" run "kernel without modules" "$CMD"
[ "$RC" = 0 ] || fail "no modules: want rc 0"
grep -q "ERROR: kernel $("$BB" uname -r) has no modules on this node (the modules volume has: 7.2.10-200.fc44.x86_64 )" <<< "$OUT" \
    || fail "no modules: not said, or not naming what the volume has: $OUT"
[ ! -s "$WORK/requests" ] || fail "no modules: it asked the engine anything at all"
[ ! -e "$WORK/run/boot-ok.$GUID" ] || fail "no modules: left a marker"
! grep -q 'marked pallet' <<< "$OUT" || fail "no modules: marked the wrong kernel"
MODULES_DIR="$WORK/no-such-dir" run "no modules volume at all" "$CMD"
grep -q "has no modules on this node (the modules volume has: nothing)" <<< "$OUT" || fail "no volume: not said: $OUT"
[ ! -s "$WORK/requests" ] || fail "no volume: it asked the engine"

echo wrong > "$WORK/token.client"; echo 200 > "$WORK/mode"
run "refused" "$CMD"
[ "$RC" = 1 ] || fail "401: want rc 1"
grep -q 'could not mark' <<< "$OUT" || fail "401: not said"
[ ! -e "$WORK/run/boot-ok.$GUID" ] || fail "401: left a marker, so it would never retry"

# Over TLS (#1546, stormpump#318): the stormpump binary's --request, verified
# against the node CA. REQUEST_BIN is the stormpump golden's own sbin/init
# (stage-build.sh); without one these cases are skipped and say so.
n=16
# The probe's output is captured first: --request with no URL exits 2, and
# under pipefail a pipe into grep would read that as "no such verb".
probe=
[ -n "${REQUEST_BIN:-}" ] && probe=$("$REQUEST_BIN" --request 2>&1 || true)
if grep -q 'usage' <<< "$probe"; then
    T="$WORK/tls"; mkdir -p "$T"
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/ca.key" -out "$T/ca.crt" -days 2 -subj /CN=node-ca 2>/dev/null
    openssl req -newkey rsa:2048 -nodes -keyout "$T/s.key" -out "$T/s.csr" -subj /CN=127.0.0.1 2>/dev/null
    printf 'subjectAltName=IP:127.0.0.1\n' > "$T/s.ext"
    openssl x509 -req -in "$T/s.csr" -CA "$T/ca.crt" -CAkey "$T/ca.key" -CAcreateserial -days 2 -extfile "$T/s.ext" -out "$T/s.crt" 2>/dev/null
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$T/other.key" -out "$T/other.crt" -days 2 -subj /CN=other-ca 2>/dev/null
    python3 "$WORK/engine.py" "$WORK" "$T/s.crt" "$T/s.key" & TLS_PID=$!
    for _ in $(seq 50); do [ -s "$WORK/tlsport" ] && break; sleep 0.1; done
    TLSPORT=$(cat "$WORK/tlsport")
    cp "$WORK/token" "$WORK/token.client"; echo 200 > "$WORK/mode"; : > "$WORK/health"; rm -rf "$WORK/run"
    kill -STOP "$ENGINE_PID"   # the plain engine answers nothing now: only https can mark
    CA_FILE="$T/ca.crt" run "https, node CA" "$CMD"
    [ "$RC" = 0 ] || fail "https: want rc 0: $OUT"
    grep -q "the engine is asked at https://127.0.0.1:$TLSPORT, verified against $T/ca.crt" <<< "$OUT" || fail "https: the way is not said: $OUT"
    grep -q "^POST /api/v1/pallets/$GUID/successful Bearer sekrit-token$" "$WORK/requests" || fail "https: wrong POST or no token over TLS"
    [ -e "$WORK/run/boot-ok.$GUID" ] || fail "https: no marker"
    rm -rf "$WORK/run"
    echo 404 > "$WORK/mode"; echo 1 > "$WORK/listed"
    CA_FILE="$T/ca.crt" run "https, 404 on a listed pallet" "$CMD"
    grep -q "ERROR: the engine lists pallet $GUID but answers 404" <<< "$OUT" || fail "https 404: the listed case is not told apart (exit 22): $OUT"
    rm -rf "$WORK/run" "$WORK/listed"; echo 200 > "$WORK/mode"
    echo wrong > "$WORK/token.client"
    CA_FILE="$T/ca.crt" run "https, token refused" "$CMD"
    [ "$RC" = 1 ] || fail "https 401: want rc 1"
    [ ! -e "$WORK/run/boot-ok.$GUID" ] || fail "https 401: left a marker"
    cp "$WORK/token" "$WORK/token.client"; : > "$WORK/requests"
    # Another CA: the health check never passes, so nothing is ever marked.
    set +e
    OUT=$(timeout 8 env PATH="$SCRIPT_PATH" BOOT_OK_BUSYBOX="$BB" BOOT_OK_ONESHOT=1 BOOT_OK_CMDLINE="$WORK/cmdline" BOOT_OK_ENGINE_PLAIN="http://127.0.0.1:$PORT" \
        BOOT_OK_ENGINE="https://127.0.0.1:$TLSPORT" BOOT_OK_CA="$T/other.crt" BOOT_OK_REQUEST="$REQUEST_BIN" BOOT_OK_TOKEN="$WORK/token.client" \
        BOOT_OK_RUNDIR="$WORK/run" BOOT_OK_SETTLE=2 BOOT_OK_STEP=1 BOOT_OK_HEALTHD="$WORK/healthd" BOOT_OK_MODULES="$WORK/modules" \
        BOOT_OK_HANDOVER="$WORK/handover.json" "$BB" sh deploy/node/boot-ok.sh 2>&1)
    set -e
    echo "   [https, another CA] stopped after 8 s: $(tail -1 <<< "$OUT")"
    [ "$(posts)" = 0 ] || fail "another CA: a POST reached the engine"
    [ ! -e "$WORK/run/boot-ok.$GUID" ] || fail "another CA: marked"
    kill -CONT "$ENGINE_PID"
    n=$((n + 4))
    echo "   over TLS: marked with the node CA, a listed 404 told apart, a refused token unmarked, another CA never marks"
else
    echo "   SKIP the TLS cases: no REQUEST_BIN with --request (the stormpump stage runs them with its own sbin/init)"
fi
echo "PASS: boot-ok ($n cases)"
