#!/usr/bin/busybox sh
# cni-plugins — the standard CNI plugins into /opt/cni/bin, every boot (#495).
#
# A pod's NetworkAttachmentDefinitions (stormcos#249) are run by the kubelet
# itself, one CNI ADD each, with plugins from /opt/cni/bin (rustkube-node#233).
# That directory is the node's writable cni-bin volume, which Cilium or flowsdn
# fill with their own plugin when they start; the standard ones (bridge,
# macvlan, ipvlan, vlan, host-local, static, dhcp, tuning, …) come from the
# read-only cni-plugins golden at /pallets/cni-plugins/bin, upstream's static
# release as pinned (deploy/upstream-pins.txt, #447). Copied every boot, so a
# release's plugins replace the last release's, and before the network agent
# starts. Cilium's and flowsdn's own copy-in write only their files.
#
# PID 1 restarts anything that exits, so this sleeps when done. The host root
# has busybox but no applet links: every tool is `$bb <applet>`.
bb=/usr/bin/busybox
src=/pallets/cni-plugins/bin
dst=/opt/cni/bin
if [ ! -d "$src" ]; then
    echo "cni-plugins: no $src (this release carries no cni-plugins golden): nothing copied"
    exec $bb sleep 2147483647
fi
n=0
for p in "$src"/*; do
    b=${p##*/}
    # Through a temporary name and a rename, so a running ADD never sees half a binary.
    $bb cp "$p" "$dst/.$b.new" && $bb chmod 755 "$dst/.$b.new" && $bb mv -f "$dst/.$b.new" "$dst/$b" && n=$((n + 1))
done
echo "cni-plugins: $n plugins in $dst"
exec $bb sleep 2147483647
