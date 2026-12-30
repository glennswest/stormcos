#!/usr/bin/env bash
# node-cpu.sh and check-metrics.sh's CPU lines against a stand-in scraper (#1834).
#
#   sc-build deploy/test/node-cpu-view.sh
#
# The stand-in answers as pvetest1 did: 4 cores pegged by five collectors of
# deleted pods. Then as a healthy node, and as one that does not answer.
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "FAIL: node-cpu-view: $*" >&2; exit 1; }
W=$(mktemp -d -p "$PWD"); SRV=
trap '[ -z "$SRV" ] || kill "$SRV" 2>/dev/null || true; rm -rf "$W"' EXIT
cat > "$W/prom.py" << 'PY'
import http.server, json, sys, urllib.parse
mode, port_file = sys.argv[1], sys.argv[2]
bad = mode == "pegged"
POD = "/stormpump/pods/besteffort/w1048576-"
def s(v, **m): return {"metric": m, "value": [0, str(v)]}
def answer(q):
    if "machine_cpu_cores" in q: return [s(4)]
    if "sum by (id, name)" in q:
        r = [s(.4, id="/stormpump"), s(.1, id="/stormpump/w1048576-0", **({} if bad else {"name": "stormblock"})), s(.2, id=POD + "27", name="ct-1")]
        return r + ([s(.35, id=POD + str(300 + i)) for i in range(5)] if bad else [s(.001, id=POD + "300")])
    if 'job="kubelet-cadvisor"' in q: return [s(1, id="ct-1", namespace="default", pod="web", container="nginx")]
    if "apiserver_request_total" in q: return [s(17, verb="create", resource="volumes", code="409")] if bad else []
    if "stormd_process" in q: return [s(.4, process="cadvisor")]
    if 'name=""' in q: return [s(1)] if bad else []
    if q.startswith("count("): return [s(1)]
    if 'id="/"' in q: return [s(3.9 if bad else .5)]
    return []
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        q = urllib.parse.parse_qs(u.query).get("query", [""])[0]
        d = {"groups": [] if bad else [{"rules": [{"name": "StormNodeCpuBusy"}]}]} if u.path.endswith("rules") else {"result": answer(q)}
        b = json.dumps({"status": "success", "data": d}, separators=(",", ":")).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
srv = http.server.ThreadingHTTPServer(("127.0.0.1", 9091), H)
open(port_file, "w").write("up")
srv.serve_forever()
PY
serve() {
    [ -z "$SRV" ] || { kill "$SRV"; wait "$SRV" 2>/dev/null || true; }
    rm -f "$W/up"; python3 -I "$W/prom.py" "$1" "$W/up" & SRV=$!
    for _ in $(seq 50); do [ -s "$W/up" ] && return; sleep 0.1; done
    fail "the stand-in did not start"
}
view() { rc=0; NODE=127.0.0.1 deploy/test/node-cpu.sh > "$W/out" 2>&1 || rc=$?; }
lines() { rc=0; NODE=127.0.0.1 FLAVOUR=flowsdn LEVELS='^node (CPU|services)' deploy/test/check-metrics.sh > "$W/out" 2>&1 || rc=$?; }
want() { grep -qE "$1" "$W/out" || { cat "$W/out"; fail "$2"; }; }

serve pegged
view; [ "$rc" = 1 ] || { cat "$W/out"; fail "a pegged node: exit $rc, not 1"; }
want 'BUSY: over 90% busy for 30 min \(98%\); 5 leftover' "the pegged node and its leftovers are not said"
want 'w1048576-304 +LEFTOVER' "a leftover is not named"
want 'default/web/nginx' "a pod's CPU has no pod"
want 'create volumes 409' "the refused loop is not shown"
if grep -qE '^ +[0-9.]+  /stormpump +' "$W/out"; then cat "$W/out"; fail "a parent cgroup is counted beside its children"; fi
lines; [ "$rc" = 1 ] || { cat "$W/out"; fail "check-metrics passed with no names and no alert"; }
want '^ok +node CPU ' "node CPU is not ok"
want '^MISSING +node services named .*without a name  \[rustkube-node#407\]' "unnamed services pass"
want '^MISSING +node CPU alert ' "a missing alert passes"
echo "   [ok] pvetest1's case: busy, five leftovers named, the 409 loop, exit 1"

serve healthy
view; [ "$rc" = 0 ] || { cat "$W/out"; fail "a healthy node: exit $rc"; }
lines; [ "$rc" = 0 ] || { cat "$W/out"; fail "check-metrics: a healthy node: exit $rc"; }
echo "   [ok] a healthy node passes, an idle leftover included"

kill "$SRV"; wait "$SRV" 2>/dev/null || true; SRV=
view; [ "$rc" = 2 ] || { cat "$W/out"; fail "no scraper: exit $rc, not 2"; }
lines; want '^MISSING +node services named .*no answer' "no answer reads as every service named"
echo "   [ok] a node that does not answer is not called healthy"
echo "PASS: node-cpu-view"
