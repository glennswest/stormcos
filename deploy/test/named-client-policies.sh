#!/usr/bin/env bash
# The image's seeded stormcentral Policies, run (#1709, #1712, stormcert#188).
#
#   deploy/test/named-client-policies.sh <stormcert binary> <stormcert-server.toml>
#
# stage-build.sh runs it on the rustkube-apiserver golden's usr/bin/stormcert and
# etc/stormcert-server.toml. The golden's [[policy]] entries are taken as they
# are, with only the signer moved from kubernetes.io/kube-apiserver-client (the
# apiserver's CSRs, mapped to the node CA `root` on a node) to `root` itself, so
# the policies judge native CertificateRequests on a loopback server:
#
#   1. stormcentral's own pair (CN=stormcentral, O=stormcentral:forge), by hand;
#   2. stormcentral renews it: Issued. Without matches.subjectPattern the
#      named-client policy denied it (#1712);
#   3. a named client, CN=forge-client:drive with O read+seal: Issued, both O,
#      no SAN, chained to the CA;
#   4. a wider O, a SAN, 721h and a bad name: Failed by the named-client policy;
#   5. stormcentral lists and revokes the policy's certificates, and nothing
#      else (its own pair, revocations, policies, signers, a release: 403 or
#      nothing revoked); drive's serial lands in root's CRL; the name is retired.
set -euo pipefail
BIN=${1:?usage: named-client-policies.sh <stormcert> <stormcert-server.toml>}
CONF=${2:?usage: named-client-policies.sh <stormcert> <stormcert-server.toml>}
work=$(mktemp -d "${TMPDIR:-/tmp}/named-client.XXXXXX")
pid=
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; [ -f "$work/log" ] && tail -n 20 "$work/log" >&2; exit 1; }

port=$((20000 + RANDOM % 20000))
url="https://127.0.0.1:$port"
python3 -I - "$CONF" "$work" "$port" > "$work/config.toml" << 'PY'
import json, sys, tomllib
conf, work, port = sys.argv[1:]
pols = tomllib.load(open(conf, "rb")).get("policy", [])
def val(v):
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, str): return json.dumps(v)
    if isinstance(v, list): return "[" + ", ".join(val(x) for x in v) + "]"
    if isinstance(v, dict): return "{ " + ", ".join(f"{k} = {val(x)}" for k, x in v.items()) + " }"
    raise SystemExit(f"unexpected value {v!r}")
print('tier = "cluster"\ntrust-domain = "site.example"')
print(f'listen = "127.0.0.1:{port}"\ndata-dir = "{work}/data"\nkey-dir = "{work}/keys"')
# Only the apiserver-client policies are stormcentral's. Another signer's
# (sqlair-operator-serving, #1764) is run on a real rustkube by
# sqlair-signer.sh; moved to `root` here it would judge these requests too.
for p in pols:
    if p["signer"] != "kubernetes.io/kube-apiserver-client":
        if p["signer"] != "storm.io/sqlair-serving":
            raise SystemExit(f"{p['name']}: signer {p['signer']}: no test takes it")
        continue
    print("\n[[policy]]")
    for k, v in p.items():
        print(f"{k} = {val('root' if k == 'signer' else v)}")
PY
grep -q 'name = "stormcentral-forge-named-client"' "$work/config.toml" || fail "no named-client policy in $CONF"

"$BIN" --config "$work/config.toml" > "$work/log" 2>&1 &
pid=$!
admin=(--cacert "$work/data/admin/ca.crt" --cert "$work/data/admin/admin.crt" --key "$work/data/admin/admin.key")
for _ in $(seq 1 60); do
    [ -f "$work/data/admin/admin.key" ] && curl -fs -o /dev/null "${admin[@]}" "$url/api/v1/policies" && break
    kill -0 "$pid" 2>/dev/null || fail "the server exited on the golden's policies"
    sleep 1
done
curl -fs -o /dev/null "${admin[@]}" "$url/api/v1/policies" || fail "the server did not come up"
policy=stormcentral-forge-named-client

csr() { # name, subject, [openssl args]
    local name=$1 subj=$2; shift 2
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$work/$name.key" \
        -subj "$subj" -out "$work/$name.csr" "$@" 2>/dev/null
}
# File as the caller (curl args), approve as an admin: the policies judge it on
# approval and a deny wins. Prints the phase and reason.
request() { # name, expiration, who...
    local name=$1 exp=$2; shift 2
    python3 -I - "$work/$name.csr" "$exp" > "$work/$name.json" << 'PY'
import json, sys
body = {"metadata": {"name": sys.argv[1].rsplit("/", 1)[1][:-4]},
        "spec": {"request": open(sys.argv[1]).read(), "signerRef": "root", "usages": ["clientAuth"]}}
if sys.argv[2]:
    body["spec"]["expiration"] = sys.argv[2]
print(json.dumps(body))
PY
    curl -fsS "$@" -H 'Content-Type: application/json' --data @"$work/$name.json" \
        "$url/api/v1/namespaces/forge/certificaterequests" > /dev/null || fail "creating request $name"
    curl -fsS "${admin[@]}" -H 'Content-Type: application/json' --data '{"approved":true,"reason":"test"}' \
        "$url/api/v1/namespaces/forge/certificaterequests/$name/approval" > "$work/$name.out" || fail "approving $name"
    python3 -I - "$work/$name.out" "$work/$name.crt" << 'PY'
import json, sys
r = json.load(open(sys.argv[1]))["status"]
if r.get("certificate"):
    open(sys.argv[2], "w").write(r["certificate"])
print(r.get("phase"), r.get("reason") or "")
PY
}
orgs() { openssl x509 -in "$1" -noout -subject -nameopt multiline | sed -n 's/^ *organizationName *= //p' | sort | paste -sd,; }

