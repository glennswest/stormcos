#!/usr/bin/env bash
# The VGA console screens' script (#218): extracted from build-goldens.sh as the
# fedora golden would carry it, and run against stand-ins: the banner by
# with "no console login", and never a getty (banner only, #513).
set -euo pipefail
cd "$(dirname "$0")/../.."
W=$(mktemp -d "${TMPDIR:-/tmp}/console-vt.XXXXXX"); trap 'rm -rf "$W"' EXIT
awk "/<< 'VT'\$/{f=1; next} /^VT\$/{f=0} f" deploy/build-goldens.sh > "$W/console-vt"
bash -n "$W/console-vt"
fail() { echo "FAIL: $*"; exit 1; }
printf 'storm-1 · 12.12 · eth0 192.0.2.10 · http://192.0.2.10:9094/\n' > "$W/issue"
printf '#!/bin/sh\necho "agetty $*" > %s/agetty.called\n' "$W" > "$W/agetty"; chmod +x "$W/agetty"
echo 'console=tty0 root=/dev/ublkb0 rw' > "$W/cmdline"
out=$(CONSOLE_VT_CMDLINE="$W/cmdline" CONSOLE_VT_ISSUE="$W/issue" CONSOLE_VT_AGETTY="$W/agetty" CONSOLE_VT_ONCE=1 bash "$W/console-vt" tty1)
grep -q 'storm-1 · 12.12' <<< "$out" || fail "the banner is not shown: $out"
grep -q 'No console login on this screen: use the console at :9094, or sc.' <<< "$out" || fail "no 'how to get in' line"
[ ! -e "$W/agetty.called" ] || fail "a getty ran without stormcos.console=shell"
echo "   default: banner + no console login, no getty"
# Banner only (#218, #513): even with stormcos.console=shell on the command
# line, no getty.
echo 'console=tty0 root=/dev/ublkb0 rw stormcos.console=shell' > "$W/cmdline"
CONSOLE_VT_CMDLINE="$W/cmdline" CONSOLE_VT_ISSUE="$W/issue" CONSOLE_VT_AGETTY="$W/agetty" CONSOLE_VT_ONCE=1 bash "$W/console-vt" tty3 > /dev/null
[ ! -e "$W/agetty.called" ] || fail "a getty ran on a VT: the shell there is the debug mode's (#513)"
! grep -q agetty "$W/console-vt" || fail "console-vt can start a getty (#513)"
echo "   stormcos.console=shell: still banner only"
echo "PASS: console-vt"
