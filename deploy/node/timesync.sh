#!/usr/bin/busybox sh
# timesync — keep the node's clock, and the hardware clock with it (#213).
#
# The X9 blades have no RTC battery: after any power cut the hardware clock is
# wrong, the kernel starts from it, and everything that checks time before
# NTP has run sees a date that may be years off — certificates rejected as not
# yet valid, leases and TTLs misbehaving, logs out of order.
#
# Three things, in order:
#
#   1. **A floor.** If the clock is before this release was built, it is
#      certainly wrong: set it to the build date and say so loudly. A clock a
#      few days slow is better than one from 2000 while NTP is still answering.
#   2. **NTP, kept.** busybox ntpd stays up (-n). Servers: the ones DHCP
#      offered (option 42, written by the initramfs to /run/ntp-servers), then
#      fixed addresses that answer without DNS, then names.
#   3. **The RTC written back.** ntpd runs this script again (-S) after it
#      steps the clock, when the stratum changes, and every 11 minutes; each
#      time the hardware clock is written (UTC), so the next boot starts close
#      even before NTP. A step is logged with its size.
#
# The *early* step, before stormcert and fastetcd start, is the initramfs's
# (stormblock): PID 1 starts this in parallel with everything else and
# nothing here can make another unit wait for it.
#
# Paths and the floor are variables so deploy/test/timesync.sh can run this
# against a stub busybox.

bb="${TIMESYNC_BB:-/usr/bin/busybox}"
[ -x "$bb" ] || bb=busybox
SERVERS_FILE="${TIMESYNC_SERVERS_FILE:-/run/ntp-servers}"
# The release's build time, written in when the golden is built.
FLOOR="${TIMESYNC_FLOOR:-@BUILD_FLOOR@}"
SELF="${TIMESYNC_SELF:-/usr/libexec/stormcos/timesync}"
# Addresses that answer without DNS (Cloudflare's, Google's), then the pool.
# Not time.cloudflare.com as well: it is 162.159.200.1, and ntpd said
# "duplicate peer" on every boot (#560).
FALLBACK="162.159.200.1 216.239.35.0 pool.ntp.org"

log() { echo "timesync: $*"; }

# busybox ntpd says "timed out waiting for <server>" on stderr for every
# reply that did not come, and has no log level for it: one lost UDP answer
# from a public server is normal, and it was the console's only timesync
# noise (#560, #545). Dropped, unless the server has never answered
# (reach 0x00), which is worth a line. Everything else is passed on.
quiet() {
    while IFS= read -r l; do
        case "$l" in
            *"timed out waiting for "*"reach 0x00"*) echo "$l" ;;
            *"timed out waiting for "*) ;;
            *) echo "$l" ;;
        esac
    done
}
if [ -n "${TIMESYNC_FILTER:-}" ]; then
    quiet
    exit 0
fi


case "${1:-}" in
    step|stratum|periodic)
        # Called by ntpd (-S) with offset, stratum, freq_drift_ppm and
        # poll_interval in the environment.
        if [ "$1" = step ]; then
            log "clock stepped by ${offset:-?} s from NTP (stratum ${stratum:-?})"
        fi
        if $bb hwclock -w -u 2>/dev/null; then
            [ "$1" = periodic ] || log "hardware clock written ($1)"
        else
            log "could not write the hardware clock ($1)"
        fi
        exit 0
        ;;
    unsync)
        log "NTP lost synchronisation; leaving the hardware clock alone"
        exit 0
        ;;
esac

now=$($bb date +%s)
case "$FLOOR" in
    ''|*[!0-9]*) ;;
    *)
        if [ "$now" -lt "$FLOOR" ]; then
            log "CLOCK IS WRONG: $($bb date -u -d "@$now" '+%Y-%m-%d %H:%M:%S' 2>/dev/null || echo "$now") is before this release was built; setting it to the build date until NTP answers"
            $bb date -u -s "@$FLOOR" >/dev/null 2>&1 \
                || log "could not set the clock to the build date"
        fi
        ;;
esac

servers=
[ -s "$SERVERS_FILE" ] && servers=$($bb cat "$SERVERS_FILE")
peers=
for s in $servers $FALLBACK; do
    case " $peers " in *" -p $s "*) ;; *) peers="$peers -p $s" ;; esac
done
log "servers:${servers:+ $servers (DHCP)} then $FALLBACK"

if [ -n "${TIMESYNC_PRINT:-}" ]; then
    echo "$bb ntpd -n -S $SELF$peers"
    exit 0
fi
# shellcheck disable=SC2086
$bb ntpd -n -S "$SELF" $peers 2>&1 | quiet