csr stormcentral "/CN=stormcentral/O=stormcentral:forge"
out=$(request stormcentral "" "${admin[@]}")
[[ $out == Issued* ]] || fail "stormcentral's pair by hand: $out"
sc=(--cacert "$work/data/admin/ca.crt" --cert "$work/stormcentral.crt" --key "$work/stormcentral.key")

csr renew "/CN=stormcentral/O=stormcentral:forge"
out=$(request renew 720h "${sc[@]}")
[[ $out == Issued* ]] || fail "stormcentral's own renewal was not issued (#1712: the policies deny each other): $out"
echo "   named clients: stormcentral renews its own pair beside the named-client policy (#1712)"

csr drive "/CN=forge-client:drive/O=stormcentral:forge-client:read/O=stormcentral:forge-client:seal"
out=$(request drive 168h "${sc[@]}")
[[ $out == Issued* ]] || fail "named client drive (read+seal): $out"
[ "$(orgs "$work/drive.crt")" = "stormcentral:forge-client:read,stormcentral:forge-client:seal" ] \
    || fail "drive's O: $(orgs "$work/drive.crt")"
openssl x509 -in "$work/drive.crt" -noout -text | grep -q "Subject Alternative Name" && fail "drive has a SAN"
openssl verify -CAfile "$work/data/admin/ca.crt" "$work/drive.crt" > /dev/null || fail "drive does not chain to the CA"
echo "   named clients: forge-client:drive issued with O read+seal, no SAN, chained"

csr wide-o "/CN=forge-client:wide/O=stormcentral:forge"
csr san "/CN=forge-client:san/O=stormcentral:forge-client:read" -addext "subjectAltName=DNS:san.site.example"
csr long "/CN=forge-client:long/O=stormcentral:forge-client:read"
csr bad-name "/CN=forge-client:Bad/O=stormcentral:forge-client:read"
for case in "wide-o:" "san:" "long:721h" "bad-name:"; do
    name=${case%%:*}; exp=${case#*:}
    out=$(request "$name" "$exp" "${sc[@]}")
    [[ $out == Failed*$policy* ]] || fail "$name was not refused by $policy: $out"
    [ -s "$work/$name.crt" ] && fail "$name was issued"
done
echo "   named clients: a wider O, a SAN, 721h and a bad name are refused by $policy"

list=$(curl -fsS "${sc[@]}" "$url/api/v1/delegations/$policy") || fail "stormcentral cannot list $policy's certificates"
grep -q '"subject":"forge-client:drive"' <<< "$list" || fail "drive not listed: $list"
grep -q '"subject":"stormcentral"' <<< "$list" && fail "stormcentral's own certificate is listed: $list"
curl -sS -o "$work/rev" "${sc[@]}" -H 'Content-Type: application/json' \
    --data '{"subject":"stormcentral"}' "$url/api/v1/delegations/$policy/revocations"
grep -q '"revoked":\[\]' "$work/rev" || fail "stormcentral revoked its own certificate: $(cat "$work/rev")"
for route in "POST /api/v1/revocations" "GET /api/v1/policies" "GET /api/v1/signers" \
    "DELETE /api/v1/delegations/$policy/retired/forge-client:drive"; do
    code=$(curl -sS -o /dev/null -w '%{http_code}' "${sc[@]}" -X "${route%% *}" -H 'Content-Type: application/json' \
        --data '{"subject":"forge-client:drive"}' "$url${route#* }")
    [ "$code" = 403 ] || fail "stormcentral: $route answered $code, not 403"
done
code=$(curl -sS -o "$work/rev" -w '%{http_code}' "${sc[@]}" -H 'Content-Type: application/json' \
    --data '{"subject":"forge-client:drive"}' "$url/api/v1/delegations/$policy/revocations")
serial=$(openssl x509 -in "$work/drive.crt" -noout -serial | cut -d= -f2 | tr 'A-F' 'a-f')
tr -d ':' < "$work/rev" | tr 'A-F' 'a-f' | grep -q "$serial" || fail "drive not revoked ($code): $(cat "$work/rev")"
for _ in $(seq 1 45); do
    curl -fsS -k "$url/api/v1/crl/root?format=pem" -o "$work/root.crl" \
        && openssl crl -in "$work/root.crl" -noout -text | tr -d ':' | tr 'A-F' 'a-f' | grep -q "$serial" && break
    sleep 1
done
openssl crl -in "$work/root.crl" -noout -text | tr -d ':' | tr 'A-F' 'a-f' | grep -q "$serial" || fail "drive is not in root's CRL"
csr drive2 "/CN=forge-client:drive/O=stormcentral:forge-client:read"
out=$(request drive2 "" "${sc[@]}")
[[ $out == Failed*retired* ]] || fail "the revoked name was issued again: $out"
echo "   named clients: stormcentral revokes drive only ($code), not itself, no admin route; in root's CRL; name retired"
echo "PASS named-client-policies"
