#!/usr/bin/env bash
# The node web services' configs in build-goldens.sh put the engine token
# where each service reads it (#94, #104). A key in the wrong table is
# ignored without a word (serde default), and the service then gets 401 from
# the engine, so this parses each config body as TOML and asks for the key.
#
#   sc-build deploy/test/service-configs.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import re, subprocess, sys, tomllib
src = open("deploy/build-goldens.sh").read()
TOKEN = "/run/stormblock/engine/api_token"
want = {  # service -> (table, key)
    "stormconsole": ("stormblock", "token_file"),
    "stormstorage": ("local", "token_file"),
}
bad = 0
for name, (table, key) in want.items():
    # The call: from `service_golden <name>` to the first line at which bash
    # reads a complete command. Bash does the quoting, not a regex.
    lines = src.splitlines()
    start = next((i for i, l in enumerate(lines) if re.match(r"\s*service_golden %s " % name, l)), None)
    if start is None:
        print(f"FAIL {name}: no service_golden call"); bad += 1; continue
    for end in range(start + 1, start + 80):
        call = "\n".join(lines[start:end])
        if not call.endswith("\\") and subprocess.run(["bash", "-n", "-c", call], capture_output=True).returncode == 0:
            break
    # Print the fifth argument, the config body.
    body = subprocess.run(["bash", "-c", "service_golden() { printf '%s' \"$5\"; }\n" + call],
                          capture_output=True, text=True, check=True).stdout
    conf = tomllib.loads(body)
    got = conf.get(table, {}).get(key)
    if got != TOKEN:
        print(f"FAIL {name}: [{table}] {key} = {got!r}, want {TOKEN!r}"); bad += 1
    else:
        print(f"ok   {name}: [{table}] {key} = {got}")
sys.exit(1 if bad else 0)
PY
