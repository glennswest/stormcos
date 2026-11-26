#!/usr/bin/env bash
# What a wedged node looks like from the inside (#1237): run by a person, as
# root, on a node whose apiserver (:6443) or engine (:9090) stopped answering,
# before anything reinstalls it.
#
#   ssh root@<node> 'bash -s' < deploy/test/node-wedge-collect.sh > wedge-<node>.txt
#
# The ssh session is a container: PID 1's view is /proc/1/root and
# /proc/1/mountinfo. Every read is bounded by `timeout`, because on a wedged
# node a read of a mount the engine no longer serves blocks forever. It reads
# only, changes nothing, and prints everything to stdout.
set -u
t() { timeout 10 "$@" 2>&1 || echo "  (gave up or failed: $*)"; }
section() { printf '\n===== %s\n' "$*"; }

section "when, uptime, load"
date -u; t cat /proc/uptime /proc/loadavg

section "memory and pressure (an OOM or a stall?)"
t grep -E 'MemTotal|MemFree|MemAvailable|Shmem|Mlocked|SwapTotal|SwapFree|Committed_AS' /proc/meminfo
for p in memory io cpu; do echo "-- $p"; t cat /proc/pressure/$p; done

section "the mount table (multiplied by a Bidirectional bind?)"
for n in 1 self; do echo "-- /proc/$n/mountinfo: $(t wc -l < /proc/$n/mountinfo) mounts"; done
echo "-- PID 1's most repeated mount points"
t awk '{print $5}' /proc/1/mountinfo | sort | uniq -c | sort -rn | head -25
echo "-- PID 1's shared peer groups with the most members"
t grep -o 'shared:[0-9]*' /proc/1/mountinfo | sort | uniq -c | sort -rn | head -10
echo "-- mount namespaces by mount count (the largest 10)"
for m in /proc/[0-9]*/mountinfo; do
    n=$(timeout 2 wc -l < "$m" 2>/dev/null) || continue
    pid=${m#/proc/}; pid=${pid%/mountinfo}
    echo "$n $pid $(tr '\0' ' ' < /proc/$pid/cmdline 2>/dev/null | cut -c1-80)"
done | sort -rn | awk '!seen[$1" "$3]++' | head -10

section "the kernel's log: OOM, hung tasks, mounts, ublk, I/O errors"
t dmesg -T | grep -Ei 'oom|out of memory|killed process|hung task|blocked for more than|mount|ublk|i/o error|nfs|segfault|stormblock' | tail -80
echo "-- the last 40 kernel lines"
t dmesg -T | tail -40

section "processes in D state (blocked in the kernel) and their kernel stacks"
for s in /proc/[0-9]*/stat; do
    pid=${s#/proc/}; pid=${pid%/stat}
    st=$(awk '{print $3}' "$s" 2>/dev/null) || continue
    [ "$st" = D ] || continue
    echo "-- $pid $(tr '\0' ' ' < /proc/$pid/cmdline 2>/dev/null | cut -c1-100)"
    timeout 2 cat /proc/$pid/stack 2>/dev/null | head -12
done

section "is the engine alive? (:9090, the node's ublk server)"
t pgrep -a -x stormblock
t ls /sys/block | grep -c ublk
for p in 9090 6443 9094; do
    printf -- '-- :%s ' "$p"; (exec 3<>/dev/tcp/127.0.0.1/$p) 2>/dev/null && echo accepts || echo refused
done

section "the nfsop CSI node plugin and nextnfs (the suspects)"
t pgrep -a -f 'nfsop|nextnfs'
echo "-- /var/lib/kubelet mounts in PID 1's table: $(t grep -c ' /var/lib/kubelet' /proc/1/mountinfo)"
t grep ' /var/lib/kubelet' /proc/1/mountinfo | awk '{print $5, $7, $8}' | sort | uniq -c | sort -rn | head -15

section "the apiserver's last lines"
for d in /proc/1/root/logs/rustkube-apiserver /proc/1/root/var/log/stormd; do
    [ -d "$d" ] || continue
    for f in $(timeout 5 ls -t "$d" 2>/dev/null | head -3); do echo "-- $d/$f"; timeout 5 tail -40 "$d/$f" 2>/dev/null; done
done
echo
echo "done: $(date -u)"
