#!/bin/bash
# build-goldens.sh's seal refuses a golden that carries ssh host keys (#1739).
# Runs the script's own seal() (extracted, not copied) on a stand-in golden in
# stage mode: one with a host key must stop the build (exit, not return, so a
# caller under || cannot carry on); one without is sealed as before.
#
#   sc-build deploy/test/seal-hostkeys.sh
set -euo pipefail
cd "$(dirname "$0")/../.."
T=$(mktemp -d "${TMPDIR:-/tmp}/seal-hk.XXXXXX")
trap 'rm -rf "$T"' EXIT
fail() { echo "FAIL: seal-hostkeys: $*" >&2; exit 1; }
awk '/^seal\(\) \{/{f=1} f{print} f&&/^}/{exit}' deploy/build-goldens.sh > "$T/seal.sh"
grep -q 'ssh_host_' "$T/seal.sh" || fail "build-goldens.sh's seal() has no host-key refusal"
cat > "$T/run.sh" << RUN
set -euo pipefail
GOLDEN_STATE="$T/state"; STAGE_DIR="$T/stage"
stage_record() { echo "recorded \$1"; }
source "$T/seal.sh"
blank() { seal "\$1" || echo "carried on"; }   # a caller under ||, as blank_golden's are
blank "\$1"
echo "after seal"
RUN
mkdir -p "$T/state" "$T/stage"
# Clean: sealed.
mkdir -p "$T/g1/etc/ssh"; touch "$T/g1/etc/ssh/sshd_config"; echo g1 > "$T/state/g1.owner"
out=$(bash "$T/run.sh" "$T/g1" 2>&1) || fail "a golden with no host key was refused: $out"
grep -q "recorded g1" <<< "$out" || fail "the clean golden was not recorded: $out"
# Host keys: refused, and the build stops even under ||.
mkdir -p "$T/g2/etc/ssh"; touch "$T/g2/etc/ssh/ssh_host_ed25519_key" "$T/g2/etc/ssh/ssh_host_ed25519_key.pub"; echo fedora > "$T/state/g2.owner"
if out=$(bash "$T/run.sh" "$T/g2" 2>&1); then fail "a golden with host keys was sealed: $out"; fi
grep -q "fedora: carries ssh host keys, refusing to seal it (#1739): etc/ssh/ssh_host_ed25519_key" <<< "$out" || fail "the refusal does not name the golden and its keys: $out"
! grep -qE "recorded|carried on|after seal" <<< "$out" || fail "the build went on after the refusal: $out"
echo "   seal: a golden with ssh host keys stops the build, named, even under ||; a clean one is sealed"
echo "seal-hostkeys: PASS"
