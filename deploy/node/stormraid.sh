#!/usr/bin/busybox sh
# stormraid — the RaidSet controller on every node (#293, stormraid#8).
#
# stormraid assembles and serves this node's RAID sets over ublk, and keeps the
# storage.storm.io RaidSet objects in the apiserver in step with them. Run by
# PID 1 as a host task (boot.d 60-stormraid): it needs the host's /dev and
# /sys, raw access to the drives and ublk, as root.
#
# - **No drives and no --scan:** the daemon scans /sys/block (no udev on a
#   node; loop, ram, zram, dm, ublk, md, nbd, sr and fd left out), probes each
#   disk read-only and opens only those holding a stormraid member, so
#   stormblock's slab disks and the boot disk are only looked at
#   (stormraid >= v0.18.0).
# - **No --recovery** yet (stormraid#20 unverified on a real kernel).
# - **The node's name** is the kernel's hostname, which PID 1 has set from the
#   node manifest before anything starts. stormraid's own fallback reads
#   /etc/hostname, which is the DHCP name and may differ.
# - **The apiserver** on loopback, verified against the node CA, as
#   kube-system/stormraid (94-stormraid.yaml; the token minted into tier-0 by
#   the apiserver golden). It does not wait for it: sets are served at start,
#   and the controller connects when it can (every 5 s).
# - **Health:** http://127.0.0.1:9470/health ("ok N sets", or a 503 naming a
#   set that lost more drives than its parity).
#
# The host root has busybox but no applet links (no `cat`, 12.09, #293), so
# this uses only the shell itself: `read` is a builtin.
set -eu
read -r NODE < /proc/sys/kernel/hostname
# Its CA and token come from stormcert's first-boot mints, which may not have
# run yet: wait for both, quietly, instead of starting and printing "failed to
# load certificate authority; retrying" on every first boot (#548, #545).
# `[ -s ]` is the shell's own test; busybox's sleep is called as an applet.
while ! { [ -s /data/stormcert/ca.crt ] && [ -s /data/stormcert/stormraid.token ]; }; do
    /usr/bin/busybox sleep 1
done
exec /pallets/stormraid/bin/stormraid daemon --kube \
    --node "$NODE" \
    --kube-apiserver https://127.0.0.1:6443 \
    --kube-ca /data/stormcert/ca.crt \
    --kube-token-file /data/stormcert/stormraid.token \
    --http 127.0.0.1:9470
