#!/usr/bin/env bash
# A pod on a `dhcp` VLAN gets a lease through the node's dhcp daemon (#913,
# network-operator#32), as root in a KVM guest of the build VM's own kernel.
#
#   sc-build deploy/test/cni-dhcp-lease.sh
#
# The shipped deploy/node/cni-dhcp.sh runs the pinned dhcp plugin's daemon on
# /run/cni/dhcp.sock. The pinned bridge plugin gets the config network-operator
# renders for a `dhcp` VLAN (src/vlan/controller.rs nad_config), and the pod's
# netns as the kubelet gives it, /proc/<pid>/ns/net. A DHCP server (busybox
# udhcpd) is behind an uplink that carries VLAN 10 tagged only.
#
#   1. with no daemon, ADD fails on the socket (what #913 reports);
#   2. with it, ADD answers an address of the pool and the pod's net1 has it;
#   3. the daemon renews the lease: the server acknowledges it again;
#   4. DEL succeeds and takes the interface away;
#   5. after a kill -9 and a restart of the script, a new pod gets a lease.
# Not here: the kubelet and Multus's annotation, which are the node's.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/dhcp-lease.XXXXXX"); trap 'rm -rf "${W:?}"' EXIT
fail() { echo "FAIL: cni-dhcp-lease: $*" >&2; exit 1; }
K="/lib/modules/$(uname -r)/vmlinuz"
for t in qemu-system-x86_64 busybox cpio ip bridge nsenter; do command -v "$t" > /dev/null || fail "no $t on the build VM"; done
[ -r "$K" ] || fail "no $K"
"$here/../members/cni-plugins.sh" "$W/plugins" "${ASSET_CACHE:-$W}" > /dev/null || fail "cannot fetch the pinned cni-plugins"

I="$W/initrd"; mkdir -p "$I"/{bin,dev,proc,sys,run,mods,tmp,opt/cni/bin,var/lib/cni,etc}
for b in busybox ip bridge nsenter; do
    cp -L "$(command -v $b)" "$I/bin/$b"
    { ldd "$I/bin/$b" 2>/dev/null || true; } | { grep -o '/[^ ]*' || true; } | while read -r l; do
        mkdir -p "$I$(dirname "$l")"; cp -L "$l" "$I$l"; done
done
cp "$W/plugins/bin/dhcp" "$W/plugins/bin/bridge" "$I/opt/cni/bin/"
cp "$here/../node/cni-dhcp.sh" "$I/cni-dhcp.sh"
n=10
for m in bridge veth 8021q af_packet; do
    for ko in $(/usr/sbin/modprobe --show-depends "$m" 2>/dev/null | awk '$1=="insmod"{print $2}'); do
        d="$I/mods/$n-$(basename "${ko%.xz}")"; n=$((n + 1))
        case "$ko" in *.xz) xz -dc "$ko" > "$d" ;; *) cp "$ko" "$d" ;; esac
    done
