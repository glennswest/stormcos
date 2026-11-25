#!/usr/bin/env bash
# deploy/node/registry-auth.sh makes the node registry's auth file once (#355).
#
#   sc-build deploy/test/registry-auth.sh
#
# Cases, each in its own scratch directory:
#   fresh, no accounts       a file with nothing anonymous and no accounts
#   fresh, PID 1's accounts  the record's accounts, as given
#   accounts not a list      not used: no accounts, and said
#   an existing file         untouched, byte for byte
# Every file it writes parses as JSON, is mode 0600, holds exactly
# `anonymous` and `accounts`, and has no `client_certs` (so sbregistry's
# built-in node-certificate rule stands). BB and SCRIPT_PATH as for the other
# busybox tests: the stormpump stage runs this with the golden's own busybox
# and a PATH of only what the golden carries.
set -uo pipefail
cd "$(dirname "$0")/../.."
BB=${BB:-$(command -v busybox || true)}
[ -x "$BB" ] || { echo "registry-auth: no busybox"; exit 1; }
S=deploy/node/registry-auth.sh
T=$(mktemp -d "${TMPDIR:-/tmp}/regauth.XXXXXX")
trap 'rm -rf "$T"' EXIT
fails=0
fail() { echo "   FAIL: $*"; fails=$((fails + 1)); }

run() { # <dir> -> output
    mkdir -p "$1/bin"
    ln -sf "$BB" "$1/bin/busybox"
    REGISTRY_AUTH_ONESHOT=1 REGISTRY_AUTH_FILE="$1/data/registry/sbregistry/auth.json" \
        REGISTRY_ACCOUNTS_FILE="$1/state/config/registry/accounts.json" \
        REGISTRY_AUTH_BUSYBOX="$BB" PATH="${SCRIPT_PATH:-$PATH}" "$BB" sh "$S" 2>&1
}

check() { # <file> <expected accounts as JSON>
    python3 -I - "$1" "$2" << 'PY'
import json, os, stat, sys
f, want = sys.argv[1], json.loads(sys.argv[2])
d = json.load(open(f))
mode = stat.S_IMODE(os.stat(f).st_mode)
problems = []
if mode != 0o600: problems.append(f"mode {oct(mode)}, not 0600")
if set(d) != {"anonymous", "accounts"}: problems.append(f"keys {sorted(d)}")
if d.get("anonymous") != []: problems.append(f"anonymous {d.get('anonymous')}")
if d.get("accounts") != want: problems.append(f"accounts {d.get('accounts')}")
print("; ".join(problems))
sys.exit(1 if problems else 0)
PY
}

# 1. fresh, no accounts
d="$T/1"; out=$(run "$d")
f="$d/data/registry/sbregistry/auth.json"
[ -f "$f" ] || fail "fresh: no file ($out)"
why=$(check "$f" '[]') || fail "fresh: $why"
grep -q 'accounts none in install-config' <<< "$out" || fail "fresh: did not say it had no accounts ($out)"

# 2. fresh, PID 1's record
d="$T/2"; mkdir -p "$d/state/config/registry"
acc='[{"name": "stormcentral", "token_sha256": "0000000000000000000000000000000000000000000000000000000000000000", "grants": [{"repos": "*", "actions": ["pull", "push"]}]}]' # notsecret
printf '%s\n' "$acc" > "$d/state/config/registry/accounts.json"
out=$(run "$d")
why=$(check "$d/data/registry/sbregistry/auth.json" "$acc") || fail "accounts: $why"

# 3. a record that is not a list
d="$T/3"; mkdir -p "$d/state/config/registry"
echo '{"name": "x"}' > "$d/state/config/registry/accounts.json"
out=$(run "$d")
why=$(check "$d/data/registry/sbregistry/auth.json" '[]') || fail "not a list: $why"
grep -q 'not a JSON list' <<< "$out" || fail "not a list: not said ($out)"

# 4. an existing file is kept
d="$T/4"; mkdir -p "$d/data/registry/sbregistry"
printf '{"anonymous": [{"repos": "*", "actions": ["pull"]}], "accounts": []}\n' > "$d/data/registry/sbregistry/auth.json"
before=$(sha256sum < "$d/data/registry/sbregistry/auth.json")
out=$(run "$d")
[ "$(sha256sum < "$d/data/registry/sbregistry/auth.json")" = "$before" ] || fail "existing: changed"
grep -q 'kept' <<< "$out" || fail "existing: not said ($out)"

if [ "$fails" -gt 0 ]; then
    echo "FAIL: registry-auth ($fails)"
    exit 1
fi
echo "PASS: registry-auth ($BB): fresh, PID 1's accounts, a record that is not a list, an existing file kept; each 0600, nothing anonymous, no client_certs"
