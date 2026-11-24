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
# Healthy (#584): the engine answers /api/v1/health and the apiserver answers,
# and it is marked at once. Every boot the loader counts before that is a
# spent try, and three power cuts inside the old fixed 300 s left a node with
# nothing to boot (12.27 on pve: tries=0 ok=0, "nothing eligible to boot"), so
# the wait is as short as the proof. "The apiserver answers" is read from the
# states stormd writes for PID 1 (/run/stormpump/health.d, #458): a
# `namespace-default` read (the apiserver's own stormd before #559,
# stormcert's report after it) or the kubelet's `pods`, healthy or slow.
#
# The engine over TLS (#1546, #374): every call goes through
# `/sbin/init --request` (stormpump#318), https verified against the node CA
# alone, with the node token. busybox's wget cannot verify a CA. With no node
# CA yet (a node before its first stormcert), the call is plain http, said once,
# as PID 1's own engine line does (stormpump#200); the engine's `tls_mode`
# optional takes it, and `required` waits for every caller to be on https.
# A node whose apiserver never answers (a worker whose cluster is away) is
# still marked after SETTLE seconds of unbroken engine health, as before. A
# kernel that panics, a slab that does not come up, or an engine that
# crash-loops gets neither, and its pallet keeps counting down.
#
# Outcomes, each logged once:
#   - no stormuefi.pallet= from a loader older than 0.8.0 (which does not
#     count): nothing to mark.
#   - no stormuefi.pallet= though the loader is newer (another stormuefi.*
#     word is there) or the line is near the kernel's 2047 bytes: stormuefi
#     >= 0.8.1 leaves its own words out of a line they would overflow and still
#     counts the attempt (stormuefi#22). Nothing can mark that pallet, and it
#     will run out of tries: said as an ERROR, so it shows (#381).
#   - no modules for the running kernel (#828): the loader took a pallet from
#     another release, whose kernel the release's modules volume was not built
#     for, so no driver loads and the pod network cannot start. Said as an
#     ERROR at once, whatever else is up, and never marked: the engine and the
#     apiserver answer on such a boot, and marking it would prove the wrong
#     kernel and lock the node onto it.
#   - 404 from the engine, and it does not list the pallet: the pallet is on no
#     drive this node's engine holds. That is a network boot from a fresh clone,
#     whose tries start again at every claim: nothing to mark.
#   - 404 from the engine, which lists the pallet, on a boot whose slabs are
#     remote (handover.json: nvme-tcp://): the same network boot, the clone
#     read through its slab (12.64's first boot on pvetest1): nothing to mark.
#   - 404 from the engine, which lists the pallet, on any other boot (#828,
#     stormblock#552): it can read the local disk the pallet is on and cannot
#     mark it, so the pallet spends a try at every boot. An ERROR.
#   - 200: marked.
#
# stormpump restarts anything that exits, whatever its status (there is no
# run-once), so this ends by sleeping, and a restart within the same boot
# finds its marker in /run and goes straight back to sleep.
#
# The paths are variables so deploy/test/boot-ok.sh can run it against a
# stand-in engine.

# busybox by name for every tool: PID 1's root has no applet links (#587).
bb=${BOOT_OK_BUSYBOX:-/usr/bin/busybox}
[ -x "$bb" ] || bb=busybox
CMDLINE="${BOOT_OK_CMDLINE:-/proc/cmdline}"
ENGINE="${BOOT_OK_ENGINE:-https://127.0.0.1:9090}"
ENGINE_PLAIN="${BOOT_OK_ENGINE_PLAIN:-http://127.0.0.1:9090}"
CA="${BOOT_OK_CA:-/data/stormcert/ca.crt}"
REQUEST="${BOOT_OK_REQUEST:-/sbin/init}"
TOKEN="${BOOT_OK_TOKEN:-/run/stormblock/engine/api_token}"
RUNDIR="${BOOT_OK_RUNDIR:-/run/stormcos}"
SETTLE="${BOOT_OK_SETTLE:-300}"
STEP="${BOOT_OK_STEP:-5}"
HEALTHD="${BOOT_OK_HEALTHD:-/run/stormpump/health.d}"
MODULES="${BOOT_OK_MODULES:-/lib/modules}"
HANDOVER="${BOOT_OK_HANDOVER:-/run/stormblock/handover.json}"

log() { echo "boot-ok: $*"; }

