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
# - **The management and admin networks** (#1663, stormfw#14), from the
#   install config's `firewall.mgmtCidrs` / `firewall.adminCidrs`, which
#   stormpump applies as STORMFW_MGMT_CIDR / STORMFW_ADMIN_CIDR in
#   /state/config/env.d/stormfw (an operator may write that file too). The
#   management network (stormcentral, forge) may also reach the engine 9090,
#   the registry 5100 and the metrics 9096/9104; the admin network is where
#   sshd is allowed from (none: sshd unguarded, no lock-out). Comma-separated
#   IPv4 CIDRs. A bare address is taken as /32. Anything else is said and left
#   out, and an empty list is unset: stormfw refuses a value it cannot parse,
#   which would leave the node with no firewall at all.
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

# An IPv4 address or CIDR, as stormfw's IpNet reads it once /32 is added.
valid_cidr() {
    local a="${1%/*}" p=32 o rest i
    case "$1" in */*) p="${1#*/}" ;; esac
    case "$p" in ''|*[!0-9]*) return 1 ;; esac
    [ ${#p} -le 2 ] && [ "$p" -le 32 ] || return 1
    rest="$a."
    for i in 1 2 3 4; do
        o="${rest%%.*}"; rest="${rest#*.}"
        case "$o" in ''|*[!0-9]*) return 1 ;; esac
        [ ${#o} -le 3 ] && [ "$o" -le 255 ] || return 1
    done
    [ -z "$rest" ]
}
# A comma list -> its valid entries, comma-joined, each with a prefix; says
# each one left out.
clean_cidrs() {
    local what="$1" out="" c IFS=,
    for c in $2; do
        c="${c#"${c%%[! ]*}"}"; c="${c%"${c##*[! ]}"}"
        [ -n "$c" ] || continue
        if valid_cidr "$c"; then
            case "$c" in */*) ;; *) c="$c/32" ;; esac
            out="${out:+$out,}$c"
        else
            echo "stormfw: $what: '$c' is not an IPv4 address or CIDR; left out" >&2
        fi
    done
    echo "$out"
}
MGMT=$(clean_cidrs "management network (STORMFW_MGMT_CIDR)" "${STORMFW_MGMT_CIDR:-}")
ADMIN=$(clean_cidrs "admin network (STORMFW_ADMIN_CIDR)" "${STORMFW_ADMIN_CIDR:-}")
unset STORMFW_MGMT_CIDR STORMFW_ADMIN_CIDR
[ -n "$MGMT" ] && export STORMFW_MGMT_CIDR="$MGMT"
[ -n "$ADMIN" ] && export STORMFW_ADMIN_CIDR="$ADMIN"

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

echo "stormfw: node $NODE, node network $NODE_CIDR, pods 10.0.0.0/8, management ${MGMT:-none (nodes only)}, admin ${ADMIN:-none (sshd unguarded)}, default policy in audit"
export NODE_NAME="$NODE" KUBECONFIG="$KC"
export STORMFW_NODE_CIDR="$NODE_CIDR" STORMFW_POD_CIDR="10.0.0.0/8"
export STORMFW_BOOT_OBJECT="$SFW/opt/stormfw/bpf/stormfw-boot"
[ -n "${STORMFW_UNIT_PRINT:-}" ] && { echo "env STORMFW_MGMT_CIDR=${STORMFW_MGMT_CIDR-<unset>} STORMFW_ADMIN_CIDR=${STORMFW_ADMIN_CIDR-<unset>}"; echo "exec $SFW/usr/sbin/stormfw run --mode audit"; exit 0; }
exec "$SFW/usr/sbin/stormfw" run --mode audit
