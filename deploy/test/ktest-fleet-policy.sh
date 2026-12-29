#!/usr/bin/env bash
# The image's seeded ktest fleet issuer, run (#1826, stormcert#223, ktest#48).
#
#   deploy/test/ktest-fleet-policy.sh <stormcert binary> <stormcert-server.toml>
#
# stage-build.sh runs it on the rustkube-apiserver golden's usr/bin/stormcert and
# etc/stormcert-server.toml, beside every other seeded policy but SQLair's:
#
#   1. an admin files the issuer's pair (CN ktest-fleet-issuer, O
#      ktest:fleet-issuer): Issued for 30 days by the bootstrap policy. A wider
#      O and a SAN are refused; an admin's other client pairs are not its affair;
#   2. the issuer signs a node's forge client (`ktest:<node>`: no O, no SAN,
#      clientAuth) and serving pair (`<node>.g16.lo`, ktest.g8.lo: serverAuth),
#      chained, 30 days, and again as a renewal;
#   3. refused, 400: another namespace, `seal`, a .g8.lo host, stormcentral's own
#      name, a deeper name, a CSR for another subject or with an O;
#   4. refused, 403: an admin, stormcentral, and another CN with the issuer's O;
#   5. the issuer reaches no admin route and no other policy's delegation; it
#      revokes only what it issued. The serial lands in root's CRL, the node's
#      name is retired, and another node is still signed.
set -euo pipefail
BIN=${1:?usage: ktest-fleet-policy.sh <stormcert> <stormcert-server.toml>}
CONF=${2:?usage: ktest-fleet-policy.sh <stormcert> <stormcert-server.toml>}
. "$(dirname "$0")/stormcert-policies.lib.sh"
boot=ktest-fleet-issuer-bootstrap
for p in ktest-fleet "$boot"; do
    grep -q "^name = \"$p\"$" "$work/config.toml" || fail "no $p policy in $CONF"
done
route="$url/api/v1/delegations/ktest-fleet"
days() { # certificate: its whole lifetime, in days
    python3 -I - "$(openssl x509 -in "$1" -noout -startdate -enddate)" << 'PY'
import ssl, sys
d = dict(l.split("=", 1) for l in sys.argv[1].splitlines())
t = ssl.cert_time_to_seconds
print(round((t(d["notAfter"]) - t(d["notBefore"])) / 86400))
PY
}
pair() { echo "--cacert $work/data/admin/ca.crt --cert $work/$1.crt --key $work/$1.key"; }

# 1. The issuer's own pair.
csr issuer "/CN=ktest-fleet-issuer/O=ktest:fleet-issuer"
out=$(request issuer 720h "${admin[@]}")
[[ $out == Issued* ]] || fail "the issuer's pair: $out"
n=$(days "$work/issuer.crt")
[ "$n" = 30 ] || fail "the issuer's pair lives $n days, not 30: $boot did not sign it"
csr issuer-wide "/CN=ktest-fleet-issuer/O=ktest:fleet-issuer/O=stormcert:admins"
csr issuer-san "/CN=ktest-fleet-issuer/O=ktest:fleet-issuer" -addext "subjectAltName=DNS:forge1.g16.lo"
for name in issuer-wide issuer-san; do
    out=$(request "$name" "" "${admin[@]}")
    [[ $out == Failed*$boot* ]] || fail "$name was not refused by $boot: $out"
done
csr stormcentral "/CN=stormcentral/O=stormcentral:forge"
csr other "/CN=other/O=ktest:fleet-issuer"
for name in stormcentral other; do
    out=$(request "$name" "" "${admin[@]}")
    [[ $out == Issued* ]] || fail "an admin's request for $name is no longer issued beside $boot: $out"
done
echo "   ktest fleet: an admin gets the issuer's pair for 30 days; a wider O and a SAN are refused; other admin requests are untouched"
read -ra issuer <<< "$(pair issuer)"