# One call to the engine: eng METHOD TIMEOUT PATH. Prints the body; exits 0 on
# 2xx. stormpump's --request exits 22 on another status with `HTTP <code>` on
# stderr, and 7 when nothing answered or the certificate was refused.
tls=
eng() {
    if [ -n "$tls" ]; then
        "$REQUEST" --request -X "$1" --ca "$CA" --token-file "$TOKEN" --timeout "$2" "$ENGINE$3"
    else
        a=
        [ -r "$TOKEN" ] && a="Authorization: Bearer $($bb cat "$TOKEN")"
        if [ "$1" = POST ]; then
            $bb wget -q -T "$2" -O - ${a:+--header "$a"} --post-data '' "$ENGINE_PLAIN$3"
        else
            $bb wget -q -T "$2" -O - ${a:+--header "$a"} "$ENGINE_PLAIN$3"
        fi
    fi
}
# Which way, decided once: https once the node CA exists and the client is there.
pick_way() {
    if [ -s "$CA" ] && [ -x "$REQUEST" ]; then
        tls=1
        log "the engine is asked at $ENGINE, verified against $CA"
    else
        tls=
        log "no node CA at $CA yet (or no $REQUEST): the engine is asked in plain at $ENGINE_PLAIN (stormcos#1546)"
    fi
}
# The end of every path. BOOT_OK_ONESHOT=1 (the test) returns the status instead.
finish() {
    [ -n "${BOOT_OK_ONESHOT:-}" ] && exit "$1"
    # A failure exits after a pause, so stormpump restarts it and it tries again.
    [ "$1" -ne 0 ] && { $bb sleep 60; exit "$1"; }
    exec $bb sleep 2147483647
}

# A kernel the release's modules were not built for (#828). First, and before
# any wait: it is the reason the pod network will crash-loop, and the node's log
# should say so before the CNI agent does, in words that name the kernel.
kernel=$($bb uname -r)
if [ ! -e "$MODULES/$kernel/modules.dep" ]; then
    have=$($bb ls "$MODULES" 2>/dev/null | $bb tr '\n' ' ')
    log "ERROR: kernel $kernel has no modules on this node (the modules volume has: ${have:-nothing}), so no driver, veth or nf_tables loads on this boot and the pod network cannot start. The loader booted a pallet from another release (stormcos#828). Not marking it successful."
    finish 0
fi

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

# Does stormd say the apiserver answers? One item per object in its state
# files ({"updated", "items": [{"process", "api", …, "state"}, …]}).
api_answers() {
    for f in "$HEALTHD"/*.json; do
        [ -r "$f" ] || continue
        # Fields matched apart: their order in the file is serde's, not ours.
        $bb tr '}' '\n' < "$f" | $bb awk '/"state":"(healthy|slow)"/ &&
            (/"api":"(apiserver-)?namespace-default"/ || (/"api":"pods"/ && /"process":"kubelet"/)) { f = 1 }
            END { exit !f }' && return 0
    done
    return 1
}

log "booted pallet $pallet (disk ${disk:-?}); waiting for the engine and the apiserver (or ${SETTLE}s of engine health)"
pick_way
up=0
why=
while :; do
    [ -z "$tls" ] && [ -s "$CA" ] && [ -x "$REQUEST" ] && pick_way
    if eng GET 5 /api/v1/health > /dev/null 2>&1; then
        if api_answers; then why="the engine is healthy and the apiserver answers"; break; fi
        up=$((up + STEP))
        [ "$up" -ge "$SETTLE" ] && { why="${SETTLE}s of engine health, no apiserver answer seen"; break; }
    else
        up=0
    fi
    $bb sleep "$STEP"
done
log "$why"

# This boot's slabs are remote: it was a claim, and the pallet is forge's clone.
# Unreadable or absent says nothing, so a local disk that can't be marked still shows.
network_boot() {
    [ -r "$HANDOVER" ] || return 1
    $bb tr -d ' \n' < "$HANDOVER" | $bb sed 's/.*"slabs":\[//; s/\].*//' | $bb grep -q 'nvme-tcp://'
}

# The token appears once the engine has started, which it has by now.
out=$(eng POST 30 "/api/v1/pallets/$pallet/successful" 2>&1)
rc=$?
$bb mkdir -p "$RUNDIR"
if [ "$rc" -eq 0 ]; then
    log "marked pallet $pallet successful"
    : > "$marker"
    finish 0
fi
case "$out" in
    *404*)
        # Listing reads the disks the slabs came from as well as the drives, so
        # a pallet it shows on a boot from local slabs is one the engine has and
        # would not mark. A network boot lists its clone the same way.
        if ! network_boot && eng GET 30 "/api/v1/pallets/$pallet" > /dev/null 2>&1; then
            log "ERROR: the engine lists pallet $pallet but answers 404 to marking it, so it spends a try at every boot and the loader will fall back to an older one (stormblock#552, stormcos#828)"
            : > "$marker"
            finish 0
        fi
        log "pallet $pallet is not on a drive this node's engine holds (a network boot from a fresh clone): nothing to mark"
        : > "$marker"
        finish 0
        ;;
esac
# Anything else (401, 5xx, no answer) is a real failure: say so, and leave no
# marker, so the next restart of this task tries again.
log "could not mark pallet $pallet successful: $out"
finish 1
