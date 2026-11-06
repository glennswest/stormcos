#!/usr/bin/env bash
# vip-san.sh <golden root> (#362): the image's own stormd runs its own
# stormcert-init, as a node does. With no CLUSTER_VIP the apiserver's certificate
# names what it did, and with one (env.d/stormcert on a master) it names the VIP
# too, on the next start of the spec.
set -euo pipefail
root="$1"
W=$(mktemp -d "${TMPDIR:-/tmp}/vip.XXXXXX")
pid=
fail() { echo "FAIL: vip-san: $*" >&2; [ -f "$W/stormd.log" ] && tail -n 15 "$W/stormd.log" >&2; exit 1; }
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "${W:?}"' EXIT
mkdir -p "$W/stormcert" "$W/log"
python3 -I - "$root" "$W" > "$W/config.toml" << 'PY' || fail "no stormcert-init with \${CLUSTER_VIP} and its env_default in the golden"
import json, sys, tomllib
root, w = sys.argv[1:]
p = {x["name"]: x for x in tomllib.load(open(root + "/etc/stormd/stormcert.toml", "rb"))["process"]}["stormcert-init"]
assert p.get("env_default") == {"CLUSTER_VIP": ""}, p
ip = p["args"][p["args"].index("--ip") + 1]
assert ip.endswith(",${CLUSTER_VIP}"), ip
args = [a.replace("/data/stormcert", w + "/stormcert") for a in p["args"]]
print(f'''[general]
name = "vip-san"
log_dir = {json.dumps(w + "/log")}

[api]
bind = "127.0.0.1:0"

[[process]]
name = "stormcert-init"
command = {json.dumps(root + "/usr/bin/stormcert-agent")}
args = {json.dumps(args)}
env_default = {{ CLUSTER_VIP = "" }}
on_failure = "fail"
on_exit = "stop"
''')
PY
run() { # wait for a certificate newer than the marker
    "$root/stormd" --config "$W/config.toml" > "$W/stormd.log" 2>&1 &
    pid=$!
    for _ in $(seq 60); do grep -q 'exited cleanly' "$W/stormd.log" && break; grep -qiE 'exited with|failed' "$W/stormd.log" && break; sleep 0.25; done
    kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; pid=
    [ -s "$W/stormcert/apiserver.crt" ] || fail "no apiserver.crt: $1"
    openssl x509 -in "$W/stormcert/apiserver.crt" -noout -ext subjectAltName
}
env -u CLUSTER_VIP true
san=$(env -u CLUSTER_VIP bash -c "$(declare -f run fail); root='$root' W='$W' pid=; run 'with no VIP'") || fail "with no VIP: $san"
grep -q 'IP Address:10.96.0.1' <<< "$san" || fail "no VIP: 10.96.0.1 is gone: $san"
grep -q '192.0.2.77' <<< "$san" && fail "no VIP, yet the VIP is named: $san"
echo "   no VIP: stormcert-init runs, the certificate names 10.96.0.1, no literal \${CLUSTER_VIP}"
san=$(CLUSTER_VIP=192.0.2.77 bash -c "$(declare -f run fail); root='$root' W='$W' pid=; run 'with a VIP'") || fail "with a VIP: $san"
grep -q 'IP Address:192.0.2.77' <<< "$san" || fail "CLUSTER_VIP set, not in the certificate: $san"
grep -q 'IP Address:10.96.0.1' <<< "$san" || fail "with a VIP: 10.96.0.1 is gone: $san"
echo "vip-san: PASS (the image's stormd and agent: no VIP, then a VIP in the certificate's names)"
