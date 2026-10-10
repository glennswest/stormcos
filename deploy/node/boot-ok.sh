#!/usr/bin/busybox sh
# boot-ok — mark the boot pallet this node booted from successful (#130).
#
# stormuefi (from 0.7.0) counts boot attempts: before starting a pallet's
# kernel it decrements the pallet's tries_left in the GPT, unless the pallet is
# marked successful, and a pallet at 0 tries is no longer a candidate. So a disk
# booted more than three times without being re-cloned (an installed node's
# local pallets, stormblock#123) has nothing left to boot unless the running
# node says "this one works". This is that: once the node has been healthy for
# a while, it asks its engine to mark the pallet successful.
#
# Which pallet: stormuefi 0.8.0 ends every kernel's command line with
# `stormuefi.pallet=<partition GUID> stormuefi.disk=<disk GUID>` (stormuefi#13).
# Nothing else tells the node, and guessing from content is unsafe: our
# command line is the same in every release, so a node on the old kernel would
# mark the new, unproven pallet and defeat the fallback.
#
# Healthy: the engine answers /api/v1/health for SETTLE seconds without a
# break. A kernel that panics, a slab that does not come up, or an engine that
# crash-loops never gets there, and its pallet keeps counting down to the
# fallback. What runs above the engine is not the boot pallet's to prove.
#
# Outcomes, each logged once:
#   - no stormuefi.pallet= from a loader older than 0.8.0 (which does not
#     count): nothing to mark.
#   - no stormuefi.pallet= though the loader is newer (another stormuefi.*
#     word is there) or the line is near the kernel's 2047 bytes: stormuefi
#     >= 0.8.1 leaves its own words out of a line they would overflow and still
#     counts the attempt (stormuefi#22). Nothing can mark that pallet, and it
#     will run out of tries: said as an ERROR, so it shows (#381).
#   - 404 from the engine: the pallet is not on a drive this node's engine
#     holds. That is a network boot from a fresh clone, whose tries start
#     again at every claim: nothing to mark.
#   - 200: marked.
#
# stormpump restarts anything that exits, whatever its status (there is no
# run-once), so this ends by sleeping, and a restart within the same boot
# finds its marker in /run and goes straight back to sleep.
#
# The paths are variables so deploy/test/boot-ok.sh can run it against a
# stand-in engine.

bb=/usr/bin/busybox
[ -x "$bb" ] || bb=busybox
CMDLINE="${BOOT_OK_CMDLINE:-/proc/cmdline}"
ENGINE="${BOOT_OK_ENGINE:-http://127.0.0.1:9090}"
TOKEN="${BOOT_OK_TOKEN:-/run/stormblock/engine/api_token}"
RUNDIR="${BOOT_OK_RUNDIR:-/run/stormcos}"
SETTLE="${BOOT_OK_SETTLE:-300}"
STEP="${BOOT_OK_STEP:-10}"

log() { echo "boot-ok: $*"; }
# The end of every path. BOOT_OK_ONESHOT=1 (the test) returns the status instead.
finish() {
    [ -n "${BOOT_OK_ONESHOT:-}" ] && exit "$1"
    # A failure exits after a pause, so stormpump restarts it and it tries again.
    [ "$1" -ne 0 ] && { $bb sleep 60; exit "$1"; }
    exec $bb sleep 2147483647
}

pallet=
disk=
newer=
for w in $($bb cat "$CMDLINE"); do
    case "$w" in
        stormuefi.pallet=*) pallet="${w#stormuefi.pallet=}" ;;
        stormuefi.disk=*) disk="${w#stormuefi.disk=}"; newer=1 ;;
        stormuefi.*) newer=1 ;;
    esac
done
if [ -z "$pallet" ]; then
    len=$($bb wc -c < "$CMDLINE" | $bb tr -d ' ')
    # 54 bytes are `stormuefi.pallet=<GUID>` and its space: a line within that
    # of 2047 could not have taken it.
    if [ -n "$newer" ] || [ "${len:-0}" -ge 1990 ]; then
        log "ERROR: no stormuefi.pallet= on a ${len}-byte command line$( [ -n "$newer" ] && echo ' from a stormuefi that writes its own words'): the loader left its identity out for length (stormuefi >= 0.8.1) and still counts this pallet's boots, so it cannot be marked and will run out of tries (stormcos#381)"
    else
        log "no stormuefi.pallet= on the command line (a loader older than stormuefi 0.8.0, which does not count boots): nothing to mark"
    fi
    finish 0
fi

marker="$RUNDIR/boot-ok.$pallet"
if [ -e "$marker" ]; then
    finish 0
fi

log "booted pallet $pallet (disk ${disk:-?}); waiting for ${SETTLE}s of engine health"
up=0
while [ "$up" -lt "$SETTLE" ]; do
    if $bb wget -q -T 5 -O /dev/null "$ENGINE/api/v1/health" 2>/dev/null; then
        up=$((up + STEP))
    else
        up=0
    fi
    $bb sleep "$STEP"
done

# The token appears once the engine has started, which it has by now.
auth=
[ -r "$TOKEN" ] && auth="Authorization: Bearer $($bb cat "$TOKEN")"
out=$($bb wget -q -T 30 -O - ${auth:+--header "$auth"} --post-data '' \
    "$ENGINE/api/v1/pallets/$pallet/successful" 2>&1)
rc=$?
$bb mkdir -p "$RUNDIR"
if [ "$rc" -eq 0 ]; then
    log "marked pallet $pallet successful"
    : > "$marker"
    finish 0
fi
case "$out" in
    *404*)
        log "pallet $pallet is not on a drive this node's engine holds (a network boot from a fresh clone): nothing to mark"
        : > "$marker"
        finish 0
        ;;
esac
# Anything else (401, 5xx, no answer) is a real failure: say so, and leave no
# marker, so the next restart of this task tries again.
log "could not mark pallet $pallet successful: $out"
finish 1
