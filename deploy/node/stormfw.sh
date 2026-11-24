#!/usr/bin/busybox sh
# stormfw — the node host firewall's boot window and controller (#877,
# stormcos#558, stormfw#1).
#
# Run by PID 1 as a host task (boot.d 58-stormfw) from the stormfw image
# member (/pallets/stormfw): `stormfw run` on the host network, as root, with
# the host's capabilities (CAP_BPF and CAP_NET_ADMIN among them), early in
# boot. It attaches a tc ingress program to every uplink holding the default
# HostFirewallPolicy until the network backend (Cilium or flowsdn) enforces,
# then hands over and keeps the backend's cluster-wide policy in step with the
# HostFirewallPolicy objects (95-stormfw*.yaml).
#
# - **The node network** is worked out here from the uplink: the first global
#   IPv4 address on an interface that is not loopback, a pod/CNI device or a
#   VM tap, as its network (address & mask). The boot program judges packets
#   to the node's own addresses only, and takes the node network for "nodes".
# - **The pod network** is 10.0.0.0/8 on both flavours: Cilium's
#   cluster-pool-ipv4-cidr (50-cilium-config.yaml) and every flowsdn pod pool
#   (63-flowsdn-masquerade.yaml).
# - **The apiserver** on loopback, verified against the node CA, as
#   kube-system/stormfw's token (95-stormfw.yaml; minted into tier-0 by the
#   apiserver golden as stormfw.token). kube-rs re-reads a kubeconfig
#   tokenFile, so a renewed token is taken up; until it exists this waits.
# - **audit**: the default policy is in audit until the enforce release
#   (#877 (B), docs/SECURITY.md).
#
# The host root has busybox but no applet links, so applets are called as
# `/usr/bin/busybox <applet>` and only shell builtins are used otherwise.
set -eu
BB="${STORMFW_UNIT_BB-/usr/bin/busybox}"
SFW="${STORMFW_UNIT_ROOT:-/pallets/stormfw}"
read -r NODE < "${STORMFW_UNIT_HOSTNAME:-/proc/sys/kernel/hostname}"

# addr/prefix -> network/prefix, in the shell.
network_of() {
    local a="${1%/*}" p="${1#*/}" o1 o2 o3 o4 ip mask n
    IFS=. read -r o1 o2 o3 o4 << EOF
$a
EOF
    ip=$(( (o1 << 24) | (o2 << 16) | (o3 << 8) | o4 ))
    mask=$(( p == 0 ? 0 : (0xffffffff << (32 - p)) & 0xffffffff ))
    n=$(( ip & mask ))
    echo "$(( (n >> 24) & 255 )).$(( (n >> 16) & 255 )).$(( (n >> 8) & 255 )).$(( n & 255 ))/$p"
}

node_cidr() {
    # `ip -o -4 addr show scope global`: "2: eth0    inet 192.168.31.172/20 brd …"
    local line ifname addr
    while read -r line; do
        set -- $line
        ifname="${2%:}"; addr="$4"
        case "$ifname" in
            lo|cilium*|lxc*|veth*|flowsdn*|vxlan*|geneve*|tap*|vnet*|virbr*|docker*|cni*) continue ;;
        esac
        network_of "$addr"
        return 0
    done
    return 1
}

if [ -n "${STORMFW_UNIT_IP_OUTPUT:-}" ]; then
    NODE_CIDR=$(node_cidr < "$STORMFW_UNIT_IP_OUTPUT") || NODE_CIDR=""
else
    NODE_CIDR=$($BB ip -o -4 addr show scope global | node_cidr) || NODE_CIDR=""
fi
[ -n "$NODE_CIDR" ] || { echo "stormfw: no global IPv4 address on an uplink; cannot tell the node network"; exit 1; }

TIER0="${STORMFW_UNIT_TIER0:-/data/stormcert}"
# Its CA and token come from stormcert's first-boot mints: wait quietly (#548).
said=
while ! { [ -s "$TIER0/ca.crt" ] && [ -s "$TIER0/stormfw.token" ]; }; do
    [ -n "$said" ] || { echo "stormfw: waiting for $TIER0/ca.crt and stormfw.token"; said=1; }
    [ -n "${STORMFW_UNIT_ONCE:-}" ] && exit 0
    $BB sleep 1
done

KC_DIR="${STORMFW_UNIT_RUN:-/run/stormfw}"
$BB mkdir -p "$KC_DIR"
KC="$KC_DIR/kubeconfig"
cat_kubeconfig() {
    printf '%s\n' \
        "apiVersion: v1" "kind: Config" "current-context: node" \
        "clusters:" "- name: node" "  cluster:" "    server: https://127.0.0.1:6443" \
        "    certificate-authority: $TIER0/ca.crt" \
        "users:" "- name: stormfw" "  user:" "    tokenFile: $TIER0/stormfw.token" \
        "contexts:" "- name: node" "  context:" "    cluster: node" "    user: stormfw"
}
cat_kubeconfig > "$KC"

echo "stormfw: node $NODE, node network $NODE_CIDR, pods 10.0.0.0/8, default policy in audit"
export NODE_NAME="$NODE" KUBECONFIG="$KC"
export STORMFW_NODE_CIDR="$NODE_CIDR" STORMFW_POD_CIDR="10.0.0.0/8"
export STORMFW_BOOT_OBJECT="$SFW/opt/stormfw/bpf/stormfw-boot"
[ -n "${STORMFW_UNIT_PRINT:-}" ] && { echo "exec $SFW/usr/sbin/stormfw run --mode audit"; exit 0; }
exec "$SFW/usr/sbin/stormfw" run --mode audit
