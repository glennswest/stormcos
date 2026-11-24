#!/bin/sh
# Checks /etc/profile.d/sc.sh, the login script that configures `sc` for the
# node (#60), as build-goldens.sh writes it into the fedora golden.
#
# Extracted from the build script rather than kept as a copy, so this tests
# the text that ships. /data/stormcert is replaced with a scratch directory.
#
#   deploy/test/check-sc-login.sh
set -eu
cd "$(dirname "$0")/../.."
# Inside the checkout: /tmp is not writable for the build user on dev.
T=$(mktemp -d "$PWD/.check-sc-login.XXXXXX")
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/home" "$T/cert"
awk "/<< 'PROFILE'/{f=1;next} /^PROFILE\$/{f=0} f" deploy/build-goldens.sh \
    | sed "s#/data/stormcert#$T/cert#g" > "$T/sc.sh"
[ -s "$T/sc.sh" ] || { echo "FAIL: no sc.sh in build-goldens.sh"; exit 1; }
CFG="$T/home/.sc/config.toml"
login() { HOME="$T/home" sh -c ". '$T/sc.sh'; echo sourced" >/dev/null; }
fail() { echo "FAIL: $*"; exit 1; }

# No token yet (first boot, before stormcert has run): nothing written.
login
[ ! -e "$CFG" ] || fail "wrote a config with no token"

# Something that is not a JWT: refused, never pasted into TOML.
: > "$T/cert/ca.crt"
printf 'eyJ"bad\n' > "$T/cert/node-admin.token"
login
[ ! -e "$CFG" ] || fail "wrote a config from a malformed token"

# A token: context `node`, owner-only.
# A JWT-shaped fixture, made here rather than committed (stormcentral#1679, #1559):
# header {"alg":"RS256"}, claims {"sub":"<x>"}, a signature that signs nothing.
fake_jwt() { local b; b() { printf '%s' "$1" | base64 -w0 | tr '+/' '-_' | tr -d '='; }
    printf '%s.%s.%s\n' "$(b '{"alg":"RS256"}')" "$(b "{\"sub\":\"$1\"}")" "$(b "sig-$1")"; }
TOKEN=$(fake_jwt x)
printf '%s\n' "$TOKEN" > "$T/cert/node-admin.token"
login
[ -f "$CFG" ] || fail "no config with a token present"
[ "$(stat -c %a "$T/home/.sc")" = 700 ] || fail "~/.sc is not 0700"
[ "$(stat -c %a "$CFG")" = 600 ] || fail "config.toml is not 0600"
python3 - "$CFG" "$TOKEN" "$T/cert/ca.crt" << 'EOF'
import sys, tomllib
cfg = tomllib.load(open(sys.argv[1], "rb"))
c = cfg["cluster"][0]
want = {"name": "node", "server": "https://127.0.0.1:6443",
        "token": sys.argv[2], "namespace": "default", "ca": sys.argv[3]}
assert cfg["current"] == "node", cfg
assert c == want, c
EOF

# Someone's own config: never rewritten.
echo '# mine' >> "$CFG"
login
[ "$(tail -1 "$CFG")" = '# mine' ] || fail "rewrote an existing config"

# /root is kept data in the control container (#968): a config this wrote,
# still marked, follows a new token; one whose marker was removed does not.
TOKEN2=$(fake_jwt y)
printf '%s\n' "$TOKEN2" > "$T/cert/node-admin.token"
login
grep -qxF "token = \"$TOKEN2\"" "$CFG" || fail "a marked config kept a stale token (#968)"
[ "$(stat -c %a "$CFG")" = 600 ] || fail "the rewritten config.toml is not 0600"
sed -i '/^# written by \/etc\/profile.d\/sc.sh/d' "$CFG"
printf '%s\n' "$TOKEN" > "$T/cert/node-admin.token"
login
grep -qxF "token = \"$TOKEN2\"" "$CFG" || fail "rewrote a config whose marker was removed (#968)"

# And the token is minted: the apiserver golden's stormd config runs
# stormcert's one-shot after the SA key, without failing the container.
awk "/<< 'CONF'/{f=1;next} /^CONF\$/{f=0} f" deploy/build-goldens.sh \
    | grep -q stormcert-node-admin || fail "no stormcert-node-admin in any stormd config"
awk "/<< 'CONF'/{n++} n && /stormcert-node-admin/{print n; exit}" deploy/build-goldens.sh > "$T/n"
awk -v want="$(cat "$T/n")" "/<< 'CONF'/{n++; f=(n==want); next} /^CONF\$/{f=0} f" deploy/build-goldens.sh \
    | sed 's/APISERVER_EXTRA//' | python3 -c '
import sys, tomllib
p = {x["name"]: x for x in tomllib.loads(sys.stdin.read())["process"]}
na = p["stormcert-node-admin"]
assert na["args"] == ["--tier0", "/data/stormcert", "node-admin-token"], na
assert na["depends_on"] == ["stormcert-sa"] and na["on_exit"] == "stop", na
assert na["on_failure"] == "ignore", na
' || fail "stormcert-node-admin one-shot is not as expected"

echo "PASS: sc login config (6 cases) and the node-admin one-shot"
