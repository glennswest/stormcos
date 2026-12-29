#!/usr/bin/env bash
# stormd-log-limits.sh <golden root> <config in it> (#1842): the golden's stormd
# keeps only the last 3 finished runs of a process, under the [stormlog.file]
# this config ships. forge1's stormcert.toml had none, so stormd's defaults (10
# runs of each of ~60 one-shots) filled its log volume.
set -euo pipefail
root="$1"; conf="$2"
W=$(mktemp -d "${TMPDIR:-/tmp}/sdlog.XXXXXX")
pid=
fail() { echo "FAIL: stormd-log-limits: $*" >&2; [ -f "$W/stormd.log" ] && tail -n 20 "$W/stormd.log" >&2; ls -l "$W/log" >&2 || true; exit 1; }
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "${W:?}"' EXIT
mkdir -p "$W/log"
PORT=$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
python3 -I - "$conf" "$W" "$PORT" << 'PY' > "$W/config.toml" || fail "$(basename "$conf") has no log limits"
import json, sys, tomllib
conf, w, port = sys.argv[1:]
f = tomllib.load(open(conf, "rb")).get("stormlog", {}).get("file", {})
want = {"max_size_bytes": 8388608, "max_files": 3, "max_runs": 3}
if f != want: sys.exit(f"[stormlog.file] is {f}, not {want}")
print(f'''[general]
name = "log-limits"
log_dir = {json.dumps(w + "/log")}

[api]
bind = "127.0.0.1:{port}"

[[process]]
name = "mint"
command = "/bin/sh"
args = ["-c", "echo run; echo x >> {w}/runs"]
on_exit = "restart"
on_failure = "restart"

[stormlog.file]''')
for k, v in f.items(): print(f"{k} = {v}")
PY
"$root/stormd" --config "$W/config.toml" > "$W/stormd.log" 2>&1 &
pid=$!
runs() { [ -f "$W/runs" ] && wc -l < "$W/runs" || echo 0; }
for _ in $(seq 240); do [ "$(runs)" -ge 6 ] && break; kill -0 "$pid" 2>/dev/null || fail "stormd exited"; sleep 0.5; done
[ "$(runs)" -ge 6 ] || fail "only $(runs) runs in 120 s"
sleep 1
kept=$(find "$W/log" -name 'mint.*.exited.log' | wc -l)
[ "$kept" -ge 1 ] || fail "no finished run was kept: this stormd names them otherwise, so the limit was not tested"
[ "$kept" -le 3 ] || fail "$kept finished runs kept after $(runs), not 3"
echo "   $(basename "$conf"): $(runs) runs, $kept finished runs kept (#1842)"
