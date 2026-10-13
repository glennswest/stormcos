#!/usr/bin/env bash
# deploy/node/timesync.sh against a stub busybox (#213).
#
#   sc-build deploy/test/timesync.sh
#
# The stub answers `date +%s` with a clock the case chooses, and records every
# call, so each case checks what the script asked for: the build-date floor,
# the server order, the ntpd command, and the RTC write-back from ntpd's -S
# hook. Then the real busybox parses the script.
set -euo pipefail
cd "$(dirname "$0")/../.."
WORK=$(mktemp -d "${TMPDIR:-/tmp}/timesync.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
S=deploy/node/timesync.sh

cat > "$WORK/bb" << 'STUB'
#!/bin/sh
echo "$*" >> "$STUB_LOG"
case "$1" in
    date) [ "$2" = "+%s" ] && { echo "$STUB_NOW"; exit 0; }; exit 0 ;;
    cat) shift; exec cat "$@" ;;
    hwclock) exit "${STUB_HWCLOCK_RC:-0}" ;;
esac
exit 0
STUB
chmod +x "$WORK/bb"
export STUB_LOG="$WORK/calls" TIMESYNC_BB="$WORK/bb" TIMESYNC_SELF=/usr/libexec/stormcos/timesync
FLOOR=1790000000   # 2026-09-21

fails=0
ok()  { echo "   [ok] $*"; }
bad() { echo "   [FAIL] $*"; fails=$((fails + 1)); }
run() { : > "$STUB_LOG"; out=$(sh "$S" "$@" 2>&1); }

# 1. A clock before the build date is set to the build date, loudly.
echo "10.1.2.3 10.1.2.4" > "$WORK/servers"
STUB_NOW=946684800 TIMESYNC_FLOOR=$FLOOR TIMESYNC_SERVERS_FILE="$WORK/servers" TIMESYNC_PRINT=1 run
grep -q "^date -u -s @$FLOOR$" "$STUB_LOG" && grep -q 'CLOCK IS WRONG' <<< "$out" \
    && ok "a 2000-01-01 clock is set to the build date, and says so" || bad "floor: $out / $(cat "$STUB_LOG")"

# 2. A clock after the build date is left alone.
STUB_NOW=1795000000 TIMESYNC_FLOOR=$FLOOR TIMESYNC_SERVERS_FILE="$WORK/servers" TIMESYNC_PRINT=1 run
! grep -q '^date -u -s' "$STUB_LOG" && ! grep -q 'CLOCK IS WRONG' <<< "$out" \
    && ok "a plausible clock is not touched" || bad "no floor: $(cat "$STUB_LOG")"

# 3. ntpd: kept running, the -S hook, DHCP servers first, then the fixed ones.
cmd=$(grep "ntpd" <<< "$out")
want="$WORK/bb ntpd -n -S /usr/libexec/stormcos/timesync -p 10.1.2.3 -p 10.1.2.4 -p 162.159.200.1 -p 216.239.35.0 -p pool.ntp.org -p time.cloudflare.com"
[ "$cmd" = "$want" ] && ok "ntpd -n -S hook, DHCP servers then the fallback" || bad "ntpd: '$cmd'"

# 4. No DHCP servers: the fallback alone; a server offered twice appears once.
STUB_NOW=1795000000 TIMESYNC_FLOOR=$FLOOR TIMESYNC_SERVERS_FILE="$WORK/none" TIMESYNC_PRINT=1 run
grep -q "ntpd -n -S /usr/libexec/stormcos/timesync -p 162.159.200.1 " <<< "$out" && ok "no DHCP servers: the fixed list" || bad "fallback: $out"
echo "162.159.200.1" > "$WORK/dup"
STUB_NOW=1795000000 TIMESYNC_FLOOR=$FLOOR TIMESYNC_SERVERS_FILE="$WORK/dup" TIMESYNC_PRINT=1 run
[ "$(grep -o -- '-p 162.159.200.1' <<< "$out" | wc -l)" = 1 ] && ok "a server offered twice is asked once" || bad "dup: $out"

# 5. The -S hook: a step is logged with its size and the RTC is written.
offset=37.25 stratum=2 run step
grep -q '^hwclock -w -u$' "$STUB_LOG" && grep -q 'clock stepped by 37.25 s from NTP (stratum 2)' <<< "$out" \
    && ok "step: logs the size, writes the hardware clock" || bad "step: $out"
run periodic
grep -q '^hwclock -w -u$' "$STUB_LOG" && [ -z "$out" ] && ok "every 11 min: writes the hardware clock, quietly" || bad "periodic: '$out'"
run stratum
grep -q '^hwclock -w -u$' "$STUB_LOG" && ok "stratum change: writes the hardware clock" || bad "stratum: $out"
run unsync
! grep -q hwclock "$STUB_LOG" && ok "unsync: leaves the hardware clock alone" || bad "unsync wrote the RTC"
STUB_HWCLOCK_RC=1 offset=1 run step
grep -q 'could not write the hardware clock' <<< "$out" && ok "an RTC that can't be written says so" || bad "rtc fail: $out"

# 6. The floor placeholder is replaced at build time, and busybox can parse it.
grep -q '@BUILD_FLOOR@' "$S" && ok "the script carries the floor placeholder the build fills" || bad "no placeholder"
if command -v busybox > /dev/null; then
    busybox sh -n "$S" && ok "busybox sh parses it" || bad "busybox sh -n"
fi

[ "$fails" -eq 0 ] || { echo "FAIL: $fails case(s)"; exit 1; }
# #560: the fallback list names no server twice, and a single timed-out reply
# is dropped while a server that never answered is still said.
grep -q 'time.cloudflare.com' <<< "$(grep '^FALLBACK=' deploy/node/timesync.sh)" && { echo "FAIL: time.cloudflare.com duplicates 162.159.200.1 (#560)"; exit 1; }
filtered=$(printf '%s\n' "ntpd: timed out waiting for 149.28.61.105, reach 0x7e, next query in 33s" \
    "ntpd: timed out waiting for 10.9.9.9, reach 0x00, next query in 32s" "ntpd: setting time to 2026-10-13" \
    | TIMESYNC_FILTER=1 sh deploy/node/timesync.sh)
grep -q '149.28.61.105' <<< "$filtered" && { echo "FAIL: a single timeout reached the console (#560)"; exit 1; }
grep -q 'reach 0x00' <<< "$filtered" && grep -q 'setting time' <<< "$filtered" || { echo "FAIL: the filter dropped a line it should keep (#560)"; exit 1; }
echo "   ntpd output: single timeouts dropped, never-answered and other lines kept; no duplicate peer"
echo "PASS: timesync"
