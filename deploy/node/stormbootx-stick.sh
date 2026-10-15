#!/usr/bin/busybox sh
# Keep this node's stormbootx boot stick current, with nobody touching it
# (#589, owner 2026-10-14).
#
# A stick whose own updater is broken (stormbootx#148: no stick at v0.26 or
# older ever updated) still boots the node into stormcos, so the running node
# updates it: stormbootx-stick (stormbootx#151, the image member at
# /pallets/stormbootx-stick) finds the stick, reads its version and serial,
# fetches stormcentral's signed release, and applies it with the medium's own
# rules (never backwards, a failed serial refused, `update = off` left alone,
# local.conf kept, the trial recorded). It never touches a disk that is not a
# stormbootx stick or that holds a slab. Its outcome is
# /run/stormbootx-stick/status.json.
#
# This runs it once the node has a default route (it asks stormcentral over the
# network), then once a day. A node with no stick says so and checks again the
# next day. Every tool through busybox by name: PID 1's root has no applet
# links (#587).
#
# Test hooks: STICK_TOOL, STICK_BUSYBOX, STICK_ROUTE (a file standing in for
# /proc/net/route), STICK_INTERVAL, STICK_WAIT_MAX, STICK_ONCE=1.
set -u
bb=${STICK_BUSYBOX:-/usr/bin/busybox}
[ -x "$bb" ] || bb=busybox
tool=${STICK_TOOL:-/pallets/stormbootx-stick/bin/stormbootx-stick}
route=${STICK_ROUTE:-/proc/net/route}
interval=${STICK_INTERVAL:-86400}
wait_max=${STICK_WAIT_MAX:-600}

say() { echo "stormbootx-stick: $*"; }
idle() {
    [ "${STICK_ONCE:-}" = 1 ] && exit 0
    exec $bb sleep 2147483647
}

if [ ! -x "$tool" ]; then
    say "not carried by this release ($tool): nothing to do"
    idle
fi

# A default route: the destination column 00000000 in /proc/net/route.
waited=0
while ! $bb awk 'NR > 1 && $2 == "00000000" { found = 1 } END { exit !found }' "$route" 2>/dev/null; do
    if [ "$waited" -ge "$wait_max" ]; then
        say "no default route after ${wait_max}s: trying anyway"
        break
    fi
    $bb sleep 5
    waited=$((waited + 5))
done

while :; do
    "$tool"
    rc=$?
    [ "$rc" -eq 0 ] || say "exited $rc (see /run/stormbootx-stick/status.json); again in ${interval}s"
    [ "${STICK_ONCE:-}" = 1 ] && exit "$rc"
    $bb sleep "$interval"
done
