#!/bin/sh
# The registry's https name check (#1740): every name given must verify on :5100
# against the node's CA and answer 401 (no login sent). Reads only.
#
#   scripts/check-registry-names.sh <CA file> forge1-p2.g16.lo forge1.g16.lo
#
# Exit 0: every name verified. 1: one did not. 2: the CA file does not verify
# the node even by its short name, so the CA is the wrong one, not the names.
set -u
[ $# -ge 2 ] && [ -s "$1" ] || { echo "usage: $0 <CA file> <name>..." >&2; exit 2; }
ca=$1; shift; bad=0
ip=$(getent hosts "$1" | awk '{print $1; exit}'); short=${1%%.*}
curl -s -m 15 -o /dev/null --cacert "$ca" --resolve "$short:5100:$ip" "https://$short:5100/v2/" \
    || { echo "FAIL: $ca does not verify $short:5100 ($ip): not this node's CA?" >&2; exit 2; }
for n in "$@"; do
    out=$(curl -sS -m 15 -o /dev/null -w '%{http_code}' --cacert "$ca" "https://$n:5100/v2/" 2>&1); rc=$?
    if [ $rc = 0 ] && [ "$out" = 401 ]; then echo "ok   https://$n:5100/v2/ -> 401"
    else echo "FAIL https://$n:5100/v2/ -> curl exit $rc: $out"; bad=1; fi
done
exit $bad
