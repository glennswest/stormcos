#!/bin/bash
# sshd-unit — PID 1's sshd, and only one (#547, #521).
#
# boot.d 20-fedora `sshd` runs this on the fedora root (bound in at /mnt). It
# execs `sshd -D -e`, in the foreground, so PID 1 supervises the only sshd.
#
# Except while :22 is already held. After a reboot a second sshd appears
# seconds after the kubelet starts (rustkube-node#249, under investigation),
# and the unit's own sshd then failed to bind every 10 s for the rest of the
# run: the node never reached all-workloads-ready and the install failed. So
# while something listens on :22 this waits, says so once, and lets that one
# serve logins; when :22 is free it starts sshd as usual. The ssh-keys
# ConfigMap's port-22-holder names the holder, its parent and its cgroup.
PROC_TCP="${SSHD_UNIT_PROC_TCP:-/proc/net/tcp /proc/net/tcp6}"
held() {
    local f
    for f in $PROC_TCP; do
        [ -r "$f" ] && awk 'NR > 1 && $4 == "0A" && $2 ~ /:0016$/ { found = 1 } END { exit !found }' "$f" && return 0
    done
    return 1
}
said=
while held; do
    [ -n "$said" ] || { echo "sshd: :22 is already held by another process (rustkube-node#249); waiting for it to go"; said=1; }
    [ -n "${SSHD_UNIT_ONCE:-}" ] && exit 0
    sleep 5
done
[ -n "$said" ] && echo "sshd: :22 is free; starting"
exec /usr/sbin/sshd -D -e
