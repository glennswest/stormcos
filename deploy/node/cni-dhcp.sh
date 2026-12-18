#!/usr/bin/busybox sh
# cni-dhcp — the CNI `dhcp` IPAM daemon on every node (#913, network-operator#32).
#
# A NetworkAttachmentDefinition with `"ipam": {"type": "dhcp"}` (network-
# operator's VLAN address type `dhcp`) runs the `dhcp` plugin from the cni-bin
# volume (/opt/cni/bin, containernetworking/plugins as pinned in
# upstream-pins.txt). The plugin does nothing itself: it asks this daemon over
# /run/cni/dhcp.sock, and the daemon enters the pod's network namespace, runs
# the DHCP exchange on the pod's interface and keeps renewing the lease until
# the pod's DEL. Without it a pod on a `dhcp` VLAN waits with
# "dial unix /run/cni/dhcp.sock: connect: no such file or directory".
#
# Run by PID 1 as a host task (boot.d 64-cni-dhcp), which is what upstream's
# host service is, because it needs three things of the host's:
# - **/run:** the kubelet (rustkube-node) binds the host's /run at /run, so the
#   plugin it runs dials the host's /run/cni/dhcp.sock.
# - **The PID namespace and /proc:** a pod's netns is named by its holder
#   process, /proc/<pid>/ns/net (rustkube-node stormpump_runtime.rs), so the
#   daemon must see the host's PIDs to open it.
# - **Root:** entering another netns (setns) and raw DHCP sockets.
# So no -hostprefix: the paths the plugin passes are already the host's.
#
# cni-bin is a data volume mounted at /opt/cni/bin by PID 1, and a release
# without one (or a boot where it is late) has no `dhcp`: this waits for it and
# says so once, rather than exit and be restarted every second. A socket left
# by the last run (the daemon killed, PID 1 restarting it) is removed first,
# or the new one cannot bind; PID 1 runs one of these, so it is never another
# live daemon's. The directory is made here, for the first boot.
#
# Every tool through busybox by name: PID 1's root has no applet links (#587).
#
# Test hooks: CNI_DHCP_BIN, CNI_DHCP_SOCKET, CNI_DHCP_BUSYBOX,
# CNI_DHCP_INTERVAL.
set -u
bb=${CNI_DHCP_BUSYBOX:-/usr/bin/busybox}
[ -x "$bb" ] || bb=busybox
bin=${CNI_DHCP_BIN:-/opt/cni/bin/dhcp}
sock=${CNI_DHCP_SOCKET:-/run/cni/dhcp.sock}
interval=${CNI_DHCP_INTERVAL:-10}

said=
while [ ! -x "$bin" ]; do
    [ -n "$said" ] || echo "cni-dhcp: no $bin (the cni-bin volume) yet; waiting"
    said=1
    "$bb" sleep "$interval"
done
[ -z "$said" ] || echo "cni-dhcp: $bin is here"

"$bb" mkdir -p "${sock%/*}"
"$bb" rm -f "$sock"
echo "cni-dhcp: serving dhcp IPAM on $sock"
exec "$bin" daemon -socketpath "$sock"
