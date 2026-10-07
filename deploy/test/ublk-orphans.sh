#!/usr/bin/env bash
# deploy/ublk-orphans.sh against a fake /sys/class/ublk-char and /proc (#125).
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
t="$(mktemp -d "${TMPDIR:-/tmp}/ublk-orphans.XXXXXX")"
trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $*"; exit 1; }
run() { UBLK_SYSFS="$t/sys" PROC_ROOT="$t/proc" "$here/ublk-orphans.sh"; }

# No ublk at all: nothing to say.
UBLK_SYSFS="$t/none" PROC_ROOT="$t/proc" "$here/ublk-orphans.sh" || fail "no ublk sysfs should pass"

mkdir -p "$t/sys" "$t/proc/100/fd" "$t/proc/200/fd"
: > "$t/sys/ublkc0"; : > "$t/sys/ublkc1"
ln -s /dev/ublkc0 "$t/proc/100/fd/5"
ln -s /dev/null "$t/proc/200/fd/0"

# Device 0 is served, device 1 is not.
out=$(run) && fail "an orphan should fail"
grep -q 'ublk device 1 ' <<< "$out" || fail "device 1 not named: $out"
grep -q 'ublk del -n 1' <<< "$out" || fail "no way to clear it given: $out"
! grep -q 'ublk device 0 ' <<< "$out" || fail "served device 0 named: $out"

# Both served: passes.
ln -s /dev/ublkc1 "$t/proc/200/fd/7"
run >/dev/null || fail "all served should pass"

# A daemon whose fd names a different device does not cover this one.
rm "$t/proc/200/fd/7"; ln -s /dev/ublkc10 "$t/proc/200/fd/7"
out=$(run) && fail "ublkc10 must not count for ublkc1"
grep -q 'ublk device 1 ' <<< "$out" || fail "device 1 not named: $out"

echo "PASS: ublk-orphans (none, served, orphan named with its clear command, no prefix match)"