# ask <caller> <out> <key=json>...: POST a request made from the defaults for
# arm1's forge client; prints the status. csr=<name> takes $work/<name>.csr.
ask() {
    local who=$1 out=$2; shift 2
    python3 -I - "$work" "$@" > "$work/body.json" << 'PY'
import json, sys
work, *sets = sys.argv[1:]
r = {"node": "arm1", "kind": "forge_client", "namespace": "ktest", "verbs": ["read", "map"], "dns_names": []}
name = "arm1"
for s in sets:
    k, v = s.split("=", 1)
    if k == "csr": name = v
    else: r[k] = json.loads(v)
r["csr_pem"] = open(f"{work}/{name}.csr").read()
print(json.dumps(r))
PY
    local c
    if [ "$who" = admin ]; then c=("${admin[@]}"); else read -ra c <<< "$(pair "$who")"; fi
    curl -sS -o "$work/$out" -w '%{http_code}' "${c[@]}" -H 'Content-Type: application/json' \
        --data @"$work/body.json" "$route/certificates"
}
field() { python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))[sys.argv[2]], end="")' "$work/$1" "$2"; }

# 2. A node's two pairs.
csr arm1 "/CN=ktest:arm1"
csr arm1-tls "/CN=ktest:arm1.g16.lo" -addext "subjectAltName=DNS:arm1.g16.lo,DNS:ktest.g8.lo"
tls=(kind='"fleet_server"' csr=arm1-tls 'dns_names=["arm1.g16.lo","ktest.g8.lo"]')
code=$(ask issuer client.json); [ "$code" = 201 ] || fail "arm1's forge client: $code $(cat "$work/client.json")"
code=$(ask issuer server.json "${tls[@]}"); [ "$code" = 201 ] || fail "arm1's serving pair: $code $(cat "$work/server.json")"
for c in client server; do
    field $c.json certificate_pem > "$work/$c.crt"
    field $c.json ca_pem > "$work/$c.ca"
    openssl verify -CAfile "$work/data/admin/ca.crt" "$work/$c.crt" > /dev/null || fail "$c does not chain to the node CA"
    openssl verify -CAfile "$work/$c.ca" "$work/$c.crt" > /dev/null || fail "$c does not chain to the ca_pem it came with"
    [ "$(days "$work/$c.crt")" = 30 ] || fail "$c lives $(days "$work/$c.crt") days"
    s=$(openssl x509 -in "$work/$c.crt" -noout -serial | cut -d= -f2 | tr 'A-F' 'a-f' | sed 's/^0*//')
    [ "$(field $c.json serial | sed 's/^0*//')" = "$s" ] || fail "$c: serial $(field $c.json serial) is not the certificate's $s"
    openssl x509 -in "$work/$c.crt" -noout -text > "$work/$c.txt"
    grep -q 'CA:TRUE' "$work/$c.txt" && fail "$c is a CA"
done
subject() { openssl x509 -in "$1" -noout -subject -nameopt RFC2253; }
[ "$(subject "$work/client.crt")" = "subject=CN=ktest:arm1" ] || fail "forge client: $(subject "$work/client.crt")"
[ "$(subject "$work/server.crt")" = "subject=CN=ktest:arm1.g16.lo" ] || fail "serving pair: $(subject "$work/server.crt")"
grep -q 'Subject Alternative Name' "$work/client.txt" && fail "the forge client has a SAN"
[ "$(openssl x509 -in "$work/server.crt" -noout -ext subjectAltName | tail -n +2 | tr -d ' ')" = "DNS:arm1.g16.lo,DNS:ktest.g8.lo" ] \
    || fail "serving pair's SANs: $(openssl x509 -in "$work/server.crt" -noout -ext subjectAltName)"
eku() { openssl x509 -in "$1" -noout -ext extendedKeyUsage | tail -n +2 | sed 's/^ *//'; }
[ "$(eku "$work/client.crt")" = "TLS Web Client Authentication" ] || fail "forge client's usage: $(eku "$work/client.crt")"
[ "$(eku "$work/server.crt")" = "TLS Web Server Authentication" ] || fail "serving pair's usage: $(eku "$work/server.crt")"
code=$(ask issuer again.json); [ "$code" = 201 ] || fail "arm1's renewal: $code $(cat "$work/again.json")"
echo "   ktest fleet: arm1's forge client and arm1.g16.lo's serving pair signed, chained, 30 days; renewed"

