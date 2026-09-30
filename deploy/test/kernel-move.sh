#!/usr/bin/env bash
# A release's kernel is checked against the release before it (#56).
#
#   sc-build deploy/test/kernel-move.sh
#
# compose-release.py's previous_kernel against a stand-in engine whose
# releases are shaped like forge's (the build's `vmlinuz` entry with
# `kernel <uname -r>`, and the stale spec-labelled `kernel` entry every
# release up to 11.5x carries), kernel_move's refusals, and manifest_entries
# no longer adding that second entry.
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/kernel-move.XXXXXX")
trap 'kill $ENGINE_PID 2>/dev/null || true; rm -rf "$WORK"' EXIT
PORT=$((20000 + RANDOM % 20000))
cat > "$WORK/engine.py" << 'PY'
import http.server, json, sys
def rel(v, k):
    return {"version": v, "manifest": [
        {"kind": "kernel", "name": "vmlinuz", "provenance": f"kernel {k}.x86_64"},
        {"kind": "kernel", "name": "kernel", "version": "6.17.1-300.fc43", "provenance": "build/vmlinuz"}]}
R = {"11.28": rel("11.28", "6.17.1-300.fc43"), "11.29": rel("11.29", "7.2.5-100.fc43"),
     "11.9": {"version": "11.9", "manifest": []}}
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_GET(self):
        if self.path == "/api/v1/releases":
            body = {"items": [{"version": v} for v in R]}
        elif self.path.startswith("/api/v1/releases/"):
            body = {"release": R[self.path.rsplit("/", 1)[1]]}
        else:
            self.send_response(404); self.end_headers(); return
        b = json.dumps(body).encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
http.server.HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
PY
python3 "$WORK/engine.py" "$PORT" &
ENGINE_PID=$!
for _ in $(seq 50); do curl -s "http://127.0.0.1:$PORT/api/v1/releases" > /dev/null && break; sleep 0.1; done
mkdir -p "$WORK/root/build"
printf 'kernel\tvmlinuz\t%064d\t200\tkernel 7.2.5-100.fc43.x86_64\n' 2 > "$WORK/root/build/manifest.tsv"
printf 'initramfs\tinitramfs\t%064d\t100\tstormblock@1234567 kernel 7.2.5-100.fc43.x86_64\n' 1 >> "$WORK/root/build/manifest.tsv"
python3 - "http://127.0.0.1:$PORT" "$WORK/root" << 'PY'
import importlib.util, sys, tomllib
engine_url, root = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("compose", "deploy/compose-release.py")
c = importlib.util.module_from_spec(spec); spec.loader.exec_module(c)
fails = 0
def case(what, ok, detail=""):
    global fails
    print(f"   [{'ok' if ok else 'FAIL'}] {what}{': ' + str(detail) if detail else ''}")
    fails += not ok
def refused(f):
    try:
        return None, f()
    except RuntimeError as e:
        return str(e), None

e = c.Engine(engine_url)
p = c.previous_kernel(e, "11.30")
case("previous: 11.29's kernel from its build record, not the stale label", p == ("11.29", "7.2.5-100.fc43"), p)
p = c.previous_kernel(e, "11.29")
case("previous of 11.29: 11.28 (versions compared as numbers)", p == ("11.28", "6.17.1-300.fc43"), p)
case("no earlier release with a kernel", c.previous_kernel(e, "11.10") == (None, None))

err, line = refused(lambda: c.kernel_move("6.17.1-300.fc43", "11.29", "7.2.5-100.fc43", None))
case("the 11.30 downgrade, not asked for, is refused", err and "--kernel 6.17.1-300.fc43" in err, err)
err, line = refused(lambda: c.kernel_move("7.2.7-200.fc44", "11.29", "7.2.5-100.fc43", "7.2.7-200.fc44"))
case("a move named with --kernel is allowed", line and "as asked" in line, line or err)
err, line = refused(lambda: c.kernel_move("7.2.5-100.fc43", "11.29", "7.2.5-100.fc43", None))
case("the same kernel passes", line and "as 11.29" in line, line or err)
err, line = refused(lambda: c.kernel_move("7.2.5-100.fc43", "11.29", "7.2.5-100.fc43", "7.2.7-200.fc44"))
case("--kernel naming a kernel the build did not pack is refused", err and "packs 7.2.5" in err, err)
err, line = refused(lambda: c.kernel_move(None, "11.29", "7.2.5-100.fc43", None))
case("a build that recorded no kernel is refused", err and "no kernel" in err, err)
err, line = refused(lambda: c.kernel_move("7.2.5-100.fc43", None, None, None))
case("a first release passes and says so", line and "no earlier release" in line, line or err)

# The manifest carries one kernel entry, the build's.
c.BLOB_DIGESTS["build/vmlinuz"] = ("0" * 63 + "2", 200)
c.BLOB_DIGESTS["build/initramfs.img"] = ("0" * 63 + "1", 100)
m = c.manifest_entries(root, tomllib.load(open("deploy/image.toml", "rb")))
k = [x for x in m if x["kind"] == "kernel"]
case("one kernel entry in the manifest", len(k) == 1 and k[0]["name"] == "vmlinuz", k)
sys.exit(1 if fails else 0)
PY
echo "PASS: kernel-move"
