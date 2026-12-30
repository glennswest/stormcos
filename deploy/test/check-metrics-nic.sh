#!/usr/bin/env bash
# check-metrics.sh's NIC MTU line against a stand-in cadvisor (#637, cadvisor#29).
#
#   sc-build deploy/test/check-metrics-nic.sh
#
# A jumbo-frame node reports its uplink at 9000; one left at 1500 fails with
# EXPECT_MTU=9000; a cadvisor without the series is MISSING (cadvisor#29).
set -euo pipefail
cd "$(dirname "$0")/../.."
W=$(mktemp -d "${TMPDIR:-/tmp}/cmnic.XXXXXX")
pid=
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$W"' EXIT
fail() { echo "FAIL: check-metrics-nic: $*" >&2; exit 1; }

serve() { # <mtu of eth0, or "none">
    [ -n "$pid" ] && { kill "$pid"; wait "$pid" 2>/dev/null || true; }
    mkdir -p "$W/root"
    { for id in /stormpump/w1-1 /stormpump/w2-1 /stormpump/w3-1; do
          echo "container_cpu_user_seconds_total{id=\"$id\"} 1.5"
      done
      if [ "$1" != none ]; then
          echo "machine_nic_mtu_bytes{boot_id=\"b\",device=\"eth0\",mac=\"bc:24:11:00:39:05\",machine_id=\"m\",system_uuid=\"u\"} $1"
          echo "machine_nic_mtu_bytes{boot_id=\"b\",device=\"stormbr0\",mac=\"bc:24:11:00:39:05\",machine_id=\"m\",system_uuid=\"u\"} $1"
          echo "machine_nic_speed_mbps{boot_id=\"b\",device=\"eth0\",mac=\"bc:24:11:00:39:05\",machine_id=\"m\",system_uuid=\"u\"} -1"
      fi; } > "$W/root/metrics"
    # TLS, as a node's cadvisor since #143.
    [ -s "$W/tls.pem" ] || openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 2 \
        -subj /CN=127.0.0.1 -keyout "$W/key.pem" -out "$W/tls.pem" 2> /dev/null || fail "no certificate"
    python3 -I -c '
import functools, http.server, ssl, sys
h = functools.partial(http.server.SimpleHTTPRequestHandler, directory=sys.argv[1] + "/root")
s = http.server.ThreadingHTTPServer(("127.0.0.1", 9096), h)
c = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER); c.load_cert_chain(sys.argv[1] + "/tls.pem", sys.argv[1] + "/key.pem")
s.socket = c.wrap_socket(s.socket, server_side=True); s.serve_forever()' "$W" > "$W/http.log" 2>&1 &
    pid=$!
    for _ in $(seq 50); do curl -skf -o /dev/null https://127.0.0.1:9096/metrics && return 0; sleep 0.1; done
    fail "the stand-in did not answer"
}
run() { NODE=127.0.0.1 FLAVOUR=flowsdn LEVELS='^workloads per container$' deploy/test/check-metrics.sh > "$W/out" 2>&1; }

serve 9000
EXPECT_MTU=9000 run || fail "a 9000 uplink failed: $(cat "$W/out")"
grep -q '^ok .*NIC MTU (cadvisor).*eth0=9000' "$W/out" || fail "no ok NIC line: $(cat "$W/out")"
echo "   9000 on eth0 and stormbr0, EXPECT_MTU=9000: ok ($(grep 'NIC MTU' "$W/out" | awk '{print $NF, $(NF-1)}'))"

serve 1500
! EXPECT_MTU=9000 run || fail "a 1500 node passed EXPECT_MTU=9000: $(cat "$W/out")"
grep -q '^MISSING .*NIC MTU.*no NIC at MTU 9000' "$W/out" || fail "the 1500 case says the wrong thing: $(cat "$W/out")"
run || fail "without EXPECT_MTU a 1500 node failed: $(cat "$W/out")"
echo "   1500: MISSING with EXPECT_MTU=9000, ok without it"

serve none
! run || fail "a cadvisor without the series passed: $(cat "$W/out")"
grep -q '^MISSING .*no machine_nic_mtu_bytes.*cadvisor#29' "$W/out" || fail "no MISSING line for the series: $(cat "$W/out")"
echo "   no machine_nic_mtu_bytes: MISSING [cadvisor#29]"
echo "check-metrics-nic: PASS"