# 3. Outside the profile.
csr g8 "/CN=ktest:arm1.g8.lo" -addext "subjectAltName=DNS:arm1.g8.lo,DNS:ktest.g8.lo"
csr central "/CN=ktest:stormcentral.g8.lo" -addext "subjectAltName=DNS:stormcentral.g8.lo,DNS:ktest.g8.lo"
csr deep "/CN=ktest:arm1.x.g16.lo" -addext "subjectAltName=DNS:arm1.x.g16.lo,DNS:ktest.g8.lo"
csr admin-o "/CN=ktest:arm1/O=stormcentral:forge"
csr arm2 "/CN=ktest:arm2"
refused() { # what, ask arguments
    local what=$1 code; shift
    code=$(ask issuer refused.json "$@")
    [ "$code" = 400 ] || fail "$what answered $code, not 400: $(cat "$work/refused.json")"
}
refused "another namespace" 'namespace="stormcos"'
refused "seal" 'verbs=["read","seal"]'
refused "a third verb" 'verbs=["read","map","seal"]'
refused "a .g8.lo node" kind='"fleet_server"' csr=g8 'dns_names=["arm1.g8.lo","ktest.g8.lo"]'
refused "stormcentral.g8.lo" node='"stormcentral"' kind='"fleet_server"' csr=central 'dns_names=["stormcentral.g8.lo","ktest.g8.lo"]'
refused "a deeper name" kind='"fleet_server"' csr=deep 'dns_names=["arm1.x.g16.lo","ktest.g8.lo"]'
refused "a CSR for another node" csr=arm2
refused "a CSR with an O" csr=admin-o
echo "   ktest fleet: another namespace, seal, .g8.lo names, a deeper name, another node's CSR and an O are refused (400)"

# 4. Anyone else.
for who in admin stormcentral other; do
    code=$(ask "$who" refused.json)
    [ "$code" = 403 ] || fail "$who asked ktest-fleet for a certificate: $code, not 403"
done
code=$(curl -sS -o /dev/null -w '%{http_code}' $(pair other) "$route")
[ "$code" = 403 ] || fail "another CN with the issuer's O lists ktest-fleet: $code"

# 5. What the issuer reaches, and its revocations.
for r in "GET /api/v1/policies" "GET /api/v1/signers" "POST /api/v1/revocations" \
    "GET /api/v1/delegations/stormcentral-forge-named-client" \
    "DELETE /api/v1/delegations/ktest-fleet/retired/ktest:arm1"; do
    code=$(curl -sS -o /dev/null -w '%{http_code}' "${issuer[@]}" -X "${r%% *}" -H 'Content-Type: application/json' \
        --data '{"subject":"stormcentral"}' "$url${r#* }")
    [ "$code" = 403 ] || fail "the issuer: $r answered $code, not 403"
done
revoke() { # certificate file: prints the status, the answer in $work/rev
    local s; s=$(openssl x509 -in "$1" -noout -serial | cut -d= -f2)
    curl -sS -o "$work/rev" -w '%{http_code}' "${issuer[@]}" -H 'Content-Type: application/json' \
        --data "{\"serial\":\"$s\"}" "$route/revocations"
}
for name in stormcentral issuer; do
    revoke "$work/$name.crt" > /dev/null
    grep -q '"revoked":\[\]' "$work/rev" || fail "the issuer revoked $name's certificate: $(cat "$work/rev")"
done
code=$(revoke "$work/client.crt")
[ "$code" = 201 ] || fail "revoking arm1's forge client: $code $(cat "$work/rev")"
serial=$(openssl x509 -in "$work/client.crt" -noout -serial | cut -d= -f2 | tr 'A-F' 'a-f')
in_crl() { openssl crl -in "$work/root.crl" -noout -text 2>/dev/null | tr -d ':' | tr 'A-F' 'a-f' | grep "$serial" > /dev/null; }
for _ in $(seq 1 45); do
    curl -fsS -k "$url/api/v1/crl/root?format=pem" -o "$work/root.crl" && in_crl && break
    sleep 1
done
in_crl || fail "arm1's serial $serial is not in root's CRL"
code=$(ask issuer refused.json)
[ "$code" = 403 ] || fail "arm1 was signed again after its revocation: $code"
code=$(ask issuer arm2.json node='"arm2"' csr=arm2)
[ "$code" = 201 ] || fail "arm2 after arm1's revocation: $code $(cat "$work/arm2.json")"
echo "   ktest fleet: only the issuer signs (403 for others); no admin route; revokes only its own; in root's CRL, arm1 retired, arm2 signed"
echo "PASS ktest-fleet-policy"
