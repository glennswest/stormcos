#!/usr/bin/env bash
# deploy/node/stormbootx-stick.sh runs the stick updater when it can (#589).
#
#   sc-build deploy/test/stormbootx-stick.sh
#
# With a stub in place of stormbootx-stick (it records that it ran and exits
# with what it is told): a release without the tool says so and runs nothing;
# with no default route it waits, then tries anyway; with one it runs the tool
# once; a non-zero exit is said. BB and SCRIPT_PATH, as for the static-pod and
# boot-ok tests (#587): the stormpump stage runs this with the golden's own
# busybox and a PATH of only what the golden carries.
set -euo pipefail
cd "$(dirname "$0")/../.."
BB=${BB:-$(command -v busybox || true)}
[ -n "$BB" ] || { echo "SKIP: no busybox on this host"; exit 0; }
SCRIPT_PATH=${SCRIPT_PATH:-$PATH}
T=$(mktemp -d "${TMPDIR:-/tmp}/stick.XXXXXX"); trap 'rm -rf "$T"' EXIT
fails=0; bad() { echo "   [FAIL] $*"; fails=$((fails + 1)); }
printf 'Iface\tDestination\tGateway\neth0\t00000000\t0101A8C0\n' > "$T/route-up"
printf 'Iface\tDestination\tGateway\neth0\t0001A8C0\t00000000\n' > "$T/route-none"
cat > "$T/tool" << 'S'
#!/bin/sh
echo ran >> "${0%/*}/ran"
exit "${STUB_RC:-0}"
S
chmod +x "$T/tool"
run() {  # <route> [env…]; every output also to $T/all
    local route=$1; shift
    env -i PATH="$SCRIPT_PATH" STICK_BUSYBOX="$BB" STICK_ONCE=1 STICK_ROUTE="$route" STICK_WAIT_MAX=0 "$@" \
        "$BB" sh deploy/node/stormbootx-stick.sh 2>&1 | tee -a "$T/all"
    return "${PIPESTATUS[0]}"
}

out=$(run "$T/route-up" STICK_TOOL="$T/absent") || bad "not carried: exit $?"
grep -q 'not carried by this release' <<< "$out" || bad "not carried: not said: $out"
[ ! -e "$T/ran" ] || bad "not carried: something ran"

out=$(run "$T/route-none" STICK_TOOL="$T/tool") || bad "no route: exit $?"
grep -q 'no default route after 0s: trying anyway' <<< "$out" || bad "no route: not said: $out"
[ "$(cat "$T/ran" 2>/dev/null)" = ran ] || bad "no route: the tool did not run"
rm -f "$T/ran"

out=$(run "$T/route-up" STICK_TOOL="$T/tool") || bad "route: exit $?"
[ "$(cat "$T/ran" 2>/dev/null)" = ran ] || bad "route: the tool did not run once"
! grep -q 'no default route' <<< "$out" || bad "route: waited though there is a default route"
rm -f "$T/ran"

if out=$(run "$T/route-up" STICK_TOOL="$T/tool" STUB_RC=3); then bad "failure: exit 0"; fi
grep -q 'exited 3' <<< "$out" || bad "failure: not said: $out"

grep -h 'not found' "$T/all" && bad "a tool the script calls is not there (#587)"
[ "$fails" = 0 ] || { echo "FAIL: stormbootx-stick wrapper ($fails)"; exit 1; }
echo "PASS: stormbootx-stick wrapper ($BB): not carried, no route then anyway, one run, a failure said"
