#!/usr/bin/env bash
# The CNI dhcp daemon's node script (#913, network-operator#32), run for real:
# the pinned containernetworking/plugins release's `dhcp` (deploy/members/
# cni-plugins.sh, sha256-checked), through the shipped deploy/node/cni-dhcp.sh
# and the image's busybox, as PID 1 would run it.
#
#   deploy/test/cni-dhcp.sh [script] [busybox]
#
# - With no dhcp yet (cni-bin late or absent) it waits, says so once, and
#   does not exit (PID 1 would restart it every second).
# - When dhcp appears it makes the socket's directory and serves on it: the
#   daemon's Go RPC endpoint answers over the unix socket.
# - Killed, it leaves its socket behind; the next run removes it and serves.
# What it cannot do unprivileged is a lease inside a pod netns: that is the
# node round (network-operator#32's live VLAN run).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
script=${1:-$here/../node/cni-dhcp.sh}
bb=${2:-$(command -v busybox || true)}
[ -n "$bb" ] && [ -x "$bb" ] || { echo "FAIL: cni-dhcp: no busybox to run the script with" >&2; exit 1; }
W=$(mktemp -d "${TMPDIR:-/tmp}/cni-dhcp.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: cni-dhcp: $*" >&2; for f in "$W"/run*.log; do [ -f "$f" ] && { echo "--- $f" >&2; cat "$f" >&2; }; done; exit 1; }

# CNI_DHCP_PLUGIN: a dhcp already at hand (a box without the member's tools).
if [ -n "${CNI_DHCP_PLUGIN:-}" ]; then
    mkdir -p "$W/plugins/bin"; cp "$CNI_DHCP_PLUGIN" "$W/plugins/bin/dhcp"
else
    "$here/../members/cni-plugins.sh" "$W/plugins" "${ASSET_CACHE:-$W}" > /dev/null || fail "cannot fetch the pinned cni-plugins"
fi
[ -x "$W/plugins/bin/dhcp" ] || fail "the pinned cni-plugins have no dhcp"
sock="$W/run/cni/dhcp.sock"
answers() {   # the daemon's net/rpc HTTP endpoint: anything but CONNECT is 405
    local c
    c=$(curl -s -o /dev/null -w '%{http_code}' --unix-socket "$sock" http://cni/_goRPC_ 2>/dev/null) || return 1
    [ "$c" = 405 ]
}
run() {   # $1 log; the script in the background, as PID 1 runs it
    CNI_DHCP_BIN="$W/bin/dhcp" CNI_DHCP_SOCKET="$sock" CNI_DHCP_BUSYBOX="$bb" CNI_DHCP_INTERVAL=1 \
        "$bb" sh "$script" > "$1" 2>&1 &
    pids+=($!)
}

# 1. No dhcp yet: waits, says so once, stays up.
mkdir -p "$W/bin"
run "$W/run1.log"; p1=${pids[-1]}
sleep 3
kill -0 "$p1" 2>/dev/null || fail "it exited with no dhcp (PID 1 would restart it every second)"
[ "$(grep -c 'waiting' "$W/run1.log")" = 1 ] || fail "with no dhcp it should say 'waiting' once"
[ ! -e "$sock" ] || fail "a socket with no daemon"
# 2. dhcp appears: the directory is made, the daemon serves.
cp "$W/plugins/bin/dhcp" "$W/bin/dhcp"
for _ in $(seq 30); do answers && break; sleep 0.5; done
answers || fail "dhcp appeared but nothing answers on $sock"
kill -0 "$p1" 2>/dev/null || fail "the daemon exited"
grep -q "serving dhcp IPAM on $sock" "$W/run1.log" || fail "it did not say what it serves"
echo "   cni-dhcp: waits for cni-bin's dhcp (once), then the pinned daemon serves on the socket"
# 3. Killed: the socket stays; the next run removes it and serves again.
kill -9 "$p1"; wait "$p1" 2>/dev/null || true
[ -S "$sock" ] || fail "expected the killed daemon to leave its socket (the case being tested)"
run "$W/run2.log"; p2=${pids[-1]}
for _ in $(seq 30); do answers && break; sleep 0.5; done
answers || fail "after a kill, the restarted daemon does not serve (stale socket?)"
kill -0 "$p2" 2>/dev/null || fail "the restarted daemon exited"
grep -q 'waiting' "$W/run2.log" && fail "it waited although dhcp was there"
echo "   cni-dhcp: a restart after a kill removes the stale socket and serves"
echo "cni-dhcp: PASS"
