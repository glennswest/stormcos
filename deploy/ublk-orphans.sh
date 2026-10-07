#!/usr/bin/env bash
# Name ublk devices whose daemon is gone, before anything calls `sync` (#125).
#
# A ublk device is served by the process that holds its control node
# /dev/ublkc<N> open. When that process dies without deleting the device (a
# failed stormblock test, stormblock#135), the device stays, quiesced, and the
# next system-wide `sync` waits on it for ever: on 2026-09-24 a golden build
# sat behind one for four hours. So a build that calls `sync` checks first, and
# stops naming the devices rather than hang.
#
# A device is an orphan when no process has /dev/ublkc<N> open. Reading other
# processes' fds needs root, which is the only case that calls this (a staged
# build syncs its own filesystem only, `sync -f`).
#
# Exit 0: none. Exit 1: each orphan on stdout, one line, with how to clear it.
# UBLK_SYSFS and PROC_ROOT point elsewhere for the test (deploy/test/ublk-orphans.sh).
set -uo pipefail
sysfs="${UBLK_SYSFS:-/sys/class/ublk-char}"
proc="${PROC_ROOT:-/proc}"

[ -d "$sysfs" ] || exit 0
# Without root, other processes' fds are unreadable and every served device
# would look orphaned. Say so rather than guess.
if [ "$(id -u)" != 0 ] && [ -z "${PROC_ROOT:-}" ]; then
    echo "ublk-orphans: not root, cannot see which process serves each device; not checked" >&2
    exit 0
fi
held=$(for fd in "$proc"/[0-9]*/fd/*; do readlink "$fd" 2>/dev/null; done | grep -E '^/dev/ublkc[0-9]+$' | sort -u)
orphans=0
for c in "$sysfs"/ublkc*; do
    [ -e "$c" ] || continue
    n="${c##*ublkc}"
    if ! grep -qx "/dev/ublkc$n" <<< "$held"; then
        echo "ublk device $n (/dev/ublkb$n): no process holds /dev/ublkc$n, so its daemon is gone; a sync would wait on it for ever. Clear it with: ublk del -n $n"
        orphans=$((orphans + 1))
    fi
done
[ "$orphans" -eq 0 ]