done
cat > "$I/nad.json" << 'JSON'
{"cniVersion":"1.0.0","name":"vlan10","type":"bridge","bridge":"stormbr0","vlan":10,"preserveDefaultVlan":false,"isGateway":false,"ipMasq":false,"ipam":{"type":"dhcp"}}
JSON
cat > "$I/udhcpd.conf" << 'CONF'
interface up0.10
start 10.99.10.50
end 10.99.10.60
lease_file /tmp/leases
pidfile /tmp/udhcpd.pid
min_lease 10
option subnet 255.255.255.0
option router 10.99.10.1
option lease 20
CONF
cat > "$I/init" << 'INIT'
#!/bin/busybox sh
BB=/bin/busybox
for a in $($BB --list); do [ -e "/bin/$a" ] || $BB ln -s busybox "/bin/$a"; done
export PATH=/bin
for a in udhcpd unshare insmod; do [ -e /bin/$a ] || echo "LEASE FAIL no $a in busybox"; done
mount -t proc proc /proc; mount -t sysfs sys /sys; mount -t devtmpfs dev /dev; mount -t tmpfs run /run
say() { echo "LEASE $*"; }
die() { say "FAIL $*"; for f in /tmp/*.log /tmp/*.out; do echo "--- $f"; cat "$f"; done; ip -color=never -br link; poweroff -f; }
for m in /mods/*.ko; do insmod "$m" 2>/dev/null; done
ip link set lo up
# The LAN's side: a server in its own netns, on the uplink's VLAN 10, tagged.
unshare -n sleep 100000 & srv=$!; sleep 1
ip link add uplink type veth peer name up0 || die veth
ip link set up0 netns "$srv" || die netns
in_srv() { nsenter -t "$srv" -n "$@"; }
in_srv ip link set up0 up
in_srv ip link add link up0 name up0.10 type vlan id 10 || die vlan
in_srv ip addr add 10.99.10.1/24 dev up0.10; in_srv ip link set up0.10 up
: > /tmp/leases; in_srv udhcpd -f /udhcpd.conf > /tmp/server.log 2>&1 &
# The node's bridge, as network-operator's node agent leaves it.
ip link add stormbr0 type bridge vlan_filtering 1 || die bridge
ip link set stormbr0 up; ip link set uplink master stormbr0; ip link set uplink up
bridge vlan add dev uplink vid 10 || die "bridge vlan"
cni() {   # $1 ADD|DEL, $2 container id, $3 the pod's pid
    CNI_COMMAND=$1 CNI_CONTAINERID=$2 CNI_NETNS=/proc/$3/ns/net CNI_IFNAME=net1 CNI_PATH=/opt/cni/bin \
        /opt/cni/bin/bridge < /nad.json > "/tmp/$1-$2.out" 2>&1
}
addr() { nsenter -t "$1" -n ip -color=never -4 -o addr show net1 2>/dev/null | grep -o '10\.99\.10\.[0-9]*/24'; }
pod() { unshare -n sleep 100000 & }
daemon() {
    sh /cni-dhcp.sh > "/tmp/daemon$1.log" 2>&1 & d=$!
    i=0; while ! grep -q serving "/tmp/daemon$1.log" || [ ! -S /run/cni/dhcp.sock ]; do i=$((i + 1)); [ $i -lt 30 ] || die "daemon $1"; sleep 1; done
}
mkdir -p /usr/bin; ln -s /bin/busybox /usr/bin/busybox
# 1.
pod; p0=$!; sleep 1
cni ADD c0 $p0 && die "ADD worked with no daemon"
grep -q 'dial unix /run/cni/dhcp.sock' /tmp/ADD-c0.out || die "ADD with no daemon failed for another reason"
say nodaemon ok
# 2.
daemon 1
pod; p1=$!; sleep 1
cni ADD c1 $p1 || die "ADD"
a=$(addr $p1); [ -n "$a" ] && grep -q "\"$a\"" /tmp/ADD-c1.out || die "net1 has '$a', not ADD's answer"
grep -q '"gateway": *"10.99.10.1"' /tmp/ADD-c1.out || die "no gateway from the server"
say lease "$a"
# 3.
acks() { grep -ci 'sending ACK' /tmp/server.log; }
b=$(acks); i=0; while [ "$(acks)" -le "$b" ]; do i=$((i + 1)); [ $i -lt 30 ] || die "no renewal in 30 s of a 20 s lease ($b ACKs)"; sleep 1; done
say renewed "${i}s"
# 4.
cni DEL c1 $p1 || die "DEL"
[ -z "$(addr $p1)" ] || die "net1 is still there after DEL"
say released ok
# 5.
kill -9 $d; sleep 1; [ -S /run/cni/dhcp.sock ] || die "the killed daemon left no socket: not the case being tested"
daemon 2
pod; p2=$!; sleep 1
cni ADD c2 $p2 || die "ADD after the restart"
say restarted "$(addr $p2)"
say done ok
poweroff -f
INIT
chmod +x "$I/init"
(cd "$I" && find . | cpio -o -H newc --quiet) > "$W/initrd.img"
accel=tcg; [ -w /dev/kvm ] && accel=kvm
timeout 400 qemu-system-x86_64 -accel "$accel" -m 1536 -nographic -no-reboot -nic none \
    -kernel "$K" -initrd "$W/initrd.img" -append "console=ttyS0 panic=-1 quiet" < /dev/null > "$W/console" 2>&1 || true
tr -d '\r' < "$W/console" | grep -o 'LEASE .*' > "$W/said" || true
if grep -q FAIL "$W/said" || [ "$(awk '{printf "%s ", $2}' "$W/said")" != "nodaemon lease renewed released restarted done " ] \
    || ! grep -qE '^LEASE restarted 10\.99\.10\.' "$W/said"; then
    tail -90 "$W/console" >&2; fail "in the guest: $(tr '\n' ';' < "$W/said")"
fi
sed 's/^LEASE /   [ok] /' "$W/said"
echo "PASS: cni-dhcp-lease ($(uname -r), $accel)"
