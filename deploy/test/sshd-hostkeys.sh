#!/bin/bash
# Each node's own ssh host keys (#1485, finding e59ffd125534): sshd-unit makes
# them once in control-data and keeps them; nothing comes from the golden.
#
#   sc-build deploy/test/sshd-hostkeys.sh
#
# Runs deploy/node/sshd-unit.sh as the unit does, with :22 free, no devpts or
# /root moves (SSHD_UNIT_ONCE), and SSHD_UNIT_PRINT to print sshd's arguments
# instead of exec'ing it.
set -euo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d "${TMPDIR:-/tmp}/hostkeys.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: sshd-hostkeys: $*" >&2; exit 1; }
: > "$T/tcp"
run() { SSHD_UNIT_ONCE=1 SSHD_UNIT_PRINT=1 SSHD_UNIT_PROC_TCP="$T/tcp" bash deploy/node/sshd-unit.sh; }

# With control-data: made in <kept>/ssh-host, handed to sshd with -h.
mkdir -p "$T/kept/root"
out=$(SSHD_UNIT_KEPT="$T/kept" run) || fail "the unit failed: $out"
grep -q "made this node's host keys" <<< "$out" || fail "no keys made on first start: $out"
for t in ed25519 ecdsa rsa; do
    f="$T/kept/ssh-host/ssh_host_${t}_key"
    [ -s "$f" ] && [ -s "$f.pub" ] || fail "no $t key pair in control-data"
    [ "$(stat -c %a "$f")" = 600 ] || fail "$t private key is $(stat -c %a "$f"), not 600"
    grep -q -- "-h $f" <<< "$out" || fail "sshd is not given $f: $out"
done
[ "$(stat -c %a "$T/kept/ssh-host")" = 700 ] || fail "the key directory is not 0700"
fp1=$(cat "$T"/kept/ssh-host/*.pub | sha256sum)
echo "   first start: three host keys made in control-data, 0600, given to sshd with -h"

# The next start (a reboot, an update, a keep-data reinstall): the same keys.
out=$(SSHD_UNIT_KEPT="$T/kept" run) || fail "the second start failed: $out"
! grep -q "made this node's host keys" <<< "$out" || fail "keys made again on the second start: $out"
[ "$(cat "$T"/kept/ssh-host/*.pub | sha256sum)" = "$fp1" ] || fail "the host keys changed across a restart"
echo "   second start: the same keys, nothing made"

# Two nodes: two identities.
mkdir -p "$T/other/root"
SSHD_UNIT_KEPT="$T/other" run > /dev/null || fail "the second node's unit failed"
cmp -s "$T/kept/ssh-host/ssh_host_ed25519_key.pub" "$T/other/ssh-host/ssh_host_ed25519_key.pub" \
    && fail "two nodes made the same host key"
echo "   two nodes: different host keys"

# No control-data: keys for this boot only, said.
out=$(SSHD_UNIT_KEPT="$T/none" SSHD_UNIT_HOSTKEYS="$T/run-keys" run) || fail "the unit failed without control-data: $out"
grep -q "last this boot only" <<< "$out" || fail "a boot-only identity is not said: $out"
[ -s "$T/run-keys/ssh_host_ed25519_key" ] || fail "no key made without control-data"
echo "   no control-data: keys made for this boot, and said"
echo "sshd-hostkeys: PASS"
