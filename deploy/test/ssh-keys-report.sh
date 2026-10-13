#!/usr/bin/env bash
# deploy/node/ssh-keys-report.sh publishes the right keys (#521).
#
#   sc-build deploy/test/ssh-keys-report.sh
#
# Two key files as a node has them (baked: two keys; install-config: one, with
# a comment that needs escaping), a socket table with sshd listening and one
# without, and the ConfigMap the reporter would write, printed instead of sent:
# valid JSON, each source's fingerprints exactly what ssh-keygen says, sshd's
# state read from the table, and never a key itself.
set -euo pipefail
cd "$(dirname "$0")/../.."
command -v ssh-keygen >/dev/null || { echo "SKIP: no ssh-keygen here"; exit 0; }
T=$(mktemp -d "${TMPDIR:-/tmp}/sshkeys.XXXXXX"); trap 'rm -rf "$T"' EXIT
ssh-keygen -q -t ed25519 -N '' -C 'build@stormcentral' -f "$T/a"
ssh-keygen -q -t rsa -b 2048 -N '' -C 'second key' -f "$T/b"
ssh-keygen -q -t ed25519 -N '' -C 'owner "laptop" \ test' -f "$T/c"
cat "$T/a.pub" "$T/b.pub" > "$T/baked"
{ echo '# From install-config.yaml'"'"'s sshKey (#78).'; cat "$T/c.pub"; } > "$T/install"
printf '  sl  local_address rem_address   st\n   0: 00000000:0016 00000000:0000 0A\n' > "$T/tcp-up"
printf '  sl  local_address rem_address   st\n   0: 00000000:1F90 00000000:0000 0A\n   1: 0100007F:0016 0100007F:9C40 01\n' > "$T/tcp-down"

run() {  # $1 = socket table
    SSH_KEYS_PRINT=1 SSH_KEYS_NODE=node-a SSH_KEYS_BAKED="$T/baked" SSH_KEYS_INSTALL="$T/install" \
        SSH_KEYS_PROC_TCP="$1" bash deploy/node/ssh-keys-report.sh
}
run "$T/tcp-up" > "$T/up.json"
run "$T/tcp-down" > "$T/down.json"
SSH_KEYS_PRINT=1 SSH_KEYS_NODE=node-a SSH_KEYS_BAKED="$T/none" SSH_KEYS_INSTALL="$T/none" \
    SSH_KEYS_PROC_TCP="$T/tcp-up" bash deploy/node/ssh-keys-report.sh > "$T/empty.json"

T="$T" python3 - << 'PY'
import json, os, subprocess
T = os.environ["T"]
def fps(path):
    out = subprocess.run(["ssh-keygen", "-lf", path], capture_output=True, text=True, check=True).stdout
    return [l.split()[1] for l in out.splitlines()]
up = json.load(open(f"{T}/up.json"))
assert up["metadata"]["name"] == "ssh-keys-node-a" and up["metadata"]["namespace"] == "kube-system", up["metadata"]
d = up["data"]
baked = [l.split()[0] for l in d["baked"].splitlines()]
inst = [l.split()[0] for l in d["install-config"].splitlines()]
assert baked == fps(f"{T}/baked"), (baked, fps(f"{T}/baked"))
assert inst == fps(f"{T}/install"), (inst, fps(f"{T}/install"))
assert d["install-config"].endswith('ED25519 owner "laptop" \\ test'), d["install-config"]
assert d["sshd"] == "listening on :22", d["sshd"]
assert "port-22-holder" in d, d.keys()
assert json.load(open(f"{T}/down.json"))["data"]["sshd"] == "not listening on :22"
empty = json.load(open(f"{T}/empty.json"))["data"]
assert empty["baked"] == "" and empty["install-config"] == "", empty
for k in ("a", "b", "c"):
    key = open(f"{T}/{k}.pub").read().split()[1]
    assert key not in open(f"{T}/up.json").read(), f"key {k} itself published"
print(f"   baked {len(baked)} + install-config {len(inst)} fingerprints as ssh-keygen gives them; sshd up/down read; no key published")
PY
echo "PASS: ssh-keys-report"
