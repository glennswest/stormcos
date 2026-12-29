#!/bin/bash
# Build every golden the node is made of.
#
# A golden is a sealed filesystem image. It goes into a pallet as a member, and
# `stormblock image build` lands it in the slab with a first CoW clone; the
# clone is what runs and the golden is never touched. So each one is built once
# here, and everything after it is copy-on-write.
#
# Four of them, and the order is the order the node needs them:
#
#   stormpump   PID 1 — the top API, and what supervises the other three
#   stormblock  the storage every later clone comes from
#   registry    the digest of everything, and what mints clones from it
#   fedora      a full Fedora container, no kernel — somewhere to get in
#
# Every filesystem is made with **-b 4096**. Left to itself mke2fs sizes blocks
# for the file it is writing into — a 64 MB file reads as 512-byte sectors, so
# its size class picks 1024 — and the volume a golden ends up in has 4096-byte
# sectors. The kernel refuses that outright: "EXT4-fs: bad block size 1024"
# (stormblock#40). stormblock now refuses it at build time too.
#
# A release build runs as root on the build box against checkouts under /root,
# writing goldens into forge. Needs: dnf5, unshare, mkfs.ext4, nvme-cli, mounts.
#
# A staged build (STAGE_DIR and ONLY, below) runs as the build user against
# trees fetched at a commit, and writes tars for a builder to seal: no root,
# no forge, no mounts (stormcos#58).
set -euo pipefail

# What this image is for. The profile decides what is built and what starts —
# not three copies of a spec file that drift apart.
#
#   node      a general stormcos node. Carries the control plane; its start
#             lines (roles=sno,master, #282) follow the node's [cluster] role,
#             so promotion is a day-2 action against a running node.
#   sno       a single node that is the whole cluster. Same goldens, started at
#             boot, so a test rig is a Kubernetes cluster the moment it is up.
#
# There is no bastion profile (retired, #269, owner 2026-10-09): every SNO
# starts stormipmi, so any SNO manages servers and is "the bastion" once BMCs
# are registered in it; forge mode is on every SNO already (stormblock#287).
# There is no storage profile (retired, #77): a storage node is the normal image
# with the day-2 role `storage`, set by stormcluster (stormcluster#25), which
# taints it node-role.kubernetes.io/storage:NoSchedule.
# **sno is the default.**
#
# Every node carries every golden — that is what makes promotion "more `start`
# lines" rather than an install — so the only difference between a `node` and
# an `sno` is which of them it starts. Defaulting to the one that starts
# nothing meant a machine came up with five services and no control plane, no
# console and no apiserver, and said `boot complete — 5 started, 0 failed`,
# which is true and reads as success. Nothing was wrong; nothing had been
# asked to run.
#
# So the default is the node that runs what it carries, and narrowing it is
# the deliberate act. A sno can become any node type by changing what starts,
# in either direction, on a machine that is already up.
PROFILE="${PROFILE:-sno}"
case "$PROFILE" in
    node|sno) ;;
    bastion) echo "PROFILE=bastion is retired (#269): every SNO starts stormipmi; a node is the bastion when BMCs are registered in it"; exit 1 ;;
    # storage was retired (#77): a storage node is the normal image with the
    # day-2 role `storage` (stormcluster#25), not a profile.
    storage) echo "PROFILE=storage is retired (#77): storage is a day-2 role on the normal image (stormcluster#25)"; exit 1 ;;
    *) echo "unknown PROFILE '$PROFILE' (node|sno)"; exit 1 ;;
esac

# Stage mode: build named goldens into a directory, as a build user, from
# sources fetched at a commit (stormcos#58).
#
#   ONLY="stormpump fedora rustkube-apiserver" STAGE_DIR=$HOME/work/job/stage \
#   STORMPUMP_SRC=... (fetched trees, never /root) deploy/build-goldens.sh
#
# The build box keeps no code, and a build does no platform work: it writes
# straight into goldens the platform makes (stormcentral#128). So with
# STAGE_DIR set nothing here touches forge, attaches or mounts anything, or
# needs root:
#
#   mkfs_golden   asks the platform for the golden — `@@NEED {name,size,kind}`
#                 on stderr (kind ro: sealed read-only content, no journal;
#                 blank: a template that is cloned and written, journal kept)
#                 — and waits for it to be mounted at $STAGE_OUT/<name>/
#   seal          flushes it and reports its content digest (`@@CONTENT`);
#                 the platform unmounts, checks and seals it when the build ends
#
# $STAGE_DIR is scratch on the build's own drive; $STAGE_DIR/manifest.tsv
# holds the rows this run produced. No archive is made anywhere.
#
# ONLY names the goldens to build, and nothing else is built, checked or
# reported missing. The two go together: a stage without ONLY would reach the
# goldens that are converted by the registry straight into forge, and ONLY
# without a stage would truncate the golden map a release is composed from.
STAGE_DIR="${STAGE_DIR:-}"
ONLY="${ONLY:-}"
if [ -n "$STAGE_DIR" ] && [ -z "$ONLY" ]; then
    echo "STAGE_DIR needs ONLY: name the goldens to stage" >&2; exit 1
fi
if [ -n "$ONLY" ] && [ -z "$STAGE_DIR" ]; then
    echo "ONLY needs STAGE_DIR: a partial build into forge would truncate the" >&2
    echo "golden map every release is composed from" >&2; exit 1
fi
# The architecture the goldens are for (#666, stormcentral#1118): the platform
# says GOLDEN_ARCH, x86_64 when it says nothing. For another architecture the
# platform wants `@@ARCH <arch>` from the recipe and checks every ELF in the
# golden is of it. Only the kernel set is built for aarch64 so far (the O6N):
# Fedora's signed aarch64 kernel and the noarch firmware. Everything else here
# builds or copies x86_64 binaries, so asking for it is refused by name, and so
# is the initramfs (the platform's, from an aarch64 stormblock).
GOLDEN_ARCH="${GOLDEN_ARCH:-x86_64}"
case "$GOLDEN_ARCH" in arm64) GOLDEN_ARCH=aarch64 ;; amd64) GOLDEN_ARCH=x86_64 ;; esac
KARCH="$GOLDEN_ARCH"
case "$KARCH" in
    x86_64) ;;
    aarch64)
        echo "@@ARCH aarch64"
        [ -n "$ONLY" ] || { echo "GOLDEN_ARCH=aarch64 needs ONLY: only the kernel set is built for it (#666)" >&2; exit 1; }
        for _n in $ONLY; do
            case "$_n" in kernel-rpms|modules|gpu|misc|stormpump) ;;
                *) echo "GOLDEN_ARCH=aarch64: $_n is built for x86_64 only; aarch64 has the kernel set (kernel-rpms modules gpu misc) and stormpump so far (#666, #1489)" >&2; exit 1 ;;
            esac
        done ;;
    *) echo "GOLDEN_ARCH=$GOLDEN_ARCH: x86_64 or aarch64 (#666)" >&2; exit 1 ;;
esac
# dnf fetches another architecture's packages with --forcearch.
KFORCE=""; [ "$KARCH" = "$(uname -m)" ] || KFORCE="--forcearch=$KARCH"
# An unstaged build calls a system-wide `sync`, which waits for ever on a ublk
# device whose daemon died (#125: four hours on 2026-09-24). Name them first.
# A staged build only syncs its own filesystem (`sync -f`), so it is immune.
if [ -z "$STAGE_DIR" ] && ! "$(dirname "$0")/ublk-orphans.sh" >&2; then
    echo "refusing to start: orphaned ublk devices above would hang the first sync (#125)" >&2; exit 1
fi
STAGE_OUT="${STAGE_OUT:-}"
# Given by the platform from the stormd golden: then stormd is an input, not
# something this run builds.
# The golden inputs the platform mounted read-only for a stage build, one
# directory per golden (stormcentral#128): stormd, fedora-base, the CLIs'
# goldens. What a recipe takes from here it does not build.
STAGE_IN="${STAGE_IN:-}"
if [ -n "$STAGE_IN" ] && [ -z "${STORMD_STATIC:-}" ] && [ -x "$STAGE_IN/stormd/bin/stormd" ]; then
    STORMD_STATIC="$STAGE_IN/stormd/bin/stormd"
fi
STORMD_GIVEN="${STORMD_STATIC:+1}"
if [ -n "$STAGE_DIR" ] && [ -z "$STAGE_OUT" ]; then
    echo "STAGE_DIR needs STAGE_OUT: where the platform mounts the goldens this writes" >&2; exit 1
fi
if [ -n "$STAGE_DIR" ]; then
    mkdir -p "$STAGE_DIR"
    STAGE_DIR=$(cd "$STAGE_DIR" && pwd)
    export STAGE_DIR ONLY STAGE_OUT
    # Root in a user namespace of our own, not root.
    #
    # A userland's files are not all ours to write: /root is 0550 and
    # /etc/shadow is 0000, both owned by root, and a package's files have
    # owners of their own. As uid 0 in our own namespace (the build user's
    # uid, and its subuid range for 1..65536) the build owns what it installs,
    # and every owner lands in the golden as declared, because the golden's
    # mount is idmapped the same way. Nothing outside the namespace changes.
    # Needs a subuid range for the build user (stormbuild has 65536 on dev).
    if [ "$(id -u)" != 0 ]; then
        exec unshare --map-root-user --map-auto -- bash "$(readlink -f "$0")" "$@"
    fi
fi

# Is this golden to be built? Always, unless ONLY says otherwise.
wanted() {
    [ -z "$ONLY" ] && return 0
    case " $ONLY " in *" $1 "*) return 0 ;; esac
    return 1
}
wanted_any() {
    local n
    for n in "$@"; do wanted "$n" && return 0; done
    return 1
}

# Which components a golden is built from, for preflight under ONLY. A `?`
# marks one the golden carries if it can and warns without, as it always has.
# A golden not listed here needs no component (blanks, qemu, the hypervisor).
golden_needs() {
    case "$1" in
        stormpump|stormblock|registry|flowsdn) echo "$1" ;;
        stormbox)  echo "sc?" ;;
        fastetcd)  echo "stormd fastetcd" ;;
        rustkube-apiserver|rustkube-controller-manager|rustkube-scheduler)
                   echo "stormd rustkube" ;;
        rustkube-node) echo "stormd rustkube-node" ;;
        # stormblock for the initramfs a full build makes beside them; staged,
        # the platform builds the initramfs itself, from the modules golden.
        modules|gpu|misc) if [ -n "$STAGE_DIR" ]; then echo "stormblock?"; else echo "stormblock"; fi ;;
        stormdrive|stormstorage|stormconsole|cadvisor|stormlb|vmimages|stormvm|stormimds|stormipmi)
                   echo "stormd $1" ;;
    esac
}
# What ONLY needs of a component: `yes`, `optional`, or nothing.
component_need() {
    local g c need=""
    [ "$1" = stormd ] && [ -n "$STORMD_GIVEN" ] && return 0
    for g in $ONLY; do
        for c in $(golden_needs "$g"); do
            [ "$c" = "$1" ] && { echo yes; return; }
            [ "$c" = "$1?" ] && need=optional
        done
    done
    echo "$need"
}

# Where a component's source is when nothing says. In stage mode, nowhere: the
# builder passes every tree it fetched, and a component it did not pass is one
# this build does not have, rather than whatever sits in /root.
if [ -n "$STAGE_DIR" ]; then
    SRC_DEFAULT="$STAGE_DIR/no-source"
    # Fetched at one commit, with no origin to compare against.
    NO_FETCH="${NO_FETCH:-1}"
else
    SRC_DEFAULT=/root
fi
STORMPUMP_SRC="${STORMPUMP_SRC:-$SRC_DEFAULT/stormpump}"
STORMD_SRC="${STORMD_SRC:-$SRC_DEFAULT/stormd}"
STORMBLOCK_SRC="${STORMBLOCK_SRC:-$SRC_DEFAULT/stormblock}"
REGISTRY_SRC="${REGISTRY_SRC:-$SRC_DEFAULT/stormblock-registry}"
# The node's web services. Each is built from a checkout on the build box, the
# same as everything else here.
STORMDRIVE_SRC="${STORMDRIVE_SRC:-$SRC_DEFAULT/stormdrive}"
STORMSTORAGE_SRC="${STORMSTORAGE_SRC:-$SRC_DEFAULT/stormstorage}"
STORMCONSOLE_SRC="${STORMCONSOLE_SRC:-$SRC_DEFAULT/stormconsole}"
SC_SRC="${SC_SRC:-$SRC_DEFAULT/sc}"
STORMLB_SRC="${STORMLB_SRC:-$SRC_DEFAULT/stormlb}"
FASTETCD_SRC="${FASTETCD_SRC:-$SRC_DEFAULT/fastetcd}"
# Defined here rather than beside the section that uses them: the preflight
# table below names every source, so every source has to exist by then.
RUSTKUBE_SRC="${RUSTKUBE_SRC:-$SRC_DEFAULT/rustkube}"
# The manifests this build installs, in this repo beside the script.
#
# This was `$STORMPUMP_SRC/deploy/manifests`, and when the build system moved
# from stormpump to stormcos that directory stopped existing. The reference
# was a *guard* — `if [ -d ... ]` around the whole certificate plane — so
# nothing failed: stormcert-agent, stormcertctl and the apiserver's static
# manifests were silently not built, the release composed and published
# without them, and the node booted with an apiserver that came up and never
# bound a port, because it had no certificates and nothing said so.
#
# Named once, and checked below rather than assumed, so moving it again
# breaks loudly instead of quietly.
MANIFESTS_DIR="${MANIFESTS_DIR:-$(cd "$(dirname "$0")" && pwd)/manifests}"
if [ ! -d "$MANIFESTS_DIR" ] || [ -z "$(ls "$MANIFESTS_DIR"/*.yaml 2>/dev/null)" ]; then
    echo "ERROR: no manifests at $MANIFESTS_DIR" >&2
    echo "       The apiserver golden carries the certificate plane" >&2
    echo "       (stormcert-agent, stormcertctl) and the static manifests from" >&2
    echo "       there. Without them a node boots an apiserver that never binds" >&2
    echo "       a port, because it has no certificates -- and that is what" >&2
    echo "       shipped as 11.24, silently, when this path still named a" >&2
    echo "       directory in the stormpump repo that the build had moved out of." >&2
    echo "       Set MANIFESTS_DIR, or check out this repo properly." >&2
    exit 1
fi

# The cluster manifests, laid out for the apiserver's --manifest-dir (#261,
# #1665): lay_cluster_manifests WHO DEST NETDIR NETLINK. DEST gets every
# manifest, or a link to it; NETDIR holds each pod network's own; NETLINK is
# where NETDIR is inside the apiserver's container, which the links name.
# Used for the apiserver golden (manifests.d beside network/, as before) and
# for the stormpump root, stormcos's content golden (#1659 option A), whose
# copy sits at /usr/share/stormcos/kubernetes/manifests.d with network/
# inside it: the applier reads only the files directly in the dir
# (rustkube manifests.rs: read_dir, is_file), so a subdirectory is never applied.
lay_cluster_manifests() {
    local _who="$1" _dst="$2" _net="$3" _link="$4" _m _b n
    # Strict-parse before baking, duplicate keys included. The
    # applier is serde_yaml, which refuses a document PyYAML would
    # shrug at — a duplicate `enable-hubble` key made the whole
    # cilium ConfigMap silently not apply, and the failure surfaced
    # three causes away as the operator crash-looping on a literal
    # "$(CILIUM_DEBUG)". A manifest the applier will refuse must
    # refuse the build instead, here, with the file named.
    python3 - "$MANIFESTS_DIR"/*.yaml << 'STRICT' || return 1
import sys, yaml
class Strict(yaml.SafeLoader): pass
def mapping(loader, node, deep=False):
    seen = set()
    for k, _ in node.value:
        key = loader.construct_object(k, deep=deep)
        if key in seen:
            raise yaml.YAMLError(f"duplicate key: {key}")
        seen.add(key)
    return yaml.SafeLoader.construct_mapping(loader, node, deep)
Strict.add_constructor(yaml.resolver.BaseResolver.DEFAULT_MAPPING_TAG, mapping)
bad = 0
for f in sys.argv[1:]:
    try:
        for _ in yaml.load_all(open(f), Loader=Strict):
            pass
    except Exception as e:
        print(f"   MANIFEST REFUSED: {f}: {e}")
        bad += 1
if bad:
    sys.exit(1)
STRICT
    # **The pod network's manifests are chosen by the node, not by this
    # build** (#261). One apiserver golden serves every flavor, but a
    # flavor carries only its own network's images: the flowsdn flavor
    # applied Cilium's DaemonSet, operator and relay, whose images it
    # does not have, and no flowsdn agent at all.
    #
    # So each network's manifests live in network/<type>/, and
    # manifests.d holds a link to each that resolves only when that
    # network's golden is mounted on the node:
    #
    #   60-cilium-agent.yaml -> /pallets/cilium/usr/../../../etc/kubernetes/network/cilium/60-cilium-agent.yaml
    #
    # `/pallets/cilium/usr/..` exists only where the cilium golden (a
    # container root, so it has /usr) is mounted there: the node
    # mounts it only in the cilium flavor. Through a directory *inside*
    # the golden, not /pallets/cilium/.., because the read-only root
    # carries every mount point, and an empty /p/cilium on a flowsdn
    # node applied Cilium there (#500, #470). The
    # applier reads a manifest if it `is_file()`, following links, so
    # a link into the absent network is skipped like a missing file.
    # The apiserver's container sees the host's /pallets (30-kube).
    mkdir -p "$_dst" "$_net/cilium" "$_net/flowsdn"
    # kube-dns lists CoreDNS's metrics port 9153 (#152), so the node
    # scraper's ClusterIP target has a backend.
    # Every workload here tolerates the storage taint, so a pure
    # storage cluster can still run them (#316,
    # deploy/test/storage-tolerations.sh).
    for _m in "$MANIFESTS_DIR"/*.yaml; do
        _b=$(basename "$_m")
        case "$_b" in
            *-cilium-*.yaml|75-hubble-relay.yaml)
                cp "$_m" "$_net/cilium/"
                ln -s "/pallets/cilium/usr/../../..$_link/cilium/$_b" \
                    "$_dst/$_b" ;;
            *)  cp "$_m" "$_dst/" ;;
        esac
    done
    # cadvisor's route, only once it serves TLS with review auth (#143).
    if [ "${CADVISOR_TLS:-1}" = 1 ]; then
        cp "$MANIFESTS_DIR/../cadvisor-tls/85-cadvisor-route.yaml" "$_dst/" || return 1
        echo "   cadvisor (#143): routed as cadvisor.storm1.g8.lo over https"
    fi
    # The site's LoadBalancer pool (#215): a CiliumLoadBalancerIPPool
    # stormpump writes at first boot from install-config's
    # networking.loadBalancerPool into /state/config/lb-pool.yaml (the
    # apiserver mounts /state read-only). Linked through
    # /pallets/cilium like Cilium's own manifests, so it applies only
    # in the cilium flavor; with no pool configured the link dangles
    # and is skipped, and LoadBalancer Services wait for an address.
    ln -s /pallets/cilium/usr/../../../state/config/lb-pool.yaml \
        "$_dst/57-cilium-lb-pool.yaml"
    # The install-config's bootstrap tokens (#1555, stormpump#320, #1553):
    # PID 1 writes one kube-system/bootstrap-token-<id> Secret per live
    # token to /state/config/bootstrap-tokens.yaml (0600, Reconcile, so a
    # token a newer install-config drops is pruned, rustkube#236), and
    # rustkube signs kube-public/cluster-info for each (rustkube#388), which
    # is how a forge/build node's stormcentral enrols. Every flavor, so not
    # through /pallets. No live token: no file, the link dangles and is
    # skipped (rustkube#378). 05-: kube-system exists before the pass.
    ln -s /state/config/bootstrap-tokens.yaml "$_dst/05-bootstrap-tokens.yaml"
    # flowsdn's manifests are flowsdn's (#264): the flowsdn golden
    # carries them, built from the same commit as its binaries, and
    # this link resolves only where that golden is mounted.
    ln -s /pallets/flowsdn/manifests/flowsdn.yaml "$_dst/60-flowsdn.yaml"
    # The site's LoadBalancer pool on the flowsdn flavor (#385, flowsdn#475):
    # a FlowsdnLoadBalancerIPPool stormpump writes from the same
    # networking.loadBalancerPool (lb-pool-flowsdn.yaml, stormpump#256).
    # Through /pallets/flowsdn, so only on that flavor; with no pool the
    # link dangles and is skipped, as cilium's 57- does.
    ln -s /pallets/flowsdn/manifests/../../../state/config/lb-pool-flowsdn.yaml \
        "$_dst/61-flowsdn-lb-pool.yaml"
    # stormcos's own additions for the flowsdn edition, if any, live in
    # network/flowsdn/ and are linked the same way as Cilium's. There
    # is no kube-proxy: ClusterIPs are flowsdn's own (owner, #265;
    # flowsdn#292).
    for _m in "$MANIFESTS_DIR"/network-flowsdn/*.yaml; do
        [ -f "$_m" ] || continue
        _b=$(basename "$_m")
        cp "$_m" "$_net/flowsdn/"
        ln -s "/pallets/flowsdn/manifests/../../..$_link/flowsdn/$_b" \
            "$_dst/$_b"
    done
    n=$(find "$_dst" -maxdepth 1 ! -type d | wc -l)
    echo "   $_who: $n cluster manifest file(s) laid in"
}
STORMCERT_SRC="${STORMCERT_SRC:-$SRC_DEFAULT/stormcert}"
STORMCOREDNS_SRC="${STORMCOREDNS_SRC:-$SRC_DEFAULT/stormcoredns}"
CADVISOR_SRC="${CADVISOR_SRC:-$SRC_DEFAULT/cadvisor}"
RUSTKUBE_NODE_SRC="${RUSTKUBE_NODE_SRC:-$SRC_DEFAULT/rustkube-node}"
VMIMAGES_SRC="${VMIMAGES_SRC:-$SRC_DEFAULT/vmcloud-image-operator}"
STORMVM_SRC="${STORMVM_SRC:-$SRC_DEFAULT/stormvm}"
FLOWSDN_SRC="${FLOWSDN_SRC:-$SRC_DEFAULT/flowsdn}"
STORMIMDS_SRC="${STORMIMDS_SRC:-$SRC_DEFAULT/stormimds}"
STORMIPMI_SRC="${STORMIPMI_SRC:-$SRC_DEFAULT/stormipmi}"
STORMRDP_SRC="${STORMRDP_SRC:-$SRC_DEFAULT/stormrdp}"
STORMCLUSTER_SRC="${STORMCLUSTER_SRC:-$SRC_DEFAULT/stormcluster}"
STORMUPDATE_SRC="${STORMUPDATE_SRC:-$SRC_DEFAULT/stormupdate}"
STORMOPTIONS_SRC="${STORMOPTIONS_SRC:-$SRC_DEFAULT/stormcos-options}"
MINISMBD_SRC="${MINISMBD_SRC:-$SRC_DEFAULT/minismbd}"
SECTIONSYSTEMS_SRC="${SECTIONSYSTEMS_SRC:-$SRC_DEFAULT/sectionsystems}"
IRONDIRECTORY_SRC="${IRONDIRECTORY_SRC:-$SRC_DEFAULT/irondirectory}"

# Which pod network this image carries.
#
#   cilium    the upstream agent and operator, pulled as pinned images and
#             converted to goldens. What every release has shipped.
#   flowsdn   our own, built from source like every other component.
#
# An edition, not a flag, because it changes what the image *is*: the two
# cannot both be in one image — they claim the same CNI config, the same
# bpffs maps and the same CRDs — and a node cannot be told which to run
# after the fact. It is decided here and recorded in the release.
#
# flowsdn is not a drop-in Cilium (#198, flowsdn README "Interfaces"): its
# objects are `flowsdn.io` (cilium.io is read only to migrate), it has no Hubble
# service, relay or port yet, and its REST API is a subset served on a mode-0600
# Unix socket (plus an optional read-only loopback listener for the console). So
# each edition ships its own manifests (the flowsdn golden carries flowsdn's
# deploy/stormcos/manifests, #264), and the `cilium`/`hubble` CLIs and the
# console's flow view are the cilium edition's.
EDITION="${EDITION:-cilium}"
case "$EDITION" in
cilium|flowsdn) ;;
*)  echo "EDITION must be cilium or flowsdn, not '$EDITION'" >&2; exit 1 ;;
esac

# Server or laptop (#272, stormcluster#19): the form factor, a different axis
# from the edition above, which is the pod network. The owner calls server vs
# laptop an "edition" too (#254), so the manifest names each on its own row and
# never makes a reader infer one from the other. stormcluster refuses to form
# or join a laptop ("laptop can only be a sno node"); a node with no row is a
# server. Nothing builds a laptop image yet (#276), so the default is the truth.
FORMFACTOR="${FORMFACTOR:-server}"
case "$FORMFACTOR" in
server|laptop) ;;
*)  echo "FORMFACTOR must be server or laptop, not '$FORMFACTOR'" >&2; exit 1 ;;
esac


# Decided here, before anything is written, because the boot manifest is built
# into the stormpump golden — the *first* thing this script makes — and it must
# not name a golden that will not exist. A unit naming a missing golden defines
# a container whose root is an empty directory, which stormpump refuses at
# start: a boot reporting a failure for something nobody has written is noise
# that teaches people to ignore the boot.
#
# Source presence is the test, which is the same one the node agent already
# uses. A source that is present and fails to build stops the whole script
# (`set -e`), so it cannot reach a boot either way.
have_src() { [ -d "$1" ] && [ -f "$1/Cargo.toml" ]; }

# Where a project's build output actually is — asked, never assumed.
#
# `cargo metadata` is the authority: it already resolves the project's own
# `.cargo/config.toml`, `CARGO_TARGET_DIR`, a workspace root and the default,
# in that order. Hardcoding `$src/target` guessed at the first of those and got
# it wrong the moment target directories moved to the build drive — which is
# this repo's own standing rule, so the guess was guaranteed to break, and it
# broke silently: the golden was skipped and a stale one shipped.
#
# Memoised, because cargo metadata is not free and this is asked per component.
target_dir() {
    # Resolved when called, not when defined: $TMPDIR is set further down, and
    # expanding it up here would memoise into an empty path.
    local src="$1" key td cache="$TMPDIR/target-dirs"
    key=$(printf '%s' "$src" | tr -c 'A-Za-z0-9' '_')
    if [ -f "$cache/$key" ]; then
        cat "$cache/$key"; return
    fi
    # Asked from *inside* the source tree, which is load-bearing:
    # `.cargo/config.toml` is discovered relative to the working directory, not
    # to `--manifest-path`. Asking from anywhere else silently misses a
    # project's own `[build] target-dir` and reports the default — which is the
    # same wrong answer hardcoding gave, arrived at more expensively.
    td=$( cd "$src" 2>/dev/null && cargo metadata --format-version 1 --no-deps 2>/dev/null \
          | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])' 2>/dev/null )
    # Only when cargo cannot be asked at all: no such source tree, or no cargo.
    [ -n "$td" ] || td="$src/target"
    mkdir -p "$cache"
    printf '%s' "$td" > "$cache/$key"
    printf '%s' "$td"
}

# The release binary for a project, wherever its target dir lives.
MUSL_TRIPLE="${MUSL_TRIPLE:-x86_64-unknown-linux-musl}"
# The cargo profile a golden ships (#169): `dist` when the crate defines one
# (stormblock#209: whole-program LTO, one codegen unit; its `release` is the
# thin-LTO edit-loop profile), else `release`. The same rule as stormcentral's
# component builds (`grep -q '^\[profile\.dist\]' Cargo.toml`), so a stage golden
# and a component golden of one commit carry the same bytes.
cargo_profile() { if grep -q '^\[profile\.dist\]' "$1/Cargo.toml" 2>/dev/null; then echo dist; else echo release; fi; }
profile_flag() { if [ "$(cargo_profile "$1")" = dist ]; then echo "--profile dist"; else echo "--release"; fi; }
musl_bin() { echo "$(target_dir "$1")/$MUSL_TRIPLE/$(cargo_profile "$1")/$2"; }

# The build manifest: what every artefact actually is, at every level.
#
# Written because a build reporting a commit says what the *source* was, not
# what went into the image. On 2026-08-27 a stormpump golden was assembled
# around a binary from an earlier build — the compile had been failing for
# hours behind a misread exit status — and the log named the right commit
# throughout. Two fixes were committed, pushed, pulled, packaged and absent
# from the running node, and the only way to tell was to grep the binary for a
# string the new code contained.
#
# A digest per artefact makes that a lookup instead of an investigation:
# "is this the binary I built" and "is this the golden I made" stop being
# inferences. It is also what makes a node able to answer what it is running,
# since the manifest ships inside the stormpump golden.
# kind, name, digest, bytes, provenance
# Which commit of a sibling repo a component was actually compiled against.
#
# `Cargo.lock` pins a git dependency to a revision, and `branch = "main"` in
# `Cargo.toml` does not change that: a fix committed to stormvm does not reach
# rustkube-node until somebody runs `cargo update`. Nothing reported this. The
# manifest recorded `rustkube-node@<commit>` and that was accurate — the
# stormvm commit compiled into it appeared nowhere at all.
#
# It cost an afternoon: an explicit `storm.io/bridge` annotation was still
# being ignored on a node running a release built *after* the fix landed,
# because the lock was pinning a spec three commits old.
#
# So each pin is recorded as an asset, and compared against the checkout on
# this box. Behind is a warning rather than an error: pinning deliberately is
# legitimate, and a build box whose sibling checkout is ahead of what a
# component pins is the normal state five minutes after any commit. What is
# not acceptable is not being able to see it.
git_deps() {
    local name="$1" src="$2" lock="$2/Cargo.lock"
    [ -f "$lock" ] || return 0
    local dep rev repo local_head
    # `source = "git+https://…/<repo>?branch=main#<rev>"`, with the crate name
    # on the `name = ` line two lines above it.
    awk '
        /^name = /   { n = $3; gsub(/"/, "", n) }
        /^source = "git\+/ {
            s = $3; gsub(/"/, "", s)
            if (match(s, /\/[^\/?#]+\?/)) {
                repo = substr(s, RSTART + 1, RLENGTH - 2)
                sub(/\.git$/, "", repo)
            } else { repo = "?" }
            if (match(s, /#[0-9a-f]+$/)) {
                rev = substr(s, RSTART + 1)
            } else { rev = "?" }
            print n "\t" repo "\t" substr(rev, 1, 7)
        }
    ' "$lock" | sort -u -t"$(printf '\t')" -k2,3 | while IFS="$(printf '\t')" read -r dep repo rev; do
        [ -n "$repo" ] && [ "$repo" != "?" ] || continue
        # Only our own repos: a pin on a third-party crate is somebody else's
        # release engineering and not something this build can reason about.
        [ -d "${STORM_SRC_ROOT:-/root}/$repo/.git" ] || continue
        record_pin "$name" "$repo" "$rev"
        local_head=$(git -C "${STORM_SRC_ROOT:-/root}/$repo" log --format=%h -1 2>/dev/null || echo "")
        if [ -n "$local_head" ] && [ "$rev" != "$local_head" ] \
           && ! git -C "${STORM_SRC_ROOT:-/root}/$repo" merge-base --is-ancestor "$local_head" "$rev" 2>/dev/null; then
            echo "   PINNED: $name builds $repo at $rev; $repo is at $local_head" >&2
            echo "           cd ${STORM_SRC_ROOT:-/root}/$name && cargo update -p $dep" >&2
        fi
    done
}

# One pin, in the manifest, so a release can be asked what it was built
# against rather than only which repos it was built from.
record_pin() {
    printf 'gitdep\t%s/%s\t%s\t0\t%s@%s\n' "$1" "$2" "$3" "$2" "$3" >> "$MANIFEST"
}

# A declared source of a golden's content (#447, stormcentral#570): one row
#   source <TAB> <golden> <TAB> fedora|upstream|ours <TAB> k=v;k=v
# that stormcentral's supply-chain gate reads. fedora needs release, nvr, key,
# sha256 and koji (or bodhi); upstream needs project, tag, commit, url, sha256;
# ours needs repo and commit.
golden_origin() {
    printf 'source\t%s\t%s\t%s\n' "$1" "$2" "$3" >> "$MANIFEST"
}

record_asset() {
    local kind="$1" name="$2" path="$3" prov="${4:-}"
    [ -f "$path" ] || return 0
    local sum bytes
    # The whole digest, not a prefix.
    #
    # This was 16 hex characters — 64 bits — which is ample for noticing that
    # something is stale and nowhere near enough to say nobody changed it on
    # purpose. The manifest is the thing a node is checked against, so it has
    # to carry a digest that means something when the question is adversarial
    # rather than accidental.
    sum=$(sha256sum "$path" | cut -d" " -f1)
    bytes=$(stat -c %s "$path")
    printf '%s\t%s\t%s\t%s\t%s\n' "$kind" "$name" "$sum" "$bytes" "$prov" >> "$MANIFEST"
}

# What this build needs, resolved and checked before anything is written.
#
# Every component is a source tree plus the binaries it must produce. The paths
# are *generated* — `cargo metadata` says where each project builds — and then
# verified, so the answer to "what will this image contain" is printed at the
# top of the log rather than inferred afterwards from which goldens happen to
# exist.
#
# This exists because the previous behaviour was to discover a missing binary
# component by component, skip it, print a reason that named the wrong cause,
# and carry on to build an image out of whatever stale goldens were lying
# around. One table at the start is the difference between "the sno image has
# no apiserver flag because stormd moved three hours ago" and an afternoon.
#
#   name | source dir | binaries it must produce | required [| cargo packages]
#
# The fifth field, when present, limits the build to those workspace
# packages (`-p`). Without it the whole workspace builds. flowsdn needs it:
# its flowsdn-k8s crate links OpenSSL (kube's openssl-tls, owner-chosen,
# flowsdn ADR-0016), which does not build for musl, and the agent and CNI
# plugin it ships today do not use it (#171).
COMPONENTS="
stormpump|$STORMPUMP_SRC|stormpump|yes
stormblock|$STORMBLOCK_SRC|stormblock|yes
stormd|$STORMD_SRC|stormd|yes
registry|$REGISTRY_SRC|sbregistry|no
rustkube|$RUSTKUBE_SRC|kube-apiserver kube-controller-manager kube-scheduler|no
rustkube-node|$RUSTKUBE_NODE_SRC|kubelet kube-proxy|no
stormdrive|$STORMDRIVE_SRC|stormdrive|no
stormstorage|$STORMSTORAGE_SRC|stormstorage|no
stormconsole|$STORMCONSOLE_SRC|stormconsole|no
cadvisor|$CADVISOR_SRC|cadvisor|no
stormlb|$STORMLB_SRC|stormlb|no
sc|$SC_SRC|sc|no
vmimages|$VMIMAGES_SRC|vmimages|no
stormvm|$STORMVM_SRC|stormvm|no
stormimds|$STORMIMDS_SRC|stormimds|no
stormipmi|$STORMIPMI_SRC|stormipmi|no
stormrdp|$STORMRDP_SRC|stormrdp|no
fastetcd|$FASTETCD_SRC|fastetcd fastetcd-ctl fastetcd-migrate|yes
stormcluster|$STORMCLUSTER_SRC|stormcluster|no
stormupdate|$STORMUPDATE_SRC|stormupdate|no
stormoptions|$STORMOPTIONS_SRC|stormoptions|no
minismbd|$MINISMBD_SRC|minismbd|no
sectionsystems|$SECTIONSYSTEMS_SRC|sectionsystems|no
"
if [ "$EDITION" = flowsdn ]; then
    # Two binaries from one tree: the agent that runs on every node and the
    # CNI plugin the kubelet execs. Both static musl, both ours — which is
    # the point of the edition: 944 MB of distribution image replaced by
    # 6.7 MB of binary, and no image to pull at all.
    COMPONENTS="$COMPONENTS
flowsdn|$FLOWSDN_SRC|flowsdn-agent flowsdn-cni|yes|flowsdn-agent flowsdn-cni
"
fi

# Resolved by preflight, read by everything after it: "" when the component
# cannot be built, so a guard is `[ -n "$HAVE_stormdrive" ]` and never a path
# test repeated in six places.
# Refuse to build from a source tree that is not what it says it is.
#
# **Two failures in one afternoon, both of which this catches.** A change was
# written and committed from the wrong directory, so one repo carried half of a
# two-repo fix and the image behaved as though the fix did not work — three
# boots to find. And a component sat at a commit older than the one being
# tested, which the table below printed and nobody read.
#
# A dirty tree is a hard failure, because an image built from uncommitted work
# cannot be reproduced, cannot be rolled back to, and cannot be described by
# the commit the manifest records — it is the one input that makes every other
# guarantee in this build a lie. `ALLOW_DIRTY=1` is the escape hatch for
# iterating, and it stamps the manifest so the image is never mistaken for a
# clean one.
#
# Being behind the remote is a warning, not a failure: testing a local commit
# before pushing is legitimate, and refusing it would make the check something
# people work around.
audit_source() {
    local name="$1" src="$2"
    [ -d "$src/.git" ] || return 0

    local dirty behind head locks_only
    dirty=$(git -C "$src" status --porcelain 2>/dev/null)
    head=$(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo unknown)

    # A lockfile the build itself regenerates is not the thing this guards
    # against.
    #
    # The failure worth blocking is a *source* change that silently alters
    # behaviour — stormd shipped for weeks with its musl linker configuration
    # deleted locally, and nobody knew. A Cargo.lock whose only diff is the
    # crate's own version number is a release commit that forgot to include it:
    # real, worth fixing, and not a reason to refuse to build. Three repos hit
    # it in one session, each failing a different build, which turned a useful
    # check into an obstacle course.
    #
    # So: lockfiles warn and are recorded, everything else fails.
    if [ -n "$dirty" ]; then
        # The porcelain status prefix has to come off first.
        #
        # `git status --porcelain` emits ` M Cargo.lock` — two status columns
        # and a space — so a pattern anchored on start-of-line or `/` never
        # matched, and the lockfile exemption below has never once fired. A
        # rustkube commit that added a dependency and did not commit the
        # lockfile failed the whole build, which is precisely the case this
        # was written to let through with a warning.
        #
        # `|| true` is load-bearing. `grep -v` exits 1 when it prints nothing,
        # and printing nothing is *the exemption succeeding* — every dirty
        # path was a lockfile. Under `set -e` and `pipefail` that status ends
        # the script: the build died mid-table with no message and rc=1, at
        # whichever tree happened to have only a Cargo.lock uncommitted, and
        # the last thing printed was the row of the component *before* it.
        # A guard that kills the build on the path where it decides everything
        # is fine is worse than no guard.
        locks_only=$(printf '%s\n' "$dirty" | cut -c4- | grep -vE '(^|/)Cargo\.lock$' | head -1 || true)
        if [ -z "$locks_only" ]; then
            echo "   AUDIT: $name has an uncommitted Cargo.lock (release commit missing it?)" >&2
            record_asset lockdrift "$name" /dev/null "$head+lock"
            dirty=""
        fi
    fi

    if [ -n "$dirty" ]; then
        if [ -n "${ALLOW_DIRTY:-}" ]; then
            echo "   AUDIT: $name has uncommitted changes (ALLOW_DIRTY) — this image is not reproducible" >&2
            printf '%s\n' "$dirty" | sed 's/^/      /' | head -5 >&2
            record_asset dirty "$name" /dev/null "$head+dirty"
        else
            echo "   AUDIT FAILED: $name has uncommitted changes at $head:" >&2
            printf '%s\n' "$dirty" | sed 's/^/      /' | head -10 >&2
            echo "      An image built from these cannot be reproduced or described by a commit." >&2
            echo "      Commit them, or set ALLOW_DIRTY=1 to build anyway." >&2
            AUDIT_FAILURES=$((AUDIT_FAILURES + 1))
        fi
    fi

    # Behind the remote: a warning with the count, so "I pushed that fix" and
    # "this tree has it" stop being the same sentence.
    #
    # **Fetch first.** `origin/main` is a local ref and is only as current as
    # the last fetch — comparing against a stale one reports "behind=0" for a
    # tree that is behind, which is precisely the failure this check exists to
    # catch, and it did exactly that on its first run. Best effort and bounded:
    # a build host without a network still builds, it just says the comparison
    # is stale rather than implying the tree is current.
    if [ -z "${NO_FETCH:-}" ]; then
        if ! timeout 20 git -C "$src" fetch -q origin main 2>/dev/null; then
            echo "   AUDIT: $name — could not reach origin, so \"behind\" below is as of the last fetch" >&2
        fi
    fi
    if git -C "$src" rev-parse --verify -q origin/main >/dev/null 2>&1; then
        behind=$(git -C "$src" rev-list --count "HEAD..origin/main" 2>/dev/null || echo 0)
        if [ "${behind:-0}" != "0" ]; then
            # **Behind origin is a failure, not a warning.**
            #
            # It warned for a long time, and the warning was read three times
            # as "fine" — each time the image shipped without the commit the
            # whole build was for, and each time the symptom was
            # indistinguishable from "the fix does not work". That is hours per
            # occurrence, and the audit existed to prevent exactly it.
            #
            # A push to origin and no pull here is the ordinary way this
            # happens when a change spans two repositories. ALLOW_BEHIND=1 is
            # the deliberate escape hatch; it stamps the manifest so such an
            # image cannot be mistaken for one built from what was pushed.
            if [ -n "${ALLOW_BEHIND:-}" ]; then
                echo "   AUDIT: $name is $behind commit(s) behind origin/main (building $head) — allowed" >&2
            elif [ -z "$dirty" ] && git -C "$src" merge --ff-only -q origin/main 2>/dev/null; then
                # **Fast-forward it, rather than failing and asking.**
                #
                # This check used to refuse the build and print the pull
                # command for a person to run. That is the build knowing
                # exactly what is wrong, being able to fix it safely, and
                # declining to — so every build of a change spanning two
                # repositories cost a failed run and a round of pulls, and
                # the habit it taught was to pull *every* tree before
                # building, which is a dozen network round trips to discover
                # that nothing moved.
                #
                # Safe precisely here and nowhere else: the tree is clean (the
                # dirty check above has already failed the build otherwise),
                # the objects are local because the fetch above just ran, and
                # `--ff-only` cannot merge, rebase or discard anything. If it
                # will not fast-forward — a local commit, a diverged branch —
                # it fails and the old refusal below still applies.
                #
                # What it must not become is a build that silently changes what
                # it is building, so it says so, with the range.
                local now
                now=$(git -C "$src" rev-parse --short HEAD 2>/dev/null || echo unknown)
                echo "   $name: $head → $now ($behind commit(s) pulled)" >&2
                head="$now"
                SOURCES_UPDATED=$((SOURCES_UPDATED + 1))
            else
                echo "   AUDIT FAIL: $name is $behind commit(s) behind origin/main (building $head)" >&2
                if [ -n "$dirty" ]; then
                    echo "               uncommitted changes here, so it cannot be fast-forwarded" >&2
                else
                    echo "               will not fast-forward — a local commit or a diverged branch" >&2
                fi
                echo "               git -C $src pull   (or ALLOW_BEHIND=1 to build anyway)" >&2
                AUDIT_FAILURES=$((AUDIT_FAILURES + 1))
            fi
        fi
    fi
}

preflight() {
    # Declared before use: `set -u` is on, and the first component to fail
    # would otherwise die on an unbound variable instead of being reported.
    PREFLIGHT_BROKEN="${PREFLIGHT_BROKEN:-}"
    STALE_NOTED="${STALE_NOTED:-}"
    local missing_required=0 line name src bins req b bin ok
    AUDIT_FAILURES=0
# Trees the audit fast-forwarded, so the summary can say the build moved.
SOURCES_UPDATED=0
    echo "== what this build has =="
    printf '   %-16s %-34s %s\n' COMPONENT WHERE STATUS
    while IFS='|' read -r name src bins req pkgs; do
        [ -n "$name" ] || continue
        local var="HAVE_$(printf '%s' "$name" | tr -c 'A-Za-z0-9' '_')"
        # Under ONLY, what the named goldens need and nothing else: a
        # component nobody asked for is neither built nor missing.
        if [ -n "$ONLY" ]; then
            case "$(component_need "$name")" in
                yes)      req=yes ;;
                optional) req=no ;;
                *)        printf '   %-16s %-34s %s\n' "$name" "-" "not needed by ONLY"
                          eval "$var=''"
                          continue ;;
            esac
        fi
        if [ ! -f "$src/Cargo.toml" ]; then
            printf '   %-16s %-34s %s\n' "$name" "$src" "no source"
            eval "$var=''"
            [ "$req" = yes ] && missing_required=1
            continue
        fi
        audit_source "$name" "$src"

        # Built, not merely checked.
        #
        # This script used to package whatever was already in target/, and the
        # header printed each source's git HEAD — which describes the *source*
        # and says nothing about what was compiled. A stormpump golden was
        # built at 11:08 around a binary from 03:52, so two fixes committed in
        # between were pushed, pulled, reported in the log by commit message,
        # and absent from the image. Hours went into debugging behaviour that
        # the running node did not have.
        #
        # cargo is incremental, so this costs nothing when nothing changed, and
        # it is the only way "the image contains this commit" can be true rather
        # than hoped.
        # Output to a file, not to the table. `--quiet` still emits warnings,
        # and a few hundred lines of them between two rows makes the one thing
        # this table exists for — being readable at a glance — impossible.
        # A failure prints the tail, which is the part anyone would want.
        local built=yes
        # `--locked`: build what the lock says, or fail.
        #
        # Without it cargo silently updates Cargo.lock when a dependency has
        # moved — so a build both changes the tree it is building and picks
        # up versions nobody chose. Both halves bit today: the audit refused
        # trees that a previous build had dirtied, and one of those silent
        # updates pulled a russh that had moved `OsRng`, failing a crate
        # nobody had touched.
        #
        # A release build should use the versions that were committed. If the
        # lock is out of date that is a change somebody makes deliberately and
        # commits, not something a build does on the way past.
        local pargs=""
        for p in $pkgs; do pargs="$pargs -p $p"; done
        # shellcheck disable=SC2086
        if ! ( cd "$src" && cargo build $(profile_flag "$src") --quiet --locked --target "$MUSL_TRIPLE" $pargs ) \
                > "$TMPDIR/build-$name.log" 2>&1; then
            echo "        build FAILED in $src:"
            tail -12 "$TMPDIR/build-$name.log" | sed 's/^/        /'
            # Said plainly, because cargo's message is about a flag. A tree
            # fetched at a commit has only what the repo commits, and a repo
            # that ignores its lockfile cannot be built --locked from one.
            [ -f "$src/Cargo.lock" ] || echo "        $name commits no Cargo.lock: a fetched tree cannot be built --locked until it does"
            built=""
        fi
        ok=yes
        for b in $bins; do
            bin="$(musl_bin "$src" "$b")"
            [ -x "$bin" ] || ok=""
        done
        # A build that failed is not a component that is ok.
        #
        # This printed "build FAILED" and then carried on, because the only
        # test was whether a binary *exists* — and after a failed compile the
        # previous one still does, untouched. So the row said `ok` next to
        # the new commit, the golden was built around a day-old binary, and
        # 11.05's manifest recorded stormblock@2e9528b beside a binary from
        # 281de3b. The release claimed a commit it did not carry, which is
        # the one thing a manifest exists to prevent.
        #
        # Loud, and fatal at the end of preflight rather than here, so one
        # run names every component that is broken instead of stopping at the
        # first.
        if [ -z "$built" ]; then
            ok=""
            PREFLIGHT_BROKEN="$PREFLIGHT_BROKEN $name"
        fi
        if [ -n "$ok" ]; then
            # The digest of what was built, against the commit it came from.
            # Together these answer "is the thing in the image the thing this
            # commit produces", which a commit hash alone cannot.
            local head; head=$(git -C "$src" log --format=%h -1 2>/dev/null || echo unknown)
            # The full commit too, for provenance a checker resolves (#1474).
            eval "SRCFULL_$(printf '%s' "$name" | tr '-' '_')='$(git -C "$src" rev-parse HEAD 2>/dev/null || echo unknown)'"
            # A binary older than the tree's last code change — reported,
            # not refused.
            #
            # It was written to be fatal, on the reasoning that a binary
            # cannot predate the commit it is labelled with. That reasoning
            # is wrong in a workspace: `kube-proxy` does not depend on the
            # kubelet crate, so a change there leaves cargo correctly not
            # relinking it, and its mtime legitimately stays older than the
            # repo's last code commit. Fatal would have blocked every build
            # for a situation that is both normal and correct.
            #
            # What actually guarantees freshness is the compile guard above:
            # if `cargo build` succeeded, its outputs are current, by
            # construction. That is the exact check and it is already fatal.
            #
            # This stays as an observation because it is still worth seeing —
            # it is how the 11.05 binary would have looked to a person
            # reading the table — but it does not decide anything.
            # Dated from the last commit that touched something that
            # compiles, not from HEAD.
            #
            # HEAD is wrong and produced a false positive immediately: a
            # commit to this very shell script left stormpump's binary
            # legitimately older than HEAD, and the guard called it stale. A
            # docs, CI or script commit is expected to leave the binary
            # untouched. What cannot happen is a binary older than the last
            # commit that changed code going into it.
            local commit_epoch bin_epoch
            commit_epoch=$(git -C "$src" log -1 --format=%ct \
                -- '*.rs' '*.toml' '*.c' '*.h' '*.go' '*.lock' 2>/dev/null || echo 0)
            [ -n "$commit_epoch" ] || commit_epoch=0
            for b in $bins; do
                bin="$(musl_bin "$src" "$b")"
                bin_epoch=$(stat -c %Y "$bin" 2>/dev/null || echo 0)
                if [ "$commit_epoch" -gt 0 ] && [ "$bin_epoch" -gt 0 ] \
                   && [ "$bin_epoch" -lt "$commit_epoch" ]; then
                    echo "   OLDER: $b predates this tree's last code change" >&2
                    echo "          binary  $(date -d "@$bin_epoch" '+%Y-%m-%d %H:%M')  $bin" >&2
                    echo "          commit  $(date -d "@$commit_epoch" '+%Y-%m-%d %H:%M')  last code change" >&2
                    STALE_NOTED="$STALE_NOTED $name/$b"
                fi
            done
            local sums="" full=""
            for b in $bins; do
                bin="$(musl_bin "$src" "$b")"
                record_asset binary "$b" "$bin" "$name@$head"
                sums="$sums $(sha256sum "$bin" | cut -c1-8)"
                full="$full$(sha256sum "$bin" | cut -d' ' -f1)"
            done
            # Kept, not just printed. This is the answer to "did this
            # component change", and every golden built out of it needs it:
            # the commit for a person reading a log, the binary digests
            # because they are the actual input. A commit alone would call for
            # a rebuild when only a comment moved, and would call for none if
            # the tree were dirty — which the audit above forbids, but a key
            # should not have to lean on that.
            # The key is the binaries, and the commit is only the label.
            #
            # Keying on the commit rebuilds a golden when a comment moved: a
            # docs commit to this repo changed stormpump's key and remade a
            # golden whose binary was byte-identical. What went into it is the
            # binary, so that is what decides. The commit still travels with
            # it, because it is what a person reads.
            eval "SRCKEY_$(printf '%s' "$name" | tr '-' '_')='$full'"
            eval "SRCPROV_$(printf '%s' "$name" | tr '-' '_')='$head:$full'"
            git_deps "$name" "$src"
            # The commit moved and the binary did not.
            #
            # Both facts are already in this row — the commit from git, the
            # digest from the file — and nothing compared them against the
            # last build. If the source is at a different commit and produces
            # a byte-identical binary, either the commit changed nothing that
            # compiles (a docs or test commit, which is common and fine) or
            # the build did not happen (which is the failure that shipped a
            # day-old stormblock under a fresh commit's name).
            #
            # The two are told apart by asking git whether any buildable file
            # moved. A commit that touched only docs, CI or the changelog is
            # expected to produce the same binary and says nothing; a commit
            # that touched src/ and produced the same bytes is reported,
            # because that is either a build that silently did not run or a
            # change that does not do what its message says.
            # Not $GOLDEN_STATE: that is set further down, after preflight
            # has already run, and would expand to "/srcprov-<name>".
            local prev_dir="$BUILD/srcprov"; mkdir -p "$prev_dir"
            local prev_file="$prev_dir/$name"
            if [ -f "$prev_file" ]; then
                local prev_head prev_full
                prev_head=$(cut -d: -f1 "$prev_file")
                prev_full=$(cut -d: -f2- "$prev_file")
                if [ "$prev_head" != "$head" ] && [ "$prev_full" = "$full" ] \
                   && git -C "$src" diff --quiet "$prev_head" "$head" -- \
                        '*.rs' '*.toml' '*.c' '*.h' '*.go' 2>/dev/null; then
                    : # only non-building files moved — the same binary is correct
                elif [ "$prev_head" != "$head" ] && [ "$prev_full" = "$full" ]; then
                    echo "   WARNING: $name moved $prev_head -> $head and produced the same binary." >&2
                    echo "            Buildable files changed, so either the build did not run or" >&2
                    echo "            the commit does not do what it says. $TMPDIR/build-$name.log" >&2
                fi
            fi
            printf '%s\n' "$head:$full" > "$prev_file"
            printf '   %-16s %-34s %s\n' "$name" "$(target_dir "$src")" "ok  $head $sums"
            eval "$var='$src'"
        else
            # Name the binary that is missing, and where it was looked for. The
            # old message said "no source" for this case, which is a different
            # problem with a different fix.
            printf '   %-16s %-34s %s\n' "$name" "$(target_dir "$src")" "not built"
            for b in $bins; do
                bin="$(musl_bin "$src" "$b")"
                [ -x "$bin" ] || echo "        missing: $bin"
            done
            echo "        build it: cd $src && cargo build $(profile_flag "$src") --target $MUSL_TRIPLE"
            eval "$var=''"
            [ "$req" = yes ] && missing_required=1
        fi
    done <<EOF
$COMPONENTS
EOF
    if [ "$missing_required" = 1 ]; then
        echo
        echo "ERROR: a component this image cannot be built without is missing."
        echo "       Nothing was written. Build it and run this again."
        exit 1
    fi
    if [ "${SOURCES_UPDATED:-0}" != "0" ]; then
        # Said once, plainly: this build is not of the trees as they were when
        # it started. The per-component ranges are in the AUDIT lines above.
        echo
        echo "   $SOURCES_UPDATED source tree(s) fast-forwarded to origin/main."
    fi
    if [ "${AUDIT_FAILURES:-0}" != "0" ]; then
        echo
        # Say which fault, because there are two and they are not fixed the
        # same way. One counter served both "has uncommitted changes" and "is
        # behind origin/main", and the summary named only the first — so a
        # build stopped by a stale checkout reported uncommitted work, and the
        # tree it named was clean apart from a lockfile that the exemption had
        # already let through. The AUDIT line above says the truth; this one
        # contradicted it. `git status` then shows nothing to commit and the
        # obvious next move is ALLOW_DIRTY=1, which silences a dirty tree and
        # does nothing at all about a stale one.
        echo "ERROR: $AUDIT_FAILURES source tree(s) failed the audit. The AUDIT lines"
        echo "       above say which, and there are two kinds:"
        echo
        echo "       behind origin/main — and could not be fast-forwarded, which"
        echo "       means a local commit or a diverged branch, because a clean tree"
        echo "       that is merely behind is pulled by this audit rather than"
        echo "       refused. Sort the branch out; an image built from a stale"
        echo "       checkout is missing the commit the build was for, and the"
        echo "       symptom is indistinguishable from the fix not working."
        echo
        echo "       uncommitted changes — commit them, or ALLOW_DIRTY=1 to build anyway."
        echo "       An image built from uncommitted work cannot be reproduced, rolled"
        echo "       back to, or described by the commit this build records, so the"
        echo "       commit in the manifest would be a claim rather than a fact."
        echo
        echo "       Nothing was written."
        exit 1
    fi
    if [ -n "${STALE_NOTED:-}" ]; then
        echo
        echo "   NOTE: binaries older than their tree's last code change:$STALE_NOTED"
        echo "         Normal in a workspace — a binary that does not depend on what"
        echo "         changed is not relinked. Worth a look only if one of these is"
        echo "         the component whose fix you are chasing."
    fi
    if [ -n "${PREFLIGHT_BROKEN:-}" ]; then
        echo
        echo "ERROR: these could not be recorded:$PREFLIGHT_BROKEN"
        echo
        echo "       (stale) means the binary predates the last commit that changed"
        echo "       code in that tree — the compile did not run or did not finish."
        echo "       Anything else failed to compile outright."
        echo
        echo "       The build logs are in $TMPDIR/build-<name>.log."
        echo
        echo "       This used to print the failure and carry on, because the only"
        echo "       test was whether a binary exists — and after a failed compile"
        echo "       the previous one still does. So the golden was built around a"
        echo "       stale binary and the manifest recorded the *new* commit beside"
        echo "       it: 11.05 claimed stormblock@2e9528b and carried a binary built"
        echo "       the day before from 281de3b. Every symptom of that is a fix"
        echo "       that does not work for no visible reason."
        echo
        echo "       Nothing was written."
        exit 1
    fi
    echo
}

# Everything the build produced, checked against what it says it produced.
#
# Run after the goldens and before the image, because an image assembled from a
# golden that is missing or stale is the failure this exists to prevent — and
# it has happened twice: 23 stale goldens shipped in one image, and a golden
# retained by a content check whose key did not include how the golden was
# built.
audit_goldens() {
    local failures=0 name img recorded actual
    echo "== audit: goldens =="

    # Every golden the manifest claims still exists, and still has the digest
    # that was recorded for it. A mismatch means something rewrote it after it
    # was measured, which is exactly what "stale" looks like from here.
    while IFS=$'\t' read -r kind name recorded _bytes _prov; do
        [ "$kind" = golden ] || continue
        # The golden is a volume on the appliance. What the audit can check
        # from here is that the manifest names one that exists and that the
        # build recorded the same digest for it; the bytes themselves were
        # read back and digested at the moment they were written, which is
        # the only point at which reading them proves anything.
        if ! grep -q "^$name	" "$GOLDEN_MAP" 2>/dev/null; then
            echo "   MISSING: $name is in the manifest and no volume was written for it" >&2
            failures=$((failures + 1))
            continue
        fi
        actual=$(awk -F'\t' -v n="$name" '$1 == n { print $3 }' "$GOLDEN_MAP" | head -1)
        if [ "$actual" != "$recorded" ]; then
            echo "   CHANGED: $name.img is ${actual:0:16}, recorded as ${recorded:0:16}" >&2
            failures=$((failures + 1))
        fi
    done < "$MANIFEST"

    # And every golden on disk is in the manifest. The reverse check, because
    # an unrecorded asset is one nobody can verify later — the cilium goldens
    # shipped that way.
    for img in "$GOLDENS"/*.img; do
        [ -f "$img" ] || continue
        name=$(basename "$img" .img)
        if ! awk -F'\t' -v n="$name" '$1=="golden" && $2==n {found=1} END{exit !found}' "$MANIFEST"; then
            echo "   UNRECORDED: $name.img is on disk with no manifest entry" >&2
            failures=$((failures + 1))
        fi
    done

    if [ "$failures" != "0" ]; then
        echo "   AUDIT FAILED: $failures golden(s) do not match the manifest" >&2
        return 1
    fi
    echo "   $(awk -F'\t' '$1=="golden"' "$MANIFEST" | wc -l | tr -d ' ') golden(s) match the manifest"
    return 0
}

# A golden that cannot be built must not leave a stale one behind.
#
# The image spec names `build/goldens/<name>.img`, so an old file is picked up
# and shipped without a word. Removing it turns a skipped component into a
# build that fails and says which golden is missing, which is the whole
# argument this script already makes about stale inputs.
drop_stale_golden() {
    # The volume itself is left alone: a published release composed over it
    # and shares its slots, and deleting it would be deleting a release's
    # bytes. Dropping the *stamp* is enough — nothing that did not build this
    # time can be named by this build, because the map is written per run.
    if [ -f "$GOLDEN_STATE/$1.done" ]; then
        echo "   dropping the record of $1 so nothing ships it"
    fi
    rm -f "$GOLDEN_STATE/$1.src" "$GOLDEN_STATE/$1.done"
    if [ -f "$GOLDEN_MAP" ]; then
        grep -v "^$1	" "$GOLDEN_MAP" > "$GOLDEN_MAP.tmp" 2>/dev/null || true
        mv -f "$GOLDEN_MAP.tmp" "$GOLDEN_MAP"
    fi
}
# Artefacts go on the build drive, never on the SSD root.
#
# dev.g8.lo keeps a 2 TB spinning drive at /build for exactly this: goldens are
# tens of gigabytes and the images they go into are 32 G apiece, and the 198 GB
# SSD root is for working trees only. When /build is not there — a laptop, a
# fresh box — this falls back beside the script, which is what it always did.
# `/build/stormcos`, with `/build/stormpump` honoured if it is what exists.
#
# This build system moved from the stormpump repo to stormcos: stormpump is one
# component of the node, and having a component own the build that assembles
# every *other* component's golden was backwards. The output directory is named
# after the owner, but it holds the golden stamps and the ledger — renaming it
# blind would orphan every stamp, rebuild all 61 goldens, and lose the build
# history. So the old name is used when it is the one on disk, and the move is
# a deliberate `mv` rather than a side effect of an upgrade.
STORM_BUILD_ROOT="${STORM_BUILD_ROOT:-$(
    if [ -d /build/stormcos ]; then echo /build/stormcos
    elif [ -d /build/stormpump ]; then echo /build/stormpump
    elif [ -d /build ]; then echo /build/stormcos
    else (cd "$(dirname "$0")" && pwd); fi)}"
BUILD="$STORM_BUILD_ROOT/build"
# The kernel tree a previous run fetched, which KERNEL=keep reads. Named from
# the release build's directory even in stage mode, where $BUILD is the stage.
KROOT="${KROOT:-$BUILD/kernel-root}"
# Downloaded release tarballs: slow to fetch, never change, and the exact
# thing a spinning drive is for.
ASSET_CACHE="${ASSET_CACHE:-$([ -d /build ] && echo /build/cache || echo /var/cache/stormcos-images)}"
# A stage keeps its state, scratch and record to itself: fresh every job, so
# nothing is skipped as unchanged, and nothing written where the release
# build keeps its stamps. The asset cache is the build user's own, because
# /build/cache is root's.
if [ -n "$STAGE_DIR" ]; then
    BUILD="$STAGE_DIR/.build"
    ASSET_CACHE="${STAGE_ASSET_CACHE:-$HOME/.cache/stormcos-assets}"
fi
mkdir -p "$BUILD" "$ASSET_CACHE"
# Set here, not beside record_asset: $BUILD is defined above and a manifest
# path expanded any earlier would be "/manifest.tsv".
MANIFEST="$BUILD/manifest.tsv"
[ -n "$STAGE_DIR" ] && MANIFEST="$STAGE_DIR/manifest.tsv"
: > "$MANIFEST"

# Every build is kept. The manifest describes what this build produced; the
# ledger is every manifest that has ever been produced, and it is never
# truncated and never pruned.
#
# Without it there is no way to answer the two questions that matter after the
# fact: "what exactly was in 10.32" and "is this node running what we think".
# The manifest alone cannot answer either, because it is overwritten by the
# next build — so the moment a release ships, the record of what went into it
# is one build away from being gone.
#
# It is also what a z-stream needs. Rebuilding an old release means knowing the
# digest of every golden it contained, and "rebuild from the same commits and
# hope" is not the same thing.
LEDGER="${LEDGER:-$BUILD/ledger}"
mkdir -p "$LEDGER"

# Recorded first, so even a failed build leaves a row saying what it was
# attempting. A ledger that only contains successes cannot explain a gap.
BUILD_STARTED="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
BUILD_COMMIT="$(git -C "$(dirname "$0")/.." rev-parse --short HEAD 2>/dev/null || echo unknown)"
BUILD_ID="${BUILD_STARTED//[:-]/}-$BUILD_COMMIT"
{
    printf 'build\t%s\t%s\t%s\t%s\n' "$BUILD_ID" "$BUILD_COMMIT" \
        "$BUILD_STARTED" "$(hostname -s 2>/dev/null || echo unknown)"
    # Which edition this build is, on its own row.
    #
    # Everything downstream needs it and nothing could ask: compose has to
    # know which spec entries apply, the release has to record what it
    # carries, and a node has to be able to say which pod network it is
    # running without anyone inferring it from a golden's name.
    printf 'edition\t%s\n' "$EDITION"
    # The same value under the name a reader should use (#272): the pod
    # network. `edition` stays for compose and older readers until the network
    # type moves to the node manifest (#245, `[network] type`).
    printf 'network\t%s\n' "$EDITION"
    # Server or laptop (#272): stormcluster refuses a laptop as a cluster
    # member (stormcluster#18/#19).
    printf 'formfactor\t%s\n' "$FORMFACTOR"
} >> "$MANIFEST"

# Scratch — stage trees, tar files and loop mount points — on the build drive
# too, and never on /tmp.
#
# /tmp on the build box is a tmpfs at half of RAM, and this script writes whole
# staged root filesystems and multi-hundred-megabyte tars into scratch. It also
# loop-mounts golden images at scratch mount points, and two of those were found
# still mounted after a failed run, holding a tmpfs that was already full. On a
# real directory a leaked mount costs disk instead of memory, and shows up in
# `findmnt` under one predictable path rather than among every other tmp file.
export TMPDIR="$BUILD/tmp"
[ -n "$STAGE_DIR" ] && export TMPDIR="$STAGE_DIR/tmp"
mkdir -p "$TMPDIR"
# Clear it, but unmount before deleting. A leaked loop mount from a previous
# run is exactly what is being cleaned up here, and `rm -rf` over one deletes
# the contents of the *mounted golden* rather than the mount point — turning a
# tidy-up into the destruction of a sealed image. Deepest first, so a mount
# inside a mount comes off in the right order.
while read -r m; do
    [ -n "$m" ] && umount "$m" 2>/dev/null || true
done < <(findmnt -rno TARGET --submounts "$TMPDIR" 2>/dev/null | sort -r)
rm -rf "${TMPDIR:?}"/*

# Resolve and verify every input before writing anything.
preflight
# The names the rest of this script guards on. Set from preflight rather than
# from a path test, so there is one place that decides and one place to look
# when a component is unexpectedly absent.
STORMDRIVE_BUILT="$HAVE_stormdrive"
STORMSTORAGE_BUILT="$HAVE_stormstorage"
STORMCONSOLE_BUILT="$HAVE_stormconsole"
CADVISOR_BUILT="$HAVE_cadvisor"
# ironprom (#1019) is built by stormcentral from its registry entry and never
# here: a staged build carries it (below), a local one leaves it out.
IRONPROM_BUILT=""
STORMLB_BUILT="$HAVE_stormlb"
VMIMAGES_BUILT="$HAVE_vmimages"
STORMVM_BUILT="$HAVE_stormvm"
STORMIMDS_BUILT="$HAVE_stormimds"
STORMIPMI_BUILT="$HAVE_stormipmi"
STORMRDP_BUILT="$HAVE_stormrdp"
STORMCLUSTER_BUILT="$HAVE_stormcluster"
STORMUPDATE_BUILT="$HAVE_stormupdate"
STORMOPTIONS_BUILT="$HAVE_stormoptions"
MINISMBD_BUILT="$HAVE_minismbd"
SECTIONSYSTEMS_BUILT="$HAVE_sectionsystems"
# Under ONLY these mean "the release carries it", not "this run built it".
#
# They decide the stormpump golden's boot.d start lines and each service's
# data and log blanks, and a staged build composes into a release whose other
# goldens are already there. Deciding them from what this run happened to
# build would stage a stormpump that starts none of the node's services.
# Every service is carried unless ABSENT names it.
#
# ABSENT names services a release does not carry. It defaulted to stormrdp
# and stormcluster until compose read a current image.toml (#217,
# stormcentral#86, closed): releases carry both now (11.80), and that default
# kept every staged stormpump from starting them. Empty by default.
if [ -n "$ONLY" ]; then
    ABSENT="${ABSENT-}"
    for _svc in stormdrive stormstorage stormconsole cadvisor ironprom stormlb vmimages stormvm stormimds stormipmi stormrdp stormcluster stormupdate stormoptions minismbd sectionsystems; do
        _v="$(echo "$_svc" | tr "[:lower:]" "[:upper:]")_BUILT"
        case " ${ABSENT:-} " in
            *" $_svc "*) eval "$_v=''" ;;
            *)           eval "$_v=carried" ;;
        esac
    done
    unset _svc _v
    echo "   services carried by the release: every one${ABSENT:+ but $ABSENT}"
fi
GOLDENS="$BUILD/goldens"

mkdir -p "$GOLDENS"

# ------------------------------------------------------- goldens as volumes
#
# A golden is a filesystem, and it is generated straight into the volume that
# will hold it. There is no image file at any point.
#
# The old shape wrote every golden into `$GOLDENS/<name>.img`, and the release
# then uploaded that file into a volume — so the same filesystem was built
# once, stored twice, and moved across the network in between. It also made
# the *file* the thing whose size and sparseness had to be reasoned about,
# which is where "is this 1 GB or is it 410 MB" came from. A filesystem
# written directly into its volume simply allocates what it uses.
#
# The volume's name is stable: `golden-<name>`. A rebuild does **not** delete
# and recreate it — a published release's pallet shares those exact slots, and
# the volume record is what the release was composed over. It is unsealed,
# overwritten in place and resealed, which is safe precisely because those
# slots are shared: a write to an extent with a reference count above one
# copies on write, so every release built on the old golden keeps the bytes it
# was built from.
# The recipe is this file, digested.
#
# It was a hand-bumped number, and the discipline failed the first time it was
# tested. The registry's ladder is configured in a `boot.d` unit written by
# *this script* into the stormpump golden, so changing it changed that
# golden's content — and stormpump's key is the digest of the stormpump
# binary, which had not moved. The build skipped it, the fix did not ship, and
# nothing said so.
#
# A golden is its inputs *and* the recipe that assembled them, and only one of
# those was in the key.
#
# That was first fixed by digesting this whole file, which was correct and far
# too coarse: every golden's key contained every line, so rewriting a *comment*
# rebuilt all fifty. This file says elsewhere that "rebuilding all 51 goldens
# takes 19 minutes, and a release that changes one binary has no business
# rewriting the other 50" — and the whole-file digest quietly took that back.
# Two comment edits in one update rebuilt everything.
#
# So the recipe is per section. The banner comments below already divide this
# file into the part that builds each thing, and a key contains the digest of
# the section its golden is built in, plus the shared part every golden
# depends on: the helper functions and everything before the first banner.
# Editing a comment in the stormpump section rebuilds stormpump; editing a
# helper still rebuilds all fifty, because it still can change all fifty.
#
# Two things make the split trustworthy, and both were live bugs in the
# obvious version:
#
#   Heredocs are content, not code. This file writes boot.d units and login
#   scripts through ~30 heredocs whose bodies are full of `#` comments and
#   even shell function definitions (`tty_node()` inside console-login). Those
#   lines are the *golden's* bytes — a change to one must rebuild — so the
#   scan tracks heredocs and never classifies what is inside one.
#
#   Functions are shared wherever they sit. `golden_from_dir` is defined in
#   the middle of the fedora section but builds goldens for half the file, so
#   it belongs to the shared part, not to fedora.
RECIPE_MAP="$BUILD/golden-recipes.tsv"
mkdir -p "$BUILD"
python3 - "${BASH_SOURCE[0]}" "$RECIPE_MAP" <<'PYRECIPE'
import hashlib, re, sys

src, out = sys.argv[1], sys.argv[2]
lines = open(src, encoding="utf-8", errors="replace").read().split("\n")
n = len(lines)

# Heredoc bodies first: everything else keys off knowing what is not code.
heredoc = [False] * n
opener = re.compile(r"<<-?\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\1")
term = None
for i, line in enumerate(lines):
    if term is not None:
        heredoc[i] = True
        if line.strip() == term:
            term = None
        continue
    m = opener.search(line)
    if m:
        term = m.group(2)

shared = [False] * n

# Top-level function bodies, which belong to every golden that calls them.
fn = re.compile(r"^[a-z_][a-z0-9_]*\(\)\s*\{")
i = 0
while i < n:
    if not heredoc[i] and fn.match(lines[i]):
        # `have_src() { ...; }` on one line closes itself.
        if lines[i].count("{") == lines[i].count("}"):
            shared[i] = True
            i += 1
            continue
        j = i
        while j < n and not (lines[j] == "}" and not heredoc[j]):
            j += 1
        for k in range(i, min(j + 1, n)):
            shared[k] = True
        i = j + 1
        continue
    i += 1

banner = re.compile(r"^# -{10,}")
starts = [i for i in range(n) if banner.match(lines[i]) and not heredoc[i]]
# Everything before the first section is setup every golden depends on.
for i in range(starts[0] if starts else n):
    shared[i] = True

digest = lambda text: hashlib.sha256(text.encode()).hexdigest()[:16]
common = digest("\n".join(lines[i] for i in range(n) if shared[i]))

rows = []
for idx, start in enumerate(starts):
    end = starts[idx + 1] - 1 if idx + 1 < len(starts) else n - 1
    body = "\n".join(lines[k] for k in range(start, end + 1) if not shared[k])
    # 1-based, inclusive, to match $LINENO.
    rows.append((start + 1, end + 1, digest(common + "\n" + body)))

with open(out, "w", encoding="utf-8") as f:
    # The shared digest, for any line that falls outside every section.
    f.write(f"0\t0\t{common}\n")
    for a, b, h in rows:
        f.write(f"{a}\t{b}\t{h}\n")
PYRECIPE

# The recipe for the section a given line is in.
#
# Called as `$(recipe_at $LINENO)` from the line that builds the key, so the
# section is the one the key is written in. `$LINENO` rather than
# `${BASH_LINENO[0]}` because the call sites are inside command substitutions
# and the caller's own line number is the unambiguous thing to ask for.
#
# A key built inside a helper resolves to the shared digest, which is right:
# what such a golden is made of is its input — a tar, a size — and the helper,
# both of which are already in the key.
recipe_at() {
    awk -v n="${1:-0}" -F'\t' '
        $1 == 0 { common = $3; next }
        $1 <= n && n <= $2 { print $3; found = 1; exit }
        END { if (!found) print common }
    ' "$RECIPE_MAP"
}

GOLDEN_ENGINE="${STORMBLOCK_ENGINE:-${SBREGISTRY_STORMBLOCK_URL:-http://forge.g16.lo:9090}}"
GOLDEN_NQN="${STORMBLOCK_NQN:-nqn.2026-09.lo.g16:stormcos}"
GOLDEN_MAP="$BUILD/golden-volumes.tsv"
GOLDEN_STATE="$BUILD/goldens.state"
mkdir -p "$GOLDEN_STATE"
: > "$GOLDEN_MAP"

# One connection to the subsystem serves every namespace on it, so this is
# done once and never per golden. Idempotent: connecting twice is not an error
# worth failing a build over.
gv_connect() {
    local host
    host=${GOLDEN_ENGINE#*://}; host=${host%%:*}
    nvme connect -t tcp -a "$host" -s 4420 -n "$GOLDEN_NQN" >/dev/null 2>&1 || true
}

# The engine's token, found as stormblock's CLI finds it (stormblock#107,
# stormcos#89): $STORMBLOCK_API_TOKEN, the file at $STORMBLOCK_TOKEN_FILE,
# /etc/stormblock/api_token, /var/lib/stormblock/api_token. None: no header.
engine_token() {
    local f
    [ -n "${STORMBLOCK_API_TOKEN:-}" ] && { printf '%s' "$STORMBLOCK_API_TOKEN"; return; }
    for f in "${STORMBLOCK_TOKEN_FILE:-}" /etc/stormblock/api_token /var/lib/stormblock/api_token; do
        [ -n "$f" ] && [ -s "$f" ] && [ -r "$f" ] && { tr -d '[:space:]' < "$f"; return; }
    done
    # None is not a failure: `token=$(engine_token)` must survive set -e.
    return 0
}

gv_api() {
    local method="$1" path="$2" body="${3:-}" token
    local -a auth=()
    token=$(engine_token)
    # Through curl's config on stdin, so the token is never in argv (ps).
    [ -n "$token" ] && auth=(-K -)
    if [ -n "$body" ]; then
        printf 'header = "Authorization: Bearer %s"\n' "$token" | \
        curl -sf "${auth[@]}" -X "$method" "$GOLDEN_ENGINE/api/v1$path" \
            -H 'Content-Type: application/json' -d "$body"
    else
        printf 'header = "Authorization: Bearer %s"\n' "$token" | \
        curl -sf "${auth[@]}" -X "$method" "$GOLDEN_ENGINE/api/v1$path"
    fi
}

gv_volume_field() {   # $1 name, $2 field
    gv_api GET /volumes | python3 -c '
import sys, json
name, field = sys.argv[1], sys.argv[2]
for v in json.load(sys.stdin).get("items", []):
    if v.get("name") == name:
        print(v.get(field, "")); break
' "$1" "$2"
}

# Attach the volume for a golden and echo the device. Creates it if it is not
# there, unseals it if it is.
# Which volume `sbregistry golden` made for a pinned image. It names them by
# the manifest digest it was asked for, so the name is itself a statement
# about which upstream artefact this is.
# Which volume `sbregistry golden` made for a pinned image.
#
# The layout is part of the name now. An image written at the volume root —
# which is what a root filesystem is, and what stormpump resolves `argv[0]`
# against — is `img-<digest>-root`; the bare `img-<digest>` is the old
# RouterOS arrangement with the filesystem one level down in `/rootfs`, kept
# because composed releases share extents with those goldens and deleting one
# damages every release that references it.
#
# So look for the root layout first and fall back to the legacy name. Without
# the fallback a build against an appliance that has only the old goldens
# finds nothing and reports the image as missing, which is a worse failure
# than using the layout it has.
sbreg_volume_for() {
    local digest="${2#sha256:}"
    local short="${digest:0:12}"
    local vol
    for vol in "fstemplate-img-${short}-root-raw" "fstemplate-img-${short}-raw"; do
        if [ -n "$(gv_volume_field "$vol" id)" ]; then
            echo "$vol"
            return 0
        fi
    done
    return 1
}

gv_open() {
    local name="$1" size="$2"
    # The engine takes `M`/`G`; `truncate`, which this used to call, took
    # either. A rejected size came back as an empty reply and a Python
    # traceback about column 1 of nothing, which says everything except what
    # was wrong.
    size=$(echo "$size" | tr 'kmgt' 'KMGT')
    local vol="golden-$name" id nsid exid blk reply
    id=$(gv_volume_field "$vol" id)
    if [ -z "$id" ]; then
        reply=$(gv_api POST /volumes "{\"name\":\"$vol\",\"size\":\"$size\",\"tier\":\"hot\",\"role\":\"data\"}") || {
            echo "   $name: $GOLDEN_ENGINE refused a $size volume" >&2; return 1; }
        id=$(printf '%s' "$reply" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])' 2>/dev/null) || {
            echo "   $name: could not read an id out of: ${reply:0:200}" >&2; return 1; }
    else
        # Sealed means immutable, which is what it is *between* builds. A
        # rebuild is the one thing entitled to lift that.
        [ "$(gv_volume_field "$vol" sealed)" = "True" ] && gv_api DELETE "/volumes/$id/seal" >/dev/null
        # A volume cannot shrink — the engine refuses it, and rightly, since
        # it cannot know what is at the end. So a golden whose declared size
        # changed is replaced rather than resized.
        #
        # Deleting it is safe for the same reason the whole composition is:
        # the slots are reference counted, so every published release that
        # composed over this golden keeps the extents it was built from. What
        # goes is the volume *record*, which only this build owns.
        #
        # This used to be a resize with `|| true` after it, which is how a
        # tightened size was asked for, refused, and reported as a success:
        # the sizes in this file changed and not one volume did.
        local have
        have=$(gv_volume_field "$vol" virtual_size_bytes)
        # `numfmt` and not `size_to_bytes`: that helper is defined a long way
        # below this one, and a golden is built before the script reaches it.
        if [ "$have" != "$(numfmt --from=iec "$size" 2>/dev/null)" ]; then
            # stderr, like every other word this function says: its stdout is
            # the device path and the caller captures it.
            echo "   $name: $(numfmt --to=iec "${have:-0}") -> $size, replacing the volume" >&2
            gv_api DELETE "/volumes/$id" >/dev/null || {
                echo "   $name: could not replace the volume at its new size" >&2; return 1; }
            id=""
        fi
    fi
    if [ -z "$id" ]; then
        reply=$(gv_api POST /volumes "{\"name\":\"$vol\",\"size\":\"$size\",\"tier\":\"hot\",\"role\":\"data\"}") || {
            echo "   $name: $GOLDEN_ENGINE refused a $size volume" >&2; return 1; }
        id=$(printf '%s' "$reply" | python3 -c 'import sys,json;print(json.load(sys.stdin)["id"])' 2>/dev/null) || {
            echo "   $name: could not read an id out of: ${reply:0:200}" >&2; return 1; }
    fi
    reply=$(gv_api POST /exports "{\"volume_id\":\"$id\",\"protocol\":\"nvmeof\"}") || {
        echo "   $name: the engine would not export $vol" >&2; return 1; }
    exid=$(printf '%s' "$reply" | python3 -c 'import sys,json;d=json.load(sys.stdin);print(d["id"],d.get("nsid",1))' 2>/dev/null) || {
        echo "   $name: could not read an export out of: ${reply:0:200}" >&2; return 1; }
    nsid=${exid#* }; exid=${exid%% *}
    # Matched on the namespace's UUID, which *is* the volume's id.
    #
    # Two wrong answers came before this one, and both are worth recording.
    #
    # Matching on the nsid the engine returns: that number is the namespace
    # id inside the engine's own per-volume target
    # (`nqn.2024.io.stormblock:<volume>`), while this host connects to the
    # shared subsystem (`nqn.2026-09.lo.g16:stormcos`), where namespaces are
    # numbered independently. They usually agree, which is why it worked for
    # months and then did not: the engine said `nsid: 1` and the kernel had
    # the volume at nsid 3, so the wait timed out on a namespace that would
    # never appear while the right device sat there attached.
    #
    # Matching on "whichever device appeared while we waited": wrong, and
    # worse than wrong. A redial disconnects the whole subsystem, so every
    # device disappears and reappears at once and "new" describes all of
    # them. It picked one at random and `mkfs.ext4` wrote a filesystem onto
    # another volume's namespace.
    #
    # The kernel exposes each namespace's UUID, and the engine sets it to the
    # volume id. That is an identity, not a position: it survives a redial,
    # it does not care what order devices enumerate in, and there is exactly
    # one right answer.
    gv_connect
    local tries=0
    while [ $tries -lt 40 ]; do
        for blk in /sys/block/nvme*n*; do
            [ -r "$blk/uuid" ] || continue
            if [ "$(cat "$blk/uuid" 2>/dev/null)" = "$id" ]; then
                printf '%s\t%s\t%s\n' "$id" "$exid" "/dev/$(basename "$blk")" \
                    > "$GOLDEN_STATE/$name.open"
                # The redial is spent per stall, not per build.
                #
                # This flag was set on the first redial and never cleared, so
                # a build got exactly one recovery out of ~58 goldens and
                # every later stall was fatal — "no device appeared", which
                # reads as a storage fault rather than a session nobody hung
                # up. Three builds died that way in one afternoon, each at a
                # different golden, each needing a plain rerun.
                #
                # Cleared on success, because the connection that just worked
                # is evidence the previous one was the problem and this one is
                # not. A stall that repeats without any golden succeeding in
                # between still gets exactly one redial and then fails.
                unset GV_REDIALLED
                echo "/dev/$(basename "$blk")"
                return 0
            fi
        done
        sleep 0.5; tries=$((tries + 1))
    done
    # A connection that survived the appliance restarting is not a
    # connection.
    #
    # `nvme connect` on a subsystem this host already has an association with
    # is a no-op, so after the engine restarts the association is stale, the
    # namespace never appears, and every golden fails on the first one with
    # "no device appeared" — which reads as a storage fault and is a session
    # nobody hung up. Drop it and dial again, once.
    if [ -z "${GV_REDIALLED:-}" ]; then
        echo "   $name: no namespace for $id on a connection that may have outlived a restart; redialling" >&2
        nvme disconnect -n "$GOLDEN_NQN" >/dev/null 2>&1 || true
        GV_REDIALLED=1
        gv_api DELETE "/exports/$exid" >/dev/null
        gv_open "$name" "$size"
        return $?
    fi
    # Never leave an export standing for a device that never appeared: the
    # volume then cannot be deleted or reopened, and the next build fails
    # somewhere else entirely.
    gv_api DELETE "/exports/$exid" >/dev/null
    echo "   $name: no namespace with uuid $id appeared on $GOLDEN_NQN" >&2
    return 1
}

# Finish a golden: read it back for its digest, withdraw the export, seal it.
#
# The read-back is the digest *and* the check. It is the only thing that
# proves the bytes reached the appliance, and a golden nothing verified is one
# every clone of it inherits.
gv_close() {
    local name="$1" id exid dev sum bytes
    read -r id exid dev < "$GOLDEN_STATE/$name.open" || return 1
    sync
    sum=$(dd if="$dev" bs=4M status=none | sha256sum | cut -d' ' -f1)
    bytes=$(blockdev --getsize64 "$dev")
    gv_api DELETE "/exports/$exid" >/dev/null
    gv_api POST "/volumes/$id/seal" '{"force":true}' >/dev/null
    rm -f "$GOLDEN_STATE/$name.open"
    printf '%s\t%s\t%s\t%s\n' "$name" "golden-$name" "$sum" "$bytes" >> "$GOLDEN_MAP"
    printf '%s\t%s\n' "$sum" "$bytes" > "$GOLDEN_STATE/$name.done"
}

# Release anything a failed build left attached, for the same reason the loop
# mounts are released: an export outliving its build blocks the next one.
release_exports() {
    local f name id exid dev
    for f in "$GOLDEN_STATE"/*.open; do
        [ -e "$f" ] || continue
        name=$(basename "$f" .open)
        read -r id exid dev < "$f"
        gv_api DELETE "/exports/$exid" >/dev/null 2>&1 && echo "   released export for $name" >&2
        rm -f "$f"
    done
}

# A blank golden: an empty filesystem of $2, created and sealed with nothing
# put into it.
#
# These are the cheapest thing in the build to get right and were the most
# expensive thing to get wrong. There are twenty-five of them — every PVC size
# class, every service's data and log volume — and *a blank has no inputs*.
# Its content is settled entirely by its size and the format it is made with,
# so there is nothing a rebuild could pick up and nothing to decide.
#
# They were rebuilt on every run regardless, and the cost is not the seconds.
# `mkfs` stamps a fresh filesystem UUID each time, so twenty-five volumes came
# out different on every build, the data slab composed over them differed, and
# a release that changed nothing still looked changed. Keyed on the only two
# things that can vary, they are made once and found thereafter.
# A digest over a directory tree's contents, for a golden copied out of one.
#
# Content, not a listing. Paths and sizes are cheap to hash and would miss a
# module rebuilt to the same length, which is exactly the change that matters
# and exactly the kind of staleness this build has shipped before. 178 MB of
# modules costs about a second, against the twenty a rebuild costs.
tree_key() {
    local d
    for d in "$@"; do
        [ -e "$d" ] || continue
        find "$d" -type f -print0 | sort -z | xargs -0 sha256sum 2>/dev/null
    done | sha256sum | cut -d' ' -f1
}

# What a component's source and binaries are right now, for a golden built out
# of them. Fails loudly rather than returning nothing: an empty key matches an
# empty key, so a typo would make a golden permanently "unchanged".
# The commit a component was *built* from, as preflight recorded it.
#
# Not `git rev-parse HEAD`, which is what several of these used and which is
# only the same answer while nothing moves. flowsdn is under active
# development and a build raced it: preflight measured the binaries at
# a5984ad and the golden, minutes later, recorded f8933c6 — one release
# claiming two commits for one component, neither of them wrong at the moment
# it was read.
#
# Provenance has to be a fact about the artefact, so it comes from the same
# place the artefact's digest does.
src_commit() {
    local var="SRCPROV_$(printf '%s' "$1" | tr '-' '_')"
    local v="${!var:-}"
    if [ -n "$v" ]; then
        printf '%s' "${v%%:*}"
    else
        # Not in COMPONENTS — a source the preflight never measured. Say so
        # rather than reaching for HEAD, which would look like an answer.
        printf 'unknown'
    fi
}

srckey() {
    local c key var out="" pre="${SRCKEY_PREFIX:-SRCKEY_}"
    for c in "$@"; do
        var="$pre$(printf '%s' "$c" | tr '-' '_')"
        key="${!var:-}"
        if [ -z "$key" ]; then
            echo "   srckey: no source key for '$c' — is it in COMPONENTS, and did it build?" >&2
            return 1
        fi
        out="$out $key"
    done
    printf '%s' "$out"
}

# Has this golden already been built from exactly these inputs?
#
# Answers on the stamp *and* on the volume being there: a note about a golden
# that was deleted is not a reason to skip making one. On a hit it records the
# golden in this run's map and reports it, so the caller's only job is to skip
# the work.
golden_unchanged() {
    local name="$1" key="$2"
    # `REBUILD_ALL=1` — build everything, whatever the stamps say.
    #
    # The skip is keyed on inputs this script knows how to hash: a component's
    # commit and binary digests, a kernel version, the digest of this script.
    # Plenty changes that none of those cover — a base image republished under
    # the same tag, a file edited in place, a doubt about what a golden
    # actually contains — and the only lever for that was deleting stamp files
    # by hand, one per golden, in a directory whose layout you have to know.
    if [ -n "${REBUILD_ALL:-}" ]; then
        [ -n "${REBUILD_ALL_SAID:-}" ] || {
            echo "   REBUILD_ALL=1: every golden is being rebuilt, stamps ignored" >&2
            REBUILD_ALL_SAID=1
        }
        return 1
    fi
    [ -n "$key" ] || return 1
    # `.prov` among them: a golden that cannot say where it came from is
    # rebuilt rather than skipped. That is what makes this self-healing — the
    # first build after the requirement arrived remakes everything, and every
    # build after it skips.
    [ -f "$GOLDEN_STATE/$name.src" ] && [ -f "$GOLDEN_STATE/$name.done" ] || return 1
    [ -f "$GOLDEN_STATE/$name.prov" ] || return 1
    [ "$(cat "$GOLDEN_STATE/$name.src")" = "$key" ] || return 1
    [ -n "$(gv_volume_field "golden-$name" id)" ] || return 1
    echo "   $name: unchanged, keeping the existing golden"
    printf '%s\tgolden-%s\t%s\t%s\n' "$name" "$name" \
        "$(cut -f1 "$GOLDEN_STATE/$name.done")" "$(cut -f2 "$GOLDEN_STATE/$name.done")" \
        >> "$GOLDEN_MAP"
    report "$name"
}

# The key is what decides a rebuild; the source is what the manifest records.
# They are the same thing stated for two audiences, so one call sets both and
# neither can be forgotten on its own.
stamp_golden() {
    printf '%s\n' "$2" > "$GOLDEN_STATE/$1.src"
    golden_source "$1" "${3:-$2}"
}

blank_golden() {
    local name="$1" size="$2"
    wanted "$name" || return 0
    local key="blank@$size@$(recipe_at $LINENO)"
    if [ -f "$GOLDEN_STATE/$name.src" ] && [ -f "$GOLDEN_STATE/$name.done" ] \
       && [ -f "$GOLDEN_STATE/$name.prov" ] \
       && [ "$(cat "$GOLDEN_STATE/$name.src")" = "$key" ] \
       && [ -n "$(gv_volume_field "golden-$name" id)" ]; then
        echo "   $name: unchanged, keeping the existing golden"
        printf '%s\tgolden-%s\t%s\t%s\n' "$name" "$name" \
            "$(cut -f1 "$GOLDEN_STATE/$name.done")" "$(cut -f2 "$GOLDEN_STATE/$name.done")" \
            >> "$GOLDEN_MAP"
        report "$name"
        return 0
    fi
    local mnt
    mnt=$(mkfs_golden "$name" "$size") || return 1
    seal "$mnt"
    stamp_golden "$name" "$key" "blank ext4 $size"
    report "$name"
}

# Make an ext4 golden of $2 bytes in the volume `golden-$1`, mount it, and echo
# its mount point.
# The caller fills it and calls `seal`.
# Unmount anything a failed build left behind.
#
# `mkfs_golden` mounts and `seal` unmounts, so a build that dies between them
# leaves a loop mount holding an image. The next build then fails clearing its
# tmp directory — "Device or resource busy", naming a path and not the reason —
# and that is exactly the leak ~/CLAUDE.md warns about, where two stray mounts
# were found holding a tmpfs that was already full.
#
# On EXIT rather than only on error: an interrupted build (Ctrl-C, a killed
# ssh) leaks the same way.
release_mounts() {
    local m
    for m in $(mount | grep -o "$BUILD/tmp/tmp\.[A-Za-z0-9]*" | sort -u); do
        umount "$m" 2>/dev/null && echo "   released $m" >&2
    done
}
trap 'release_mounts; release_exports' EXIT

# $3 is what the filesystem is for, and it decides how it is formatted:
#
#   ro     a content golden. Sealed at build time, mounted read-only
#          for the life of the image, and a workload that needs to write takes
#          a PVC. No journal, because a journal exists to make a write
#          survivable and there are no writes. No reserved blocks, because the
#          5% ext4 keeps back is for root to recover a filesystem that filled
#          up, and this one cannot fill up. Both would otherwise be inherited
#          by every clone on every node, for ever.
#
#   blank  (the default) a template. It is cloned and then *written* — a claim grows into
#          one, a service logs into one — so it keeps its journal and its
#          reserve. A blank without a journal is data loss waiting for a power
#          cut, which is why this is stated per golden and never inferred from
#          a name.
mkfs_golden() {
    # Defaulting to `blank` is the safe way round. A content golden that is
    # not marked keeps a journal it does not need, which costs a few megabytes.
    # A blank that is not marked would lose one it does need.
    local name="$1" size="$2" kind="${3:-blank}"
    # A rebuild that has begun voids the old provenance claim now, not when
    # it finishes: a failed or migrated build must leave *no* stamp — absent
    # says "unknown", which is honest — never the previous golden's stamp
    # beside bytes it no longer describes (#19).
    rm -f "$GOLDEN_STATE/$name.src" "$GOLDEN_STATE/$name.done"
    # ext4 labels are 16 bytes and mke2fs warns on every longer one. The label
    # is cosmetic here — a volume is named by the slab, not by this — so it is
    # truncated deliberately rather than warned about on every build.
    local mkfs_opts="-q -F -b 4096"
    case "$kind" in
        ro)    mkfs_opts="$mkfs_opts -O ^has_journal -m 0" ;;
        blank) ;;
        *)     echo "   mkfs_golden $name: unknown kind '$kind' (ro|blank)" >&2; return 1 ;;
    esac
    # Staged: the platform makes the golden. Ask for it by name, size and
    # kind, and wait for it to be mounted where this build writes it.
    if [ -n "$STAGE_DIR" ]; then
        local dir="$STAGE_OUT/$name" i
        stage_describe "$name" "$size" "$kind"
        printf '@@NEED {"name":"%s","size":"%s","kind":"%s"}\n' \
            "$name" "$(echo "$size" | tr 'kmgt' 'KMGT')" "$kind" >&2
        for i in $(seq 600); do mountpoint -q "$dir" && break; sleep 0.5; done
        mountpoint -q "$dir" || { echo "   $name: the platform did not provide $dir" >&2; return 1; }
        printf '%s\n' "$name" > "$GOLDEN_STATE/$name.owner"
        echo "$dir"
        return 0
    fi
    local dev
    dev=$(gv_open "$name" "$size") || return 1
    # shellcheck disable=SC2086
    mkfs.ext4 $mkfs_opts -L "${name:0:16}" "$dev"
    local mnt
    mnt=$(mktemp -d)
    mount "$dev" "$mnt"
    # `seal` is handed a mount point and nothing else, so the golden it
    # belongs to has to be findable from it.
    printf '%s\n' "$name" > "$GOLDEN_STATE/$(basename "$mnt").owner"
    echo "$mnt"
}

# A golden that starts as a copy-on-write clone of another golden, $3, grown
# to $2: staged only, since the platform makes the clone. Asked for like
# mkfs_golden's (`@@NEED`, kind `clone`, with `from`), and sealed the same way.
clone_golden() {
    local name="$1" size="$2" from="$3" dir="$STAGE_OUT/$1" i
    [ -n "$STAGE_DIR" ] || { echo "   $name: a clone of $from is made by the platform (stage mode)" >&2; return 1; }
    printf '@@NEED {"name":"%s","size":"%s","kind":"clone","from":"%s"}\n' \
        "$name" "$(echo "$size" | tr 'kmgt' 'KMGT')" "$from" >&2
    for i in $(seq 600); do mountpoint -q "$dir" && break; sleep 0.5; done
    mountpoint -q "$dir" || { echo "   $name: the platform did not provide $dir" >&2; return 1; }
    printf '%s\n' "$name" > "$GOLDEN_STATE/$name.owner"
    # What the staged summary reads, as mkfs_golden writes it (#172: a clone
    # was otherwise reported as "named in ONLY and not staged").
    printf '%s\n' "$(echo "$size" | tr 'kmgt' 'KMGT')" > "$STAGE_DIR/$name.size"
    printf 'clone\n' > "$STAGE_DIR/$name.kind"
    echo "$dir"
}

seal() {
    local mnt="$1" owner="$GOLDEN_STATE/$(basename "$1").owner" name
    # **No ssh host key in any golden** (#1485, #1739): one baked in is every
    # node's identity at once, and the node's sshd never serves it (each node
    # makes its own, sshd-unit.sh). Refused here so it covers every golden this
    # script writes, clones included: forge1 still had the build VM's key
    # because fedora clones a fedora-base staged before #1485 removed them.
    if ls "$mnt"/etc/ssh/ssh_host_* > /dev/null 2>&1; then
        echo "   $(cat "$owner" 2>/dev/null || basename "$mnt"): carries ssh host keys, refusing to seal it (#1739): $(cd "$mnt" && ls etc/ssh/ssh_host_* | tr '\n' ' ')" >&2
        exit 1   # not return: a caller under || would carry on
    fi
    if [ -n "$STAGE_DIR" ]; then
        name=$(cat "$owner"); rm -f "$owner"
        # The golden is the volume the platform mounted, written in place.
        # Flushed here; the platform unmounts, checks and seals it.
        sync -f "$mnt"
        stage_record "$name" "$mnt"
        return 0
    fi
    sync
    umount "$mnt"
    rmdir "$mnt"
    if [ -f "$owner" ]; then
        name=$(cat "$owner"); rm -f "$owner"
        gv_close "$name"
    fi
}

# The digest and the size come from the volume, read back after it was
# written — there is no file to stat. `gv_close` records them; a golden that
# was skipped has them from the build that made it.
report() {
    local name="$1" sum bytes prov
    if [ ! -f "$GOLDEN_STATE/$name.done" ]; then
        echo "   $name: nothing recorded — the golden was not written" >&2
        return 1
    fi
    # Every golden says where it came from, and the build stops if one cannot.
    #
    # A digest says the bytes are these bytes. It does not say which source
    # produced them, and that is the question asked when something is wrong:
    # a coredns golden built from stormcoredns once carried an upstream claim
    # for weeks, and an issue was filed against the wrong project on the
    # strength of it (#19). This field was silently emptied for every
    # hand-assembled golden when the build moved to volumes, which is exactly
    # how that happens again.
    if [ ! -f "$GOLDEN_STATE/$name.prov" ]; then
        echo "   $name: no source recorded. Every golden is associated with what" >&2
        echo "   built it — a component's commit and binary digests, an image" >&2
        echo "   digest, a kernel version, or 'blank' for an empty filesystem." >&2
        echo "   Call golden_source before report." >&2
        return 1
    fi
    prov=$(cat "$GOLDEN_STATE/$name.prov")
    read -r sum bytes < "$GOLDEN_STATE/$name.done"
    printf '%s\t%s\t%s\t%s\t%s\n' golden "$name" "$sum" "$bytes" "$prov" >> "$MANIFEST"
    printf '  %-12s %8s volume  %s  %s\n' \
        "$name" "$(numfmt --to=iec "$bytes")" "${sum:0:12}" "${prov:0:46}"
}

# What a golden was built from. Recorded beside it, and required by `report`.
#
# `<component>@<commit>` first, and `<component>@<commit>:<digest>` where the
# binary digest travels too — the shape compose-release.py reads a release's
# components from. stormpump, stormblock and registry stamped a bare
# ` <commit>:<digest>`, with no name and a leading space, so a release could
# not say which commit of any of the three it carried (#58).
golden_source() {
    printf '%s\n' "$2" > "$GOLDEN_STATE/$1.prov"
}

# Stage mode: what the filesystem is to be — its size, and ro or blank —
# beside the tar, for the builder that makes it.
stage_describe() {
    printf '%s\n' "$(echo "$2" | tr 'kmgt' 'KMGT')" > "$STAGE_DIR/$1.size"
    printf '%s\n' "$3" > "$STAGE_DIR/$1.kind"
}

# Stage mode's gv_close: the golden's content digest is its record, in the
# same two places a volume's is, and is reported to the platform, which reads
# the device digest itself when it seals the volume.
# A deterministic digest of a tree: every path with its type, mode, owner,
# group and link target, then every regular file's content. Two builds of the
# same tree agree, whatever the order readdir returned or the clock said.
# Defined before any recipe runs: `seal` calls it for every staged golden.
tree_digest() {
    ( cd "$1" && {
        find . -mindepth 1 -printf '%P\t%y\t%m\t%U\t%G\t%l\n' | LC_ALL=C sort
        find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
      } ) | sha256sum | cut -d' ' -f1
}

stage_record() {
    local name="$1" mnt="$2" sum
    sum=$(tree_digest "$mnt")
    # A blank is its size: every empty tree has one digest, so the platform
    # called a 64M log volume rebuilt at 1G unchanged and kept the 64M (#1842).
    if [ "$(cat "$STAGE_DIR/$name.kind" 2>/dev/null)" = blank ]; then
        sum=$(printf '%s blank %s\n' "$sum" "$(cat "$STAGE_DIR/$name.size")" | sha256sum | cut -d' ' -f1)
    fi
    printf '@@CONTENT {"name":"%s","content_sha256":"%s"}\n' "$name" "$sum" >&2
    printf '%s\t%s\t%s\t%s\n' "$name" "golden-$name" "$sum" 0 >> "$GOLDEN_MAP"
    printf '%s\t%s\n' "$sum" 0 > "$GOLDEN_STATE/$name.done"
}

# ---------------------------------------------------------------- stormpump
#
# The root filesystem, and the smallest of the four: one binary, its
# libraries, and the boot manifest that starts everything else.
if wanted stormpump; then
echo "== stormpump — PID 1 =="
if [ "$KARCH" = aarch64 ]; then
    # aarch64 (#1489): static musl, cross-linked by rust-lld (stormpump's own
    # .cargo/config.toml, its `make linux-arm`), so PID 1 and stormport need no
    # libraries from this x86_64 box.
    # ring's build script compiles C: zig's cross compiler when the box has
    # cargo-zigbuild (as stormblock's aarch64 build does), else clang for the
    # target (ring's C is freestanding) with llvm-ar.
    if command -v cargo-zigbuild > /dev/null; then
        ( cd "$STORMPUMP_SRC" && cargo zigbuild $(profile_flag "$STORMPUMP_SRC") --quiet --locked \
              --target aarch64-unknown-linux-musl -p stormpump -p stormport )
    else
        ( cd "$STORMPUMP_SRC" && CC_aarch64_unknown_linux_musl=clang CFLAGS_aarch64_unknown_linux_musl=--target=aarch64-linux-musl \
              AR_aarch64_unknown_linux_musl="$(command -v llvm-ar || command -v aarch64-linux-gnu-ar)" \
              cargo build $(profile_flag "$STORMPUMP_SRC") --quiet --locked --target aarch64-unknown-linux-musl -p stormpump -p stormport )
    fi
    STORMPUMP_BIN="$(target_dir "$STORMPUMP_SRC")/aarch64-unknown-linux-musl/$(cargo_profile "$STORMPUMP_SRC")/stormpump"
else
( cd "$STORMPUMP_SRC" && cargo build $(profile_flag "$STORMPUMP_SRC") --quiet --locked )
# Where cargo put it, asked rather than assumed: a builder's CARGO_TARGET_DIR
# is not the tree's own target/.
STORMPUMP_BIN="$(target_dir "$STORMPUMP_SRC")/$(cargo_profile "$STORMPUMP_SRC")/stormpump"
fi
# The mount list it carries (#259) is part of its key: a volume added to
# image.toml's [mounts] is a different stormpump golden.
# deploy/node/*.sh are installed into this golden (boot-ok, timesync,
# stormraid's wrapper), so a change to one is a new stormpump (#381: a
# boot-ok fix came back "unchanged").
GOLDEN_KEY="$(srckey stormpump)@32M@ro@mounts:$(python3 -c 'import sys,tomllib,hashlib; print(hashlib.sha256("\n".join(tomllib.load(open(sys.argv[1],"rb"))["mounts"]["list"]).encode()).hexdigest()[:16])' "$(cd "$(dirname "$0")" && pwd)/image.toml")@node:$(cat "$(cd "$(dirname "$0")" && pwd)"/node/*.sh | sha256sum | cut -c1-16)@manifests:$(cd "$MANIFESTS_DIR/.." && find manifests cadvisor-tls -type f | LC_ALL=C sort | xargs sha256sum | sha256sum | cut -c1-16)@$(recipe_at $LINENO)"
if ! golden_unchanged stormpump "$GOLDEN_KEY"; then
MNT=$(mkfs_golden stormpump 32M ro)
mkdir -p "$MNT"/{sbin,lib64,dev,proc,sys,run,tmp,var/log,p,d,l}
# The mount points of rd.stormblock.mount=, under short names, and the names
# every manifest uses for them. The kernel command line holds 2048 bytes and
# the EFI stub drops what does not fit: the long paths took 11.68 to 2208
# bytes, and it booted with nothing mounted (#236). Relative links, so they
# resolve inside whichever root they are read from.
ln -sfn p "$MNT/pallets"
ln -sfn d "$MNT/data"
ln -sfn l "$MNT/logs"
# Container logs, at the path Kubernetes reads them from. The mount point
# only: the initramfs mounts the pod-logs volume here (#231). On the root
# itself they filled it and stayed there across boots.
mkdir -p "$MNT/var/log/pods"
# The kubelet writes each pod's volumes here and stormpump mounts them from
# here, so the directory has to exist on the *host*. The mount point only:
# the initramfs mounts the kubelet-data volume here (#231).
mkdir -p "$MNT/var/lib/kubelet"

# Kernel modules to load at boot.
#
# The kernel here has veth and vxlan as modules rather than built in, and this
# node had no way to load either: no modprobe on the root filesystem, so even
# the kernel's own auto-load path had nowhere to go. Cilium's agent asked for a
# veth pair and got "operation not supported", which names neither the module
# nor the mechanism.
#
# /etc/modules-load.d is the systemd-modules-load convention, used so that
# somebody looking for what this node loads finds it where they would look on
# any other Linux box.
# Soft dependencies the kernel does not declare itself (#280), in the
# modprobe.d form every module loader reads: kmod's modprobe in the initramfs
# and in containers, and stormpump's loader (stormpump#91). Audited against
# the 7.2.8 modules for the NICs the fleet and its likely additions carry
# (mlx4, mlx5, ixgbe, i40e, ice, bnxt, tg3, igb, e1000e, r8169, virtio_net):
# only mlx4 splits its network half into a second module that nothing loads.
# Its verbs half, mlx4_ib, is loaded too (#914): RoCE on the X9 blades'
# ConnectX-3 for SMB Direct and NFS-over-RDMA (owner on rocketsmbd#19). RoCE runs
# on the Ethernet port; there is no InfiniBand fabric.
mkdir -p "$MNT/etc/modprobe.d"
cat > "$MNT/etc/modprobe.d/stormcos.conf" <<'MODPROBE'
# ConnectX-3: mlx4_core claims the PCI ID (15b3:1003/1007); its Ethernet ports
# are mlx4_en, which binds only to the auxiliary device mlx4_core creates at
# the end of its probe. Without this the port never appears (#211, #280).
# RoCE (#914): mlx4_ib is the card's verbs device, ib_uverbs gives
# /dev/infiniband/uverbs*, rdma_ucm /dev/infiniband/rdma_cm (it pulls rdma_cm,
# iw_cm, ib_core). Only with the card: a node without a ConnectX-3 loads none.
softdep mlx4_core post: mlx4_en mlx4_ib ib_uverbs rdma_ucm
# Sound is not in the server image (#254: it is the optional `wireless` set),
# but modules.alias still maps the HDA controller and the PC speaker to it, so
# coldplug asked for them and logged "would not load" on every pve boot
# (#551, #545). Not chosen by alias resolution here; an image that carries
# sound drops these two lines.
blacklist snd_hda_intel
blacklist snd_pcsp
# SCTP (#1512, flowsdn#457) is not blacklisted, unlike Fedora's default: the
# kernel loads it the first time a socket(…, IPPROTO_SCTP) is opened, as on
# upstream Kubernetes, where SCTP Services are GA (the master's B on #1512). A
# node nothing asks for SCTP never loads it. The price: any pod can load it.
# End-to-end T10 PI (#1016): Broadcom's tri-mode HBAs (9500/9600, mpi3mr) offer
# DIX, but the driver advertises DIF only unless asked (prot_mask def=0x07).
# 0x77 adds DIX types 0-3 (the driver drops DIX type 0 itself on NVMe), so sd
# registers an integrity profile and the host generates the tags the card and
# the drive check. prot_guard_mask=1 offers the T10 CRC guard only: with the IP
# checksum also offered (def=3) sd picks IP and the card converts, so the tag
# the host makes would not be the one the drive checks. The format then reads
# T10-DIF-TYPE1-CRC on a type1-formatted drive. mpt3sas (HBA330, 9300) has no
# DIX at all: docs/STORAGE.md, "Protection information".
options mpi3mr prot_mask=0x77 prot_guard_mask=1
MODPROBE
# Each host port's FEC (#958, stormpump#235): the one node setting both boot
# and runtime follow. stormpump pins it on a module insert or a link flap, with
# no reboot; stormbootx pins the same at boot (`fec_pin`, its own default is the
# standard). The owner: "RS is the 25gig standard", so 25G -> RS (802.3by
# Clause 108) is the default, pinned by our end, never left to the switch. Keyed
# by the port's highest *supported* speed, never the negotiated one (a wrong FEC
# has no link). A speed not listed is left alone; [port] keys are exceptions.
mkdir -p "$MNT/etc/stormcos"
cat > "$MNT/etc/stormcos/port-fec.toml" <<'PORTFEC'
# Each host port's FEC, pinned by the OS (stormpump) when a module is present or
# plugged in, or the link drops (stormcos#958). Speeds are Mb/s; values are
# rs | baser | off | auto. A speed not listed is left alone ("unmanaged").
fec_by_speed = { 25000 = "rs" }

# Exceptions, by MAC or interface name, over the table:
[port]
# "e8:eb:d3:94:a2:80" = "rs"
PORTFEC
mkdir -p "$MNT/etc/modules-load.d"
cat > "$MNT/etc/modules-load.d/stormcos.conf" <<'MODULES'
# Pod interfaces: every container gets one end of a veth pair.
veth
# The overlay Cilium is configured for (routing-mode: tunnel, vxlan).
vxlan

# tc attachment, as a fallback.
#
# Cilium uses tcx (BPF links) on kernels >= 6.6 and needs neither of these
# there. That makes them the worst kind of missing dependency: everything works
# until the day it falls back. Cheap to carry, so carry them.
cls_bpf
sch_ingress

# Link aggregation and VLANs.
#
# Named here for the same reason veth and vxlan are, and it is worth stating
# because it is not obvious: these are *virtual* drivers with no device to
# announce them. The modalias walk binds drivers to hardware that says what it
# is, so it can never load one of these however many passes it makes — a node
# with two 25G ports and a switch expecting a port-channel simply has no
# bonding driver, and /sys/class/net/bonding_masters does not exist to tell
# anyone why.
bonding
8021q

# Mellanox ConnectX-3 Ethernet (#211). mlx4_core binds the card from its PCI
# modalias, but the Ethernet half, mlx4_en, has no modalias of its own:
# discovery loads mlx4_core and stops, and the port never appears. On the X9
# blades (server1/3/7/8) that left the ConnectX-3 present in lspci and absent
# from /sys/class/net. Named here so it is asked for; on a node without the
# card it loads and binds nothing. (ConnectX-4 and later, mlx5_core, carry
# Ethernet in the core driver and need nothing.) The initramfs half is
# stormblock#250.
mlx4_en

# NVMe over TCP (#538): stormblock-csi's node plugin attaches by writing to
# /dev/nvme-fabrics, which exists only once this is loaded, and it has no
# modprobe. nvme-tcp would load on demand; named anyway so a missing one is said
# at boot. Virtual again: no device announces them.
nvme-fabrics
nvme-tcp

# L7 policy redirection. enable-l7-proxy is on in the ConfigMap, and TPROXY is
# how the redirect is done — a declared feature with no module behind it fails
# on the first policy that uses it, not at boot.
xt_TPROXY

# pstore's UEFI backend (#461): a kernel panic writes its last dmesg into UEFI
# variables, the next boot reads it from /sys/fs/pstore, and stormpump keeps it
# in system-data's crash records. No reserved memory, so it works on every UEFI
# machine and in OVMF. Fedora builds it as a module; a modalias never asks for
# it, so it is named here.
efi_pstore
xt_socket

# Masquerading — not services.
#
# **This comment used to say kube-proxy-replacement was false and that
# kube-proxy programs services in iptables.** It has not been false since the
# replacement was turned on, and the note beside the kubelet already said the
# opposite ("kube-proxy is not run: Cilium replaces it"). Two comments
# disagreeing about the service dataplane is how somebody adds a kube-proxy
# back, or hunts an xt_ module that nothing has asked for since.
#
# What still needs these is `enable-ipv4-masquerade`: Cilium's eBPF datapath
# handles service load balancing, and masquerading on this kernel still goes
# through the NAT tables. Without them the rules simply do not load and egress
# does not work, with nothing in any log naming a module.
# nftables, which is what "iptables" actually is now.
#
# The audit predicted the iptables family would be missing; it did not predict
# that loading the *legacy* set would not be enough. Fedora's iptables is
# iptables-nft — a front end over nftables — so the kernel side it needs is
# nf_tables plus the nft_compat shim that maps xt_ matches onto it. Without
# them every call fails as
#
#     iptables: Failed to initialize nft: Protocol not supported
#
# which names a protocol and no module, and Cilium retries it forever.
nf_tables
nft_compat
nft_chain_nat
# flowsdn's masquerade DaemonSet: its one rule's `masquerade` is this module, and
# it would otherwise wait for the kernel's request_module. Named so a missing one
# is said at boot (#828), as the rest of the pod network's are.
nft_masq
# No `nfnetlink` (#589's check): it is nf_tables' own dependency when it is a
# module, loaded with it, and nothing to load when it is built in. Named here it
# printed "kernel module nfnetlink is not in modules.dep" on every boot.

ip_tables
ip6_tables
iptable_nat
iptable_filter
iptable_mangle
iptable_raw
nf_nat
nf_conntrack
xt_conntrack
xt_comment
xt_mark
xt_addrtype
xt_multiport
xt_statistic
xt_MASQUERADE
# The CT target, for Cilium's NOTRACK rules on proxy traffic. Its absence
# reports as "Extension CT revision 0 not supported, missing kernel module?"
# — which does at least ask the right question.
xt_CT
# SNAT/DNAT targets. Requested by the kernel as the alias ipt_SNAT.
xt_nat

# Virtualisation.
#
# **Auto-loading cannot reach these.** The kernel loads a module when something
# asks for a device it provides, and /dev/kvm does not exist until kvm_intel is
# loaded — so nothing can trigger it by opening it. Same for /dev/net/tun and
# tun. Without them a node has no /dev/kvm and cannot start a VM at all, and
# the hypervisor's complaint is about a missing device rather than a missing
# module.
#
# kvm_intel/kvm_amd are not listed: they are per-CPU, and one of them fails on
# any given machine. PID 1 loads the CPU's own modalias instead, which resolves
# to the right one — the same thing udev's cpu rule does, and there is no udev
# here.
vhost
vhost_net
vhost_vsock
# Taps, for VM networking. stormvm hands the hypervisor a tap fd.
tun
macvtap
bridge
# Device assignment. Present on the node whether or not anything passes a
# device through, because discovering it is absent at the moment somebody
# wants a GPU is discovering it too late.
vfio_pci
vfio_iommu_type1
# The NFSv4.1 client and kernel TLS for shared ReadWriteMany claims (#519,
# nextnfs-operator#17): the CSI node plugin mounts with mount(2), and a mount
# asking for nfs4 would otherwise wait on the kernel's request_module, which
# this host root has no modprobe for.
nfs
nfsv4
tls
# The node's own boot stick (#589, stormbootx-stick): USB mass storage, so a
# stick is a disk at all, and vfat with its default codepage, so its ESP can
# be mounted (no modprobe here for the kernel to ask for them on mount). The
# charsets cover CONFIG_FAT_DEFAULT_IOCHARSET whichever it is; a built-in one
# counts as loaded.
usb_storage
uas
vfat
nls_cp437
nls_ascii
nls_iso8859_1
nls_utf8
MODULES

# Mount points and hostPath targets the node is expected to already have.
#
# /opt/cni/bin is where the cni-bin volume is mounted, and a mount target has
# to exist before anything can be mounted onto it. The rest are hostPaths that
# CNI plugins ask for by name: Cilium's apply-sysctl-overwrites reported
# "can't stat sysctl.d dir '/etc/sysctl.d/'" because nothing here created it.
mkdir -p "$MNT"/opt/cni/bin "$MNT"/etc/cni/net.d "$MNT"/etc/sysctl.d "$MNT"/run/cilium

# /var/run is /run, as it is on every Linux system.
#
# An earlier version of this line created both as real directories, which is
# the split the symlink exists to prevent: container images resolve
# /var/run/cilium through their own /var/run -> /run, the host resolved it to a
# second directory, and Cilium's agent then wrote its socket where the CNI
# plugin was not looking. The plugin reported
# "dial unix /var/run/cilium/cilium.sock: no such file or directory" while the
# agent was serving on a socket of exactly that name.
[ -e "$MNT/var/run" ] && rm -rf "$MNT/var/run"
ln -sfn ../run "$MNT/var/run"

# /lib/modules, where everything expects kernel modules to be.
#
# The modules golden holds `lib/modules/<kver>` and is mounted at
# `/usr/lib/kernel`, so on the node the real path is
# `/usr/lib/kernel/lib/modules`. Nothing else knows that: `modprobe` looks in
# /lib/modules/$(uname -r), and so does every container that inspects the
# running kernel — Cilium mounts /lib/modules read-only and failed to start
# without it, with an ENOENT that named no path.
#
# A symlink rather than a second mount: there is one copy of the modules and
# one place they live, and this is the conventional name for it. It is
# relative so it resolves the same from inside a chroot as outside, which
# matters because that is exactly how a container will follow it.
mkdir -p "$MNT/lib"
ln -sfn ../usr/lib/kernel/lib/modules "$MNT/lib/modules"
mkdir -p "$MNT"/etc/stormpump/boot.d
cp "$STORMPUMP_BIN" "$MNT/sbin/init"
# The kernel's module auto-loader.
#
# `request_module()` execs whatever /proc/sys/kernel/modprobe names —
# /sbin/modprobe by default — and there was no such binary here, so no module
# was ever loaded on demand. Everything had to be named in advance, and the
# failures that produced named neither modules nor what wanted one: "operation
# not supported" for a veth, "Protocol not supported" for nftables, "Extension
# CT revision 0 not supported" for xt_CT.
#
# stormpump answers to this name and loads the module itself, so anything that
# needs one gets it, whether or not anybody predicted it.
#
# Installed at both conventional paths because the kernel's is compiled in:
# CONFIG_MODPROBE_PATH is /usr/sbin/modprobe on Fedora and /sbin/modprobe
# elsewhere, and /proc/sys/kernel/modprobe on this node reads
# /usr/sbin/modprobe. A link at only one of them is a modprobe the kernel
# never calls, which is indistinguishable from having none.
mkdir -p "$MNT/usr/sbin"
ln -sf init "$MNT/sbin/modprobe"
ln -sf ../../sbin/init "$MNT/usr/sbin/modprobe"
if [ "$KARCH" != aarch64 ]; then
for lib in $(ldd "$STORMPUMP_BIN" | grep -o '/[^ ]*\.so[^ ]*'); do
    cp -L "$lib" "$MNT/lib64/" 2>/dev/null || true
done
cp -L /lib64/ld-linux-x86-64.so.2 "$MNT/lib64/" 2>/dev/null || true
fi

# busybox, for the handful of things PID 1's own root needs to be able to do
# without a container. Static, so it depends on nothing here.
mkdir -p "$MNT/usr/bin"
if [ "$KARCH" = aarch64 ]; then
    # Fedora's signed aarch64 busybox (static), fetched onto the build's drive
    # (#1489): this box's own is x86_64.
    _bbd="$BUILD/tmp/busybox-aarch64"; rm -rf "$_bbd"; mkdir -p "$_bbd/rpm" "$_bbd/root" "$_bbd/cache" "$_bbd/persist" "$_bbd/log"
    # fedora_repo_args is defined further down (it runs when reached), so the
    # same two signed repositories are named here.
    _fr="${FEDORA_RELEASE:-44}"; _key="/etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-$_fr-aarch64"
    [ -s "$_key" ] || { echo "   ERROR: no Fedora $_fr aarch64 key on this box ($_key, fedora-gpg-keys)" >&2; exit 1; }
    _BBREPO=(
        "--repofrompath=bb-fedora,https://download.fedoraproject.org/pub/fedora/linux/releases/$_fr/Everything/aarch64/os/"
        "--repofrompath=bb-updates,https://download.fedoraproject.org/pub/fedora/linux/updates/$_fr/Everything/aarch64/"
        --repo=bb-fedora --repo=bb-updates
        "--setopt=bb-fedora.metalink=https://mirrors.fedoraproject.org/metalink?repo=fedora-$_fr&arch=aarch64"
        "--setopt=bb-updates.metalink=https://mirrors.fedoraproject.org/metalink?repo=updates-released-f$_fr&arch=aarch64"
        --setopt=bb-fedora.gpgcheck=1 "--setopt=bb-fedora.gpgkey=file://$_key"
        --setopt=bb-updates.gpgcheck=1 "--setopt=bb-updates.gpgkey=file://$_key"
    )
    ( cd "$_bbd/rpm" && dnf -q --releasever="$_fr" --forcearch=aarch64 "${_BBREPO[@]}" \
          --setopt=cachedir="$_bbd/cache" --setopt=persistdir="$_bbd/persist" --setopt=logdir="$_bbd/log" --setopt=countme=0 \
          download --arch=aarch64 busybox ) > "$_bbd/dnf.out" 2>&1 \
        || { echo "   ERROR: cannot fetch Fedora's aarch64 busybox:"; tail -n 8 "$_bbd/dnf.out" | sed 's/^/     /'; exit 1; }
    # Its signature checked against Fedora's key, as the kernel's RPMs are.
    mkdir -p "$_bbd/keys"; rpmkeys --dbpath "$_bbd/keys" --import "$_key" \
        || { echo "   ERROR: cannot import $_key" >&2; exit 1; }
    rpmkeys --dbpath "$_bbd/keys" -K "$_bbd"/rpm/busybox-*.rpm | grep -v "digests signatures OK" | grep . \
        && { echo "   ERROR: Fedora's aarch64 busybox is not signed by $_key" >&2; exit 1; }
    ( cd "$_bbd/root" && rpm2cpio "$_bbd"/rpm/busybox-*.rpm | cpio -idm --quiet )
    _bb=$(ls "$_bbd"/root/usr/sbin/busybox "$_bbd"/root/usr/bin/busybox "$_bbd"/root/sbin/busybox 2>/dev/null | head -1 || true)
    [ -x "$_bb" ] || { echo "   ERROR: no busybox in $(ls "$_bbd"/rpm)" >&2; exit 1; }
    cp "$_bb" "$MNT/usr/bin/busybox"; chmod 755 "$MNT/usr/bin/busybox"
    echo "   busybox: $(basename "$_bbd"/rpm/busybox-*.rpm .rpm) (aarch64, signed)"
else
for cand in /usr/bin/busybox /bin/busybox /usr/sbin/busybox; do
    [ -x "$cand" ] && { cp "$cand" "$MNT/usr/bin/busybox"; chmod 755 "$MNT/usr/bin/busybox"; break; }
done
fi

# boot-ok (#130): once the engine is healthy and the apiserver answers (#584;
# it was 300 s of engine health, and three power cuts inside them left a node
# with nothing to boot), mark the boot pallet it booted from successful, so
# stormuefi's attempt counter (0.7.0 on) never runs an installed disk out of
# candidates. It runs in PID 1's own root, with busybox, because what it needs
# is the host's: /proc/cmdline, where stormuefi 0.8.0 names the pallet,
# /run/stormblock/engine/api_token and stormd's states in
# /run/stormpump/health.d. The script says what it does and why:
# deploy/node/boot-ok.sh. (stormcentral's stage key sees only this file, not
# deploy/node/, stormcentral#515: a change to the script is said here too.)
mkdir -p "$MNT/usr/libexec/stormcos"
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/boot-ok.sh" "$MNT/usr/libexec/stormcos/boot-ok"
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/kernel-optional.sh" "$MNT/usr/libexec/stormcos/kernel-optional"
# The node status panel on tty8, Alt-F8 (#229, stormpanel#1, stormpump#81's
# final layout). A host task, not a container: it draws on the GPU through
# /dev/dri (simpledrm on the X9 blades), logs to /dev/kmsg because its stderr
# is the VT, reads SMART through /dev/nvme* and /dev/sd*, and reads the node's
# own state (/proc, /sys incl. efivars, /etc/stormcos, /run/stormpump,
# /run/stormblock, /data/stormcert) and its loopback services (stormblock
# :9090, stormcluster :9102, cilium :9879, the apiserver :6443) — all of
# which PID 1's own root has. The binary comes from the stormpanel golden,
# mounted at /pallets/stormpanel. It switches VTs itself (VT_PROCESS);
# stormpump only gives it tty8 and restarts it if it exits.
cat > "$MNT/etc/stormpump/boot.d/50-stormpanel" << 'UNIT'
spec    stormpanel
  domain    task
  tty       tty8
  argv      /pallets/stormpanel/bin/stormpanel
start   stormpanel runs-from=/p/stormpanel
UNIT
# stormraid, the RaidSet controller, on every node (#293, stormraid#8): a host
# task from the stormraid golden (/pallets/stormraid). The script says what it
# runs and why: deploy/node/stormraid.sh. Needs stormraid >= v0.20.1.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/stormraid.sh" "$MNT/usr/libexec/stormcos/stormraid"
# The CNI dhcp IPAM daemon on every node (#913, network-operator#32): a host
# task running the cni-bin volume's /opt/cni/bin/dhcp, for NADs with
# `"ipam": {"type": "dhcp"}`. Host, not a container: the host's /run (the
# kubelet's plugins dial /run/cni/dhcp.sock there), its PIDs (a pod's netns is
# /proc/<pid>/ns/net) and root. What it runs and why: deploy/node/cni-dhcp.sh.
# No runs-from: it runs from the cni-bin data volume, not an image under /p.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/cni-dhcp.sh" "$MNT/usr/libexec/stormcos/cni-dhcp"
cat > "$MNT/etc/stormpump/boot.d/64-cni-dhcp" << 'UNIT'
spec    cni-dhcp
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/cni-dhcp
start   cni-dhcp
UNIT
# stormfw, the node host firewall (#877, stormcos#558): its boot window and
# controller, a host task from the stormfw image member (/pallets/stormfw).
# What it runs and why: deploy/node/stormfw.sh. Early (58), before the network
# backend, so the boot window covers the time before the CNI enforces.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/stormfw.sh" "$MNT/usr/libexec/stormcos/stormfw"
cat > "$MNT/etc/stormpump/boot.d/58-stormfw" << 'UNIT'
spec    stormfw
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/stormfw
start   stormfw runs-from=/p/stormfw
UNIT
# The unit is rooted in /p/stormfw, so this golden ships only with a stormfw
# image (the first: stormfw@d2a1318, usr/sbin/stormfw + opt/stormfw/bpf).
echo "@@SHIPS_WITH stormpump stormfw@>=golden-stormfw-33daf7d3340d"
# Which ssh keys the node lets in, published as a ConfigMap (#521); run in a
# fedora container (boot.d 20-fedora `ssh-keys`): deploy/node/ssh-keys-report.sh.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/ssh-keys-report.sh" "$MNT/usr/libexec/stormcos/ssh-keys-report"
# sshd's unit wrapper (#547): one sshd, PID 1's; waits while :22 is held.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/sshd-unit.sh" "$MNT/usr/libexec/stormcos/sshd-unit"
# The control plane's static pods (#559): each boot.d task (30-kube) places
# its pod's manifest, from that golden, in the kubelet's manifest dir.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/static-pod.sh" "$MNT/usr/libexec/stormcos/static-pod"
# The cluster manifests in this root (#1665, #1659 option A): stormcos's own,
# so they move with stormcos and not with the apiserver golden, which
# rustkube#403 builds without them. Laid as for the apiserver golden, with
# network/ inside manifests.d, since the apiserver's container gets this one
# directory over its /etc/kubernetes/manifests.d (kube-apiserver.yaml), from
# golden-stormpump-ca2ea2f50108 on.
lay_cluster_manifests stormpump "$MNT/usr/share/stormcos/kubernetes/manifests.d" \
    "$MNT/usr/share/stormcos/kubernetes/manifests.d/network" /etc/kubernetes/manifests.d/network || exit 1
# The apiserver applies these now (its static pod mounts them), so this root
# ships with what they need, as the apiserver golden did for its own copy:
# the snapshot controller image, an engine over https (forge-trust), coredns'
# probes, the console's https route, the registry's EndpointSlice and
# cadvisor's TLS route (#357, #374, #377, #200, #1557, #143).
echo "@@SHIPS_WITH stormpump snapshot-controller@>=fstemplate-img-d1ab1b095eb8-root-raw stormblock@>=golden-stormblock-9e36b0662d66 coredns@>=golden-coredns-fce7aecdebe1 stormconsole@>=golden-stormconsole-6a826c80c4c0 registry@>=golden-registry-374dc3b30b16 cadvisor@>=golden-cadvisor-eeeac97e921e"
# fastetcd's static pod in this root (#1659, option A: stormcos's content is
# the stormpump root's, and fastetcd's golden, built by its own repo since
# fastetcd#257, no longer carries it). From the fastetcd golden the platform
# mounts read-only at $STAGE_IN/fastetcd: its stormd config gives the program
# and flags, deploy/static-pods/etcd.yaml the rest, as the fastetcd section
# below did into its own golden. The placer takes this copy first. Without the
# input (a stage before stormcentral mounts it) nothing is written, and the
# placer takes the fastetcd golden's own copy as before.
if [ -n "${STAGE_IN:-}" ] && [ -f "$STAGE_IN/fastetcd/etc/stormd/config.toml" ]; then
    python3 "$(cd "$(dirname "$0")" && pwd)/static-pods/gen-static-pod.py" "$STAGE_IN/fastetcd" fastetcd \
        "$(cd "$(dirname "$0")" && pwd)/static-pods/etcd.yaml" "$MNT/etc/kubernetes/static" || exit 1
    echo "   stormpump: fastetcd's static pod from \$STAGE_IN/fastetcd into this root (#1659)"
else
    echo "   stormpump: no \$STAGE_IN/fastetcd: fastetcd's static pod stays its golden's (#1659)"
fi
# And so it ships with goldens that carry the manifests: stormcentral reads
# this line from the build log and compose refuses a release that splits them
# (stormcentral#668). The first goldens with them: stormcos@d89245f. And with
# a passt golden, whose /p/passt this golden's mount list requires (#565),
# and a stormbootx-stick one (/p/stormbootx-stick, #589), and the
# snapshot-controller image its mount list carries (#357).
# rustkube-node: clones what /etc/stormblock/carried lists with nothing mounted (cfb9471, #826).
# registry >= 8ba6d9542049: 10-registry serves :5100 over TLS, and that registry
# starts before its pair exists (#355, stormblock-registry#253, v0.91.1).
echo "@@SHIPS_WITH stormpump rustkube-node@>=golden-rustkube-node-53fe7e4a535e snapshot-controller@>=fstemplate-img-d1ab1b095eb8-root-raw fastetcd@>=golden-fastetcd-1b0d074fdf66 rustkube-apiserver@>=golden-rustkube-apiserver-1b0d074fdf66 rustkube-controller-manager@>=golden-rustkube-controller-manager-1b0d074fdf66 rustkube-scheduler@>=golden-rustkube-scheduler-1b0d074fdf66 rustkube-node@>=golden-rustkube-node-1b0d074fdf66 passt@>=golden-passt-9e2de31d398a stormbootx-stick@>=golden-stormbootx-stick-6c4b7eb7a196 stormblock@>=golden-stormblock-9e36b0662d66 registry@>=golden-registry-8ba6d9542049 stormvm@>=golden-stormvm-0c64dda8e77b stormlb@>=golden-stormlb-2d03e5032e58 sectionsystems@>=golden-sectionsystems-0fdad5fc3dd1"
# The node keeps its stormbootx boot stick current (#589, owner 2026-10-14):
# a host task from the stormbootx-stick image member, once the network is up
# and then daily. deploy/node/stormbootx-stick.sh says what it does and why;
# the tool and its rules are stormbootx's (stormbootx#151).
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/stormbootx-stick.sh" "$MNT/usr/libexec/stormcos/stormbootx-stick"
cat > "$MNT/etc/stormpump/boot.d/65-stormbootx-stick" << 'UNIT'
spec    stormbootx-stick
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/stormbootx-stick
start   stormbootx-stick runs-from=/p/stormbootx-stick
UNIT
cat > "$MNT/etc/stormpump/boot.d/60-stormraid" << 'UNIT'
spec    stormraid
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/stormraid
start   stormraid runs-from=/p/stormraid
UNIT

# stormport (#960, stormpump#236, #959): each host port's NetworkPort object and
# its metrics. Built with stormpump (the workspace's `cargo build` above), so it
# ships in this golden, paired with the PID 1 that writes ports.json and reads
# ports.d. PID 1 stays every port's one writer (#958): stormport only hands a
# NetworkPort's spec to /run/stormpump/ports.d/<ifname> and reports status.
# A root of its own here, /usr/lib/stormport: the binary, the libraries it
# links (from this build box, as for /sbin/init) and the directories its binds
# land on, so its container sees only what it is given.
STORMPORT_BIN="$(dirname "$STORMPUMP_BIN")/stormport"
[ -x "$STORMPORT_BIN" ] || { echo "stormport: not built at $STORMPORT_BIN (stormpump >= #236 needed)" >&2; exit 1; }
SPR="$MNT/usr/lib/stormport"
mkdir -p "$SPR/usr/bin" "$SPR/lib64" "$SPR/proc" "$SPR/sys" "$SPR/dev" "$SPR/tmp" \
    "$SPR/run/stormpump" "$SPR/data/stormcert" "$SPR/etc" "$SPR/var/log/stormd"
install -m 755 "$STORMPORT_BIN" "$SPR/usr/bin/stormport"
if [ "$KARCH" != aarch64 ]; then   # aarch64's is static (#1489)
for lib in $(ldd "$STORMPORT_BIN" | grep -o '/[^ ]*\.so[^ ]*'); do
    cp -L "$lib" "$SPR/lib64/" 2>/dev/null || true
done
cp -L /lib64/ld-linux-x86-64.so.2 "$SPR/lib64/" 2>/dev/null || true
fi
cat > "$MNT/etc/stormpump/boot.d/62-stormport" << 'UNIT'
# stormport (#960, stormpump#236): one NetworkPort per host port, its spec
# handed to PID 1, its status and the ports' metrics. Its own volume names:
# this file must not lean on another's block.
volume  stport      /usr/lib/stormport
volume  stportrun   /run/stormpump
volume  stportd     /run/stormpump/ports.d
volume  stportcert  /data/stormcert
spec    stormport
  domain    container
  root      stport
  # Host networking: the apiserver on 127.0.0.1:6443 and its own :9112.
  profile   host
  # The node's name is the kernel's hostname (PID 1 set it).
  share     uts
  # PID 1's ports.json, read-only, and first: binds go on in the order written,
  # so ports.d is bound read-write over it. Binding ports.d is the permission
  # to set ports; requests/ (reboot, restart) stays read-only.
  mount     stportrun /run/stormpump ro
  mount     stportd /run/stormpump/ports.d
  # The node CA and its token (kube-system/stormport, 99-stormport.yaml),
  # minted by the apiserver golden. The token is re-read on every call, and
  # until the apiserver answers stormport serves metrics only.
  mount     stportcert /data/stormcert ro
  logs      combined
  # Metrics on loopback: the node's ironprom scrapes 127.0.0.1:9112 (#64), and
  # no plaintext anonymous listener on the node's address (#81).
  argv      /usr/bin/stormport --apiserver https://127.0.0.1:6443 --ca /data/stormcert/ca.crt --token-file /data/stormcert/stormport.token --listen 127.0.0.1:9112
start   stormport
UNIT

cat > "$MNT/etc/stormpump/boot.d/66-kernel-optional" << 'UNIT'
# Ask the engine for the optional kernel images the node manifest names (#571,
# stormblock#383). PID 1 mounts them once the engine holds them (stormpump#145).
spec    kernel-optional
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/kernel-optional
start   kernel-optional
UNIT
cat > "$MNT/etc/stormpump/boot.d/90-boot-ok" << 'UNIT'
# Mark the booted pallet successful once the node is healthy (#130). Last,
# because it waits on the node rather than anything waiting on it. It sleeps
# once done: stormpump restarts anything that exits.
spec    boot-ok
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/boot-ok
start   boot-ok
UNIT

# The boot manifest. Read in lexical order, so the numbers are the order:
# storage first, because the registry clones from it; then the registry,
# because it is what everything later comes through; then somewhere to get in.
#
# Each volume is a directory the initramfs already mounted — see image.toml's
# [mounts] list, written into this golden as /etc/stormblock/mounts (#259). A path that is
# not mounted is an empty directory, and the container that chroots into it
# fails to start and is reported, rather than silently running against nothing.
# The clock (#213): deploy/node/timesync.sh, with this release's build time as
# the floor below which the clock is certainly wrong. SOURCE_DATE_EPOCH is the
# commit time a stage build is given; otherwise this checkout's commit time.
TIMESYNC_FLOOR="${SOURCE_DATE_EPOCH:-$(git -C "$(cd "$(dirname "$0")" && pwd)/.." log -1 --format=%ct 2>/dev/null || date +%s)}"
sed "s/@BUILD_FLOOR@/$TIMESYNC_FLOOR/" "$(cd "$(dirname "$0")" && pwd)/node/timesync.sh" > "$MNT/usr/libexec/stormcos/timesync"
chmod 755 "$MNT/usr/libexec/stormcos/timesync"
# The mount list, in the root volume, not on the kernel command line (#259,
# stormblock#262): /init reads /etc/stormblock/mounts from the root volume, and
# the command line carries no rd.stormblock.mount= since phase 2 (compose
# refuses an initramfs older than stormblock ef4c376, stormcentral#496).
#
# Made from image.toml's [mounts] list, so there is one list, and this golden
# must be restaged when it changes (its key includes the list). One stormpump
# serves every edition, so a volume only some editions compose (an `edition`
# key in the spec: cilium's, flowsdn's), or one [mounts] optional names (carried,
# not started, #140), is `?vol:path`, optional: mounted when
# the release has it, left out otherwise (stormblock#288). That is what compose
# does to the command line per edition today. The release manifest's volume,
# which compose appends to the command line, is listed here too.
mkdir -p "$MNT/etc/stormblock"
python3 - "$(cd "$(dirname "$0")" && pwd)/image.toml" > "$MNT/etc/stormblock/mounts" << 'PY' || exit 1
import re, sys, tomllib
path = sys.argv[1]
spec = tomllib.load(open(path, "rb"))
# image.toml's [mounts] list (#259 phase 2); the command line carries none.
pairs = spec["mounts"]["list"]
if re.search(r"rd\.stormblock\.mount=", open(path).read()):
    sys.exit("image.toml: rd.stormblock.mount= is back on the command line; the list is [mounts] (#259)")
goldens = [g for s in ("slab", "data_slab") for g in spec.get(s, {}).get("golden", [])]
editioned = {g["name"] for g in goldens if "edition" in g}
# Volumes a release may not carry yet (#968: control-data, new): `?`, so a
# release without one boots, and the unit that binds it says `optional`.
editioned |= set(spec["mounts"].get("optional", []))
# Carried, not mounted (#826): never in this list, or /init would mount them.
both = {p.split(":", 1)[0] for p in pairs} & {p.split(":", 1)[0] for p in spec["mounts"].get("carried", [])}
if both:
    sys.exit(f"image.toml [mounts]: {sorted(both)} in both list and carried")
print("# The volumes /init exports and mounts, one <vol>:<path> per line; ?vol is")
print("# optional (#259). Generated by build-goldens.sh from deploy/image.toml [mounts].")
for pair in pairs:
    name = pair.split(":", 1)[0]
    print(("?" if name in editioned else "") + pair)
if not any(p.startswith("release:") for p in pairs):
    print("release:/etc/stormcos/release")
PY
# What the kubelet may clone with nothing mounted (#826, rustkube-node#294). Beside
# mounts, in its grammar, and /init reads only mounts.
python3 - "$(cd "$(dirname "$0")" && pwd)/image.toml" > "$MNT/etc/stormblock/carried" << 'PY' || exit 1
import sys, tomllib
spec = tomllib.load(open(sys.argv[1], "rb"))
print("# Carried, not mounted at boot: <vol>:<path> (#826). Generated from deploy/image.toml.")
for pair in spec["mounts"].get("carried", []):
    print(pair)
PY
echo "   /etc/stormblock/mounts: $(grep -vc '^#' "$MNT/etc/stormblock/mounts") volumes, $(grep -c '^?' "$MNT/etc/stormblock/mounts") optional"

# The root is mounted read-only (#470, owner 10-09): a clone that is never
# written equals its sealed golden, which is what lets a running node be
# verified against its supply chain (#447, #45). So nothing is made on it at
# boot. Every mount point /init mounts over is here already (it runs `mkdir -p`
# first, which on a read-only root succeeds only for a directory that exists),
# and the two files the boot writes about this machine live in /run:
# /init writes the hostname and the resolver it learned by DHCP, and PID 1
# writes the resolver from /proc/net/pnp when there is none. Absolute links, so
# they resolve to the same /run inside the initramfs (whose /run becomes the
# root's) and after switch_root; a container bound the host's resolv.conf gets
# the file the link names.
# Every entry's mount point, optional ones too (#470). The root is mounted
# read-only, so /init cannot make a mount point it lacks: a missing one means
# that volume is not mounted at all. An empty optional /p/cilium on a flowsdn
# node is harmless now: the apiserver's network links resolve through a
# directory *inside* the network's golden (/pallets/cilium/usr/..., not
# /pallets/cilium/..), so an empty mount point resolves nothing (#500's cause).
grep -v '^#' "$MNT/etc/stormblock/mounts" | sed 's/^?//; s/^[^:]*://' | while read -r mp; do
    mkdir -p "$MNT$mp" || exit 1
done || exit 1
# **Pair with an initramfs from stormblock >= 9765d1e** (stormblock#380): it
# writes /run/resolv.conf and /run/hostname directly and mounts the root ro.
# An older /init copied its resolver with busybox cp, which does not write
# through a dangling link (the stage check found it), so this golden with an
# older initramfs boots with no resolver; and #380's initramfs with an older
# stormpump leaves /etc/resolv.conf unwritable on a ro root. Ship them together.
ln -sfn /run/resolv.conf "$MNT/etc/resolv.conf"
ln -sfn /run/hostname "$MNT/etc/hostname"

cat > "$MNT/etc/stormpump/boot.d/00-timesync" << 'UNIT'
# The clock, as a service rather than a step in the boot.
#
# The X9 blades have no RTC battery, so the clock is wrong after every power
# cut (#213). This keeps it: a build-date floor if the clock is clearly
# wrong, busybox ntpd from the DHCP-offered servers (/run/ntp-servers) then
# fixed ones, and the hardware clock written back on every step and every 11
# minutes, so the next boot starts close. The early step, before anything
# checks a certificate, belongs to the initramfs: nothing waits on this unit,
# because a boot that waits on a time server is behind the least important
# thing on it (that wait was once 50 s of a 74 s boot).
spec    timesync
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/timesync
start   timesync
UNIT

cat > "$MNT/etc/stormpump/boot.d/00-stormblock" << 'UNIT'
# The storage every later clone comes from. First, because everything else
# clones through it.
#
# It **adopts** the devices rather than creating any. The engine the initramfs
# started owns the slab and exports every clone on this node — including this
# container's own root — and it can never be restarted, because switch_root
# deleted the filesystem its binary came from. So it hands over: this engine
# asks it to stand down, takes the devices on with the kernel's user recovery,
# and from then on the node's storage is served by something that lives in a
# golden and can be restarted, upgraded and supervised.
#
# The volumes are named in ublk device order, matching what the initramfs
# exported: ublkb0 is root, then the containers in command-line order.
volume  sb      /pallets/stormblock
volume  sbdata  /data/stormblock
# The host's device nodes. This container manages the node's disks — it opens
# the node's disk and takes over the ublk devices — and a container's own /dev holds
# none of that. It is the one container that gets them, because it is the one
# whose job is the hardware.
volume  hostdev /dev
# The handover record: which slabs the initramfs opened and which volume is
# behind each ublk device it created. Written by the engine being taken over,
# in /run because it is true for this boot only, and bound in here because a
# container's /run is its own — the record is on the host's.
volume  sbrun   /run/stormblock
volume  sbcert  /data/stormcert
volume  sbreg   /data/registry
spec    stormblock
  domain    container
  root      sb
  profile   host
  mount     sbdata /data
  mount     hostdev /dev
  mount     sbrun /run/stormblock
  # The host's pid view, because a handover is a conversation with the
  # incumbent. This engine takes over the ublk devices the initramfs was
  # serving, and the kernel names that server by a host pid. From inside a pid
  # namespace that number is a different process or none at all: the signal
  # goes nowhere, /proc says the server is already gone, and the engine reports
  # a clean stand-down while the old server is still serving — after which the
  # devices never quiesce and nothing can be adopted.
  share     pid
  # Its own file, not the console.
  #
  # This engine logs continuously — every reconcile cycle, every NVMe-oF
  # connection, every ephemeral volume collected — and the console is a serial
  # line at 115200 baud, about 11 KB/s. Putting that stream on it saturates the
  # terminal's output queue, and then *every* write to the console blocks,
  # including the shell's prompt. The symptom was a shell that accepted a line
  # and never came back: not stopped, not wedged, just queued behind the
  # engine, forever.
  #
  # It was moved here to survive a wedged node with unreadable files. The
  # answer to that is the console being usable at all — plus the supervisor
  # quoting the tail of this file when the engine exits, and `must-gather`,
  # which collects it.
  logs      combined
  # No slab and no volume list. The engine being taken over wrote down which
  # slabs it opened and which volume is behind each device it created, and
  # adopt-ublk reads that. Repeating the list here would mean keeping it in
  # step with rd.stormblock.mount= by hand, and a list short by one abandons
  # those devices mounted with no server behind them — including this
  # container's own root, which is then unrecoverable. The node's volumes are
  # named in exactly one place: /etc/stormblock/mounts, from image.toml's
  # [mounts] (#259).
  # The API on the node's address, not loopback. A storage engine nothing off
  # the node can reach cannot be asked what is wrong with it, which is the
  # moment someone most wants to ask — and the node's own shell is not a
  # substitute, since a wedged node is exactly when the shell is unreachable
  # too.
  # The engine's working directory is tmpfs, and its durable copy is a volume
  # it never serves.
  #
  # It used to write straight to /data/engine, where /data is the
  # stormblock-data volume this very process exports over ublk. Every volume
  # create or delete ends in a synchronous write to that directory, made while
  # the volume-manager lock is held — so the engine wrote, under its own lock,
  # to storage only it could provide. The node wedged four seconds into every
  # boot: one lock held forever, every container's disk I/O queued behind it,
  # and every server on the node accepting connections it would never answer.
  #
  # /run/stormblock is the host's tmpfs, bound in: fast, unable to block, and
  # with nothing underneath it that the engine has to serve. The engine mirrors
  # it to the `stormblock-state` volume — opened by name, never exported, never
  # mounted, read and written in-process by the ext4 library, the same way a
  # golden is built. So the files survive a reboot without the write path ever
  # leaving this process.
  #
  # Destructive verbs in audit mode, not enforced, for now (#250, #296). Since
  # stormblock 82a90ac (stormblock#274) a slab format, an array change or forge
  # on/off needs the engine's admin token or a storage-admin bearer, and
  # enforcing is the default. The node's own storage services still call them
  # with the node token: stormcluster (forge on/off, stormcluster#27),
  # stormstorage (arrays, stormstorage#47) and stormdrive (slab format, drive
  # close, stormdrive#46). Under enforce, every such call would be refused on
  # the first release that carries that stormblock. In audit mode the node token
  # still gets through, and each such call is written to the engine's
  # audit.log as `allowed-audit-only`. That log is the list of callers left to
  # move. This line goes once they have moved and #296 has given them the
  # admin token or a storage-admin identity. An older stormblock ignores it.
  env       STORMBLOCK_ADMIN_GATE=audit
  # The engine reviews Kubernetes bearers on destructive verbs (#296,
  # stormblock#274): the node's apiserver, its CA, and the engine's own token
  # (kube-system/stormblock, 88-storage-identities.yaml), all from tier-0,
  # read-only. Read at each review, so a token minted after start is used.
  mount     sbcert /etc/stormcert ro
  env       STORMBLOCK_KUBE_API=https://127.0.0.1:6443
  env       STORMBLOCK_KUBE_CA=/etc/stormcert/ca.crt
  env       STORMBLOCK_KUBE_TOKEN_FILE=/etc/stormcert/stormblock.token
  # Boot overrides (#493, stormblock#354, stormipmi#70): a node serving boot
  # claims as forge asks stormipmi what to do with each machine (hold, install
  # a release, local, recovery) and reports how it went. Every SNO starts
  # stormipmi (#269), so it is this node's, on loopback. stormipmi's writes are
  # open while its api.tokenFile is unset, so no token file yet; when it gets
  # one, STORMBLOCK_BOOT_OVERRIDE_TOKEN_FILE names the same file. An override
  # stormipmi cannot answer never holds a boot (the engine logs it and goes on).
  env       STORMBLOCK_BOOT_OVERRIDE_URL=http://127.0.0.1:9097
  # The node registry's data, read-only (#373, stormblock-registry#61 option A,
  # #95): since vmimages asks the registry to hold media, the registry fetches
  # a file into its own blob store and asks the engine to import it by path.
  # The registry tells the engine where that is (SBREGISTRY_ENGINE_BLOB_DIR in
  # 10-registry). Its own name for the volume: 10-registry is parsed later.
  mount     sbreg /srv/registry ro
  # API health (#458, stormpump#127): a real read under the volume manager's
  # lock, the one held through a six-minute build on 10-08 (stormblock#358).
  # PID 1 probes it (http only), says each change once and keeps it in
  # system-data. Never restarted: that takes every volume with it.
  # Over https against the node CA (#374, stormpump#200): the engine serves
  # TLS once stormcert's pair exists (stormblock#483) and plain too while
  # tls_mode is optional. PID 1's engine keeper follows this line's scheme and
  # CA. Before the pair exists on a first boot the probe says `down` (tls:) for
  # a moment; nothing waits on it.
  api       volumes https://127.0.0.1:9090/api/v1/volumes?limit=1 200 10 token=/run/stormblock/engine/api_token ca=/data/stormcert/ca.crt
  argv      /usr/bin/stormblock adopt-ublk --api 0.0.0.0:9090 --data-dir /run/stormblock/engine
# The first tier (#810, stormpump#212): every other start line waits until the
# engine's hand-over says `serving`, so nothing opens a volume it has not
# adopted yet (120 s at most, then a WARN and on).
start   stormblock first=/run/stormblock/handover-state.json
UNIT

# The node registry's auth file (#355): made once, before the registry, so
# its auth is on from the first boot. What it writes and why:
# deploy/node/registry-auth.sh.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/registry-auth.sh" "$MNT/usr/libexec/stormcos/registry-auth"
cat > "$MNT/etc/stormpump/boot.d/05-registry-auth" << 'UNIT'
spec    registry-auth
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/registry-auth
start   registry-auth
UNIT

# The other pod network's objects off a node whose flavour changed under kept
# data (#1652): deploy/node/flavour-cleanup.sh, on the fedora root (curl, as
# ssh-keys-report), once the apiserver answers, on masters (a worker applies no
# manifests). The script and its list are this golden's, bound at /mnt as
# 20-fedora's are; the flavour is which network image is mounted; the Cilium
# objects are the paths of the manifests the apiserver links only in the
# cilium flavour, listed here so the node needs no YAML parser. Idempotent, so
# every boot runs it.
# Containers, not tasks (#1662): stormpump binds `mount` lines only into a
# container; a task chroots into the root with none of them, so 14.08's
# `/bin/bash /mnt/flavour-cleanup` found an empty /mnt and failed on every
# node. And the script sleeps once done, as boot-ok does: stormpump restarts
# anything that exits, an exit 0 included.
install -m 755 "$(cd "$(dirname "$0")" && pwd)/node/flavour-cleanup.sh" "$MNT/usr/libexec/stormcos/flavour-cleanup"
python3 "$(cd "$(dirname "$0")" && pwd)/node/flavour-cleanup-list.py" "$(cd "$(dirname "$0")" && pwd)/manifests" \
    > "$MNT/usr/libexec/stormcos/flavour-cleanup.cilium" || exit 1
cat > "$MNT/etc/stormpump/boot.d/45-flavour-cleanup" << 'UNIT'
# A flavour change under kept data (#1652): delete the other network's objects.
# /media and /srv are directories every Fedora root has; the two network images
# are optional, since a node mounts only its flavour's.
volume  flccil  /pallets/cilium
volume  flcfsd  /pallets/flowsdn
spec    flavour-cleanup
  domain    container
  root      fed
  profile   host
  mount     sclibexec /mnt ro
  mount     stormcertdata /data/stormcert ro
  mount     flccil /media ro optional
  mount     flcfsd /srv ro optional
  argv      /bin/bash /mnt/flavour-cleanup
start   flavour-cleanup after=rustkube-apiserver roles=sno,master
# And, on an SNO alone, the Node objects of this machine's earlier installs
# under other hostnames (#1652, server8: overlapping pod CIDRs). Its own
# hostname (`share uts`) is the Node it keeps; on an SNO every other is such a
# leftover. Not on a cluster's master, whose other Nodes are its members.
spec    stale-nodes
  domain    container
  root      fed
  profile   host
  share     uts
  mount     sclibexec /mnt ro
  mount     stormcertdata /data/stormcert ro
  argv      /bin/bash /mnt/flavour-cleanup nodes
start   stale-nodes after=rustkube-apiserver roles=sno
UNIT

cat > "$MNT/etc/stormpump/boot.d/10-registry" << 'UNIT'
# The digest of everything on the node, and what mints clones from it. After
# storage, because that is what it clones through.
#
# It clones *through the engine next door*. The default is the address of a
# RouterOS node, which on this node is a machine that does not exist — and the
# failure it produces is "Network unreachable" against a service one process
# away. `profile host` means both containers share the host's network, so
# loopback reaches it.
volume  reg     /pallets/registry
volume  regdata /data/registry
volume  regauth /state/config/registry
# The cluster's other registries (#842, stormblock-registry#159): stormcluster
# writes cluster-peers.json here on form, join and release (stormcluster#28),
# the same file on every member; none on an SNO. The directory, not the file:
# it is replaced by rename.
volume  regcluster /state/cluster/registry
spec    registry
  domain    container
  root      reg
  profile   host
  mount     regdata /data
  # The engine over https, verified against the node CA and nothing else
  # (#374, stormblock-registry#149, registry >= v0.55.0). Tier-0 read-only for
  # that file; the CA is re-read when it changes.
  env       SBREGISTRY_STORMBLOCK_URL=https://127.0.0.1:9090
  mount     stormcertdata /etc/stormcert ro
  env       SBREGISTRY_STORMBLOCK_CA_FILE=/etc/stormcert/ca.crt
  # The Image controller (#1043, stormblock-registry#187): the node's own
  # apiserver, as kube-system/registry (95-registry.yaml), whose token the
  # apiserver golden mints into tier-0 (bound above, read-only). The registry
  # reads it at every request, so a token minted after it starts is used; until
  # then its Image calls fail and say so. The CA is the node CA, named rather
  # than left to default. An older registry ignores all three.
  env       SBREGISTRY_APISERVER=https://127.0.0.1:6443
  env       SBREGISTRY_APISERVER_TOKEN_FILE=/etc/stormcert/registry.token
  # The engine's admin verbs on this same identity (#905): seals, deletes, a
  # namespace move, images/build, the pallet verbs, reviewed against
  # stormcos:registry-engine (95-registry.yaml). Read at each use, sent only on
  # those verbs, so #368 can drop the engine's audit gate.
  env       SBREGISTRY_STORMBLOCK_ADMIN_TOKEN_FILE=/etc/stormcert/registry.token
  env       SBREGISTRY_APISERVER_CA_FILE=/etc/stormcert/ca.crt
  # Its name in an Image's status.nodes is the Node's: the kernel's hostname,
  # which PID 1 set (as stormport). Without this it sees its own UTS
  # namespace's.
  share     uts
  # Where the engine sees this registry's blobs (#373): regdata is the
  # engine's /srv/registry (read-only), and the registry's data dir is
  # /data/sbregistry in its own /data, so its blobs are there under
  # sbregistry/registry/blobs (stormblock-registry v0.39.1).
  env       SBREGISTRY_ENGINE_BLOB_DIR=/srv/registry/sbregistry/registry/blobs
  # The engine's token (#104). Since stormblock 19 the engine refuses every
  # call without one, and it mints its own at boot into its data directory,
  # /run/stormblock/engine/api_token, on the host's tmpfs. The parent is
  # bound rather than engine/ itself, because the parent exists from the
  # initramfs on (handover.json), while engine/ exists only once the engine
  # has started. A bind of the parent sees it appear. Read-only: a consumer
  # reads the token, and nothing here writes the engine's state.
  mount     sbrun /run/stormblock ro
  env       SBREGISTRY_STORMBLOCK_TOKEN_PATH=/run/stormblock/engine/api_token
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  # install-config's pull secret for upstream pulls (#256, stormblock-registry#67):
  # PID 1 writes it as /state/config/registry/pull-secret.json, alone in a
  # directory it makes every boot (stormpump#98), so this binds that directory
  # and nothing else of /state/config (the apiserver's admin token is there).
  # sbregistry reads the file at every pull; absent, pulls are anonymous.
  # At /etc/registry: an empty directory every registry golden already has, so
  # no golden needs a new mount point and this stormpump pairs with any.
  mount     regauth /etc/registry ro
  # Read at every use; a change is acted on within 5 s. The registry skips its
  # own entry by its name, the host's (`share uts` above), which is what
  # stormcluster lists, so SBREGISTRY_LOCAL_HOSTS needs nothing.
  mount     regcluster /etc/cluster ro optional
  env       SBREGISTRY_CLUSTER_PEERS_FILE=/etc/cluster/cluster-peers.json
  env       SBREGISTRY_UPSTREAM_AUTH_FILE=/etc/registry/pull-secret.json
  # The forge peer (#271): stormupdate's pre-pull and stormcentral's test
  # images ask `from: forge`. sbregistry (v0.54.0) finds the forge by itself,
  # through the two binds above: install-config's forge.url, which PID 1 writes
  # to /state/config/registry/forge-url (stormpump#146), seen here as
  # /etc/registry/forge-url (stormblock-registry#148); else the forge the node
  # booted from, /run/stormblock/forge/url (stormblock-registry#145). So no
  # replication.json, and no SBREGISTRY_FORGE here: setting it would override both.
  # The size ladder the image actually cuts.
  #
  # sbregistry defaults to 1M,64M,256M,1G,5G,10G and reports every size it
  # cannot find as a build defect — so a node came up saying "6 of 6 PVC
  # size(s) have no sealed template" when the image had cut five of them and
  # deliberately not the two large ones: 5G and 10G do not fit an 8 GiB data
  # slab, and the classes that big belong on a node whose data drive is sized
  # for them.
  #
  # Stated here rather than by widening the image, because the mismatch was
  # never a missing template. It was two components with different opinions
  # about what the ladder is, and only one of them was saying so.
  env       SBREGISTRY_PVC_SIZES=1M,16M,64M,256M,1G
  # :5100 over TLS with auth on (#355, stormblock-registry#55). The pair is
  # stormcert's, in tier-0 (bound read-only at /etc/stormcert above), and is
  # re-read when it changes; the registry starts before it is minted and
  # serves it once it appears (stormblock-registry#253). Client certificates
  # chain to the node CA, which is the cluster CA on a joined member: the
  # cluster's other registries pull with their kubelet pair, which the
  # registry's built-in rule lets pull (system:node:* in system:nodes,
  # stormcluster#127). The auth file is 05-registry-auth's: nothing anonymous
  # but health, the engine token as admin (the kubelet, PID 1), stormcentral's
  # account from install-config (stormpump#253), cluster users by TokenReview.
  env       SBREGISTRY_TLS_CERT=/etc/stormcert/registry.crt
  env       SBREGISTRY_TLS_KEY=/etc/stormcert/registry.key
  env       SBREGISTRY_TLS_CLIENT_CA=/etc/stormcert/ca.crt
  # image.openshift.io through the apiserver's aggregator (#1557,
  # stormblock-registry#235, registry >= 0.78.0): X-Remote-User/-Group are
  # believed only from a client certificate that verifies against the CA above
  # (the node CA signed the apiserver's front-proxy pair) and has this CN, and
  # the user is then asked of the apiserver by SubjectAccessReview. Its image
  # references name the registry's default public host, <node name>:5100.
  env       SBREGISTRY_REQUESTHEADER_ALLOWED_NAMES=front-proxy-client
  # The Service the aggregator dials (#1557, 96-registry-openshift-images.yaml):
  # the registry keeps its own EndpointSlice storm-registry/registry-<node>, its
  # Node's InternalIP on 5100, ready while its pair is loaded (v0.92.0,
  # stormblock-registry#255). An older registry ignores it.
  env       SBREGISTRY_PUBLISH_SERVICE=storm-registry/registry
  # API health (#458, stormpump#127): a catalog read, through the registry's
  # state rather than /readyz. PID 1 probes it over https against the node CA
  # (#355), with the engine's token, which the registry takes as admin. Nothing
  # is done about a stall but say it and keep it.
  api       catalog https://127.0.0.1:5100/v2/_catalog?n=1 200 10 token=/run/stormblock/engine/api_token ca=/data/stormcert/ca.crt
  argv      /usr/bin/registry
start   registry
UNIT

cat > "$MNT/etc/stormpump/boot.d/15-stormcert" << 'UNIT'
# Tier-0, shared by the process that mints and the processes that verify.
#
# The apiserver reads its serving pair from here; the node agent reads the
# trust anchor, so every pod's ca.crt is the CA this node actually signs with.
# One directory, so the two can never disagree about what the CA is.
#
# Its own unit, ahead of every one that mounts it. The steps of all units are
# one list in lexical order, so a volume must be declared before the first
# spec that names it — and the first is now the login container (20-fedora),
# which reads the CA and the node-admin token for `sc` (stormcos#60). Declared
# there instead, disabling the login container would take the apiserver's
# certificates with it.
volume  stormcertdata /data/stormcert
# Tier-0's escrow (#1726, stormcert#205): its own data-half volume, mounted by
# the stormcert container alone. No other unit binds it, and no reset path
# names it (stage-build.sh): the erase word lays `stormcert-data` only.
volume  stormcertesc /data/stormcert-escrow
# Each container's stormd writes its API health here (stormd#52) and PID 1
# merges them into /run/stormpump/health.json (#458, stormpump#127). PID 1
# makes the directory before any unit starts.
volume  sphealth /run/stormpump/health.d
# The node's own declaration and what the install-config applied (#82, #256):
# stormpump writes /state/config/ssh/authorized_keys, token-auth.csv and
# pull-secret.json there on a first boot (stormpump#78). /state itself, not
# /state/config: /state is the stormcos-state mount and always exists, while
# a subdirectory that an install never wrote would be a missing source and
# stop the container that mounts it.
volume  nodestate /state
# The release's one stormd (#822 phase 2, #1551, docs/STORMD-SHARED.md): the
# stormd member, mounted at /pallets/stormd. Every stormd-based container binds
# it read-only at /.stormd, its image's empty mount point (phase 1). Nothing
# reads it until phase 3 makes /stormd a link into it. The bind is optional: a
# release whose base has no stormd member has no /pallets/stormd, and a missing
# source would otherwise stop every service.
volume  stormdbin /pallets/stormd
UNIT

cat > "$MNT/etc/stormpump/boot.d/20-fedora" << 'UNIT'
# A full Fedora container — no kernel, because a container does not have one.
# Somewhere for a human or an API to get in and take over, which is the last
# thing PID 1 owes the node.
volume  fed     /pallets/fedora
# The platform's CLIs from the node's own images, not copies (#823: 65 MiB of
# binaries byte-identical to these three). /usr/local/bin/{stormblock,
# sbregistry,stormdrive} in the fedora golden are links into these mounts,
# read-only and optional: a release that does not carry stormdrive has no
# stormdrive command, as it has no stormdrive.
volume  fedclisb   /pallets/stormblock
volume  fedclireg  /pallets/registry
volume  fedclisd   /pallets/stormdrive
# The node's logs, read-only. This is the container someone gets into when
# something is wrong, and what they want first is the log of whatever failed.
volume  splogs  /run/stormpump/logs
# And every pod's logs, for the same reason.
#
# Without this the only way to read what a container printed is `kubectl logs`,
# which needs an apiserver subresource that does not exist yet (rustkube#54) —
# so a container that exits with a code and no explanation cannot be explained
# at all. That has cost several rebuild-and-boot cycles: the answer was in a
# file on the node the whole time and nothing could open it.
volume  podlogs /var/log/pods
spec    fedora
  domain    container
  root      fed
  mount     fedclisb /opt/stormcos/cli/stormblock ro optional
  mount     fedclireg /opt/stormcos/cli/registry ro optional
  mount     fedclisd /opt/stormcos/cli/stormdrive ro optional
  profile   host
  # The host's PID namespace, so PID 1 here is stormpump rather than this
  # container's own init. That is what makes `reboot` and `poweroff` work from
  # the console: they signal PID 1, and PID 1 is the only process that can stop
  # the containers, let the engine flush, and call reboot(2) in that order.
  # Without it `kill -HUP 1` signals console-login and takes the console down
  # while the machine keeps running.
  share     pid
  mount     splogs /var/log/stormpump ro
  mount     podlogs /var/log/pods ro
  # The node's CA and its node-admin token, so `sc` in here reaches the
  # apiserver with no setup (/etc/profile.d/sc.sh, stormcos#60). Read-only:
  # this is the container people type into, and nothing typed here may
  # rewrite the node's PKI. stormcert is the only writer.
  mount     stormcertdata /data/stormcert ro
  # The install-config's SSH keys (#256): sshd reads
  # /state/config/ssh/authorized_keys beside the baked ones. Read-only.
  mount     nodestate /state ro
  # The console, not a file. Every other unit logs to its own file so a
  # failure can be quoted back; this one is a shell on the console, and a
  # shell whose output goes to a file looks like a shell that has hung.
  logs      inherit
  # **No `tty` here** (#543). It made this unit's session take /dev/console
  # as its controlling terminal, and stormpump's claim steals (TIOCSCTTY 1).
  # Where the console is a VT (a pve VM: one UART, so `console=ttyS1` never
  # registers and /dev/console is tty0, the VT in front, tty1 at boot), that
  # took tty1, and console-tty1's own claim was refused (EPERM, "failed while
  # opening the terminal", 12.16 on both pve VMs). Nothing here needs it now:
  # the shell runs only with stormcos.console=shell, and then agetty opens each
  # terminal by name and makes its own session (it was added when the shell
  # read stdin, which left it in a background process group, SIGTTIN).
  # agetty, not a bare shell. Handing a shell the console's descriptors is not
  # handing it the console: the terminal needs a session, a controlling
  # terminal, and termios set for the line speed, and agetty is the program
  # whose whole job that is. `-` means the terminal it was given rather than
  # one it opens, which is what a container has.
  # bash with job control off (`+m`).
  #
  # The console-probe next door — a plain `sh` read loop — works on this exact
  # terminal, so input, ownership and output are all sound. What interactive
  # bash does at every accept-line and the probe never does is job control:
  # setpgid into a new process group, tcsetpgrp to make it the foreground, and
  # termios either side. On a serial console inside a pid namespace that leaves
  # the shell in a process group the terminal is not delivering to, and it
  # stops on the first line with no message — a prompt, an echo, and nothing.
  #
  # A node's console is one shell, not a session manager. Nothing here needs
  # `fg`, `bg` or `^Z`, and `+m` removes the entire mechanism.
  # agetty on /dev/console, which is what a system console getty is, and what
  # systemd's own console-getty.service runs. It opens the terminal by name and
  # does the whole setup — vhangup, session, controlling terminal, termios for
  # the line speed — rather than inheriting a descriptor and hoping. stormpump
  # creates /dev/console in the container from the terminal it was handed, so
  # there is a name to open.
  # --login-program, because the default is /bin/login and this is a container:
  # no PAM stack, no utmp, no shadow. login exits immediately, agetty starts
  # another, and the console fills with the issue banner on a loop. The shell
  # is what the login would have run anyway.
  argv      /usr/local/bin/console-login
  # Kept in the image, and what proved the console path sound when the shell
  # would not answer:  /usr/local/bin/console-probe
  # Kept, because it costs nothing and it is what proved the console sound:
  #   /usr/local/bin/console-probe
start   fedora
# sshd, the primary way in (owner, #521), as a boot service of its own, so PID 1
# restarts it if it exits. It was a daemon console-login started once, which
# nothing watched: an sshd that died stayed dead while the node ran. Foreground
# (-D), its log on stderr (-e) into PID 1's log for the unit. It reads the
# baked keys (/root/.ssh in the fedora golden) and install-config's
# (/state/config/ssh/authorized_keys), as sshd_config.d/10-stormcos.conf says.
# The stormcos scripts the fedora containers run (sshd-unit, ssh-keys-report),
# this golden's, bound in at /mnt (a directory every Fedora root has), so they
# need no newer fedora golden.
volume  sclibexec /usr/libexec/stormcos
# **The control container** (#968, owner 2026-11-15): an ssh login lands in
# this unit's container, so it is the one with the hardware. Root, the host's
# network and processes (`profile host`, `share pid`: `ps` shows the node,
# `reboot` signals PID 1), the host's devices (`/dev`: the HBA, the drives,
# /dev/ipmi0, the NICs' config space for mstflint), a fresh /proc and /sys
# from PID 1, and the running kernel's module tree, so lsmod, modinfo and
# modprobe work. The capabilities are a node service's, the full set.
volume  ctldev    /dev
# The modules golden is mounted at /usr/lib/kernel; its tree is
# /usr/lib/kernel/lib/modules. Fedora's /lib is a link to usr/lib.
volume  ctlmods   /usr/lib/kernel/lib/modules
# Kept data (control-data, data slab): /root and /maint survive an update and
# a keep-data reinstall, so scripts and firmware images do too. Bound at /srv
# (every Fedora root has it), and **sshd-unit moves root/ and maint/ onto
# /root and /maint only when this golden's sshd reads its keys from /etc/ssh**
# (#995): 12.89 paired this unit with a fedora cloned from the older
# fedora-base, whose sshd reads ~/.ssh/authorized_keys, and an empty kept
# /root bound by the spec hid every baked key ("not accepted" on first boot).
# `optional`: a release without the volume still lets you in.
volume  ctldata   /data/control
spec    sshd
  domain    container
  root      fed
  mount     fedclisb /opt/stormcos/cli/stormblock ro optional
  mount     fedclireg /opt/stormcos/cli/registry ro optional
  mount     fedclisd /opt/stormcos/cli/stormdrive ro optional
  profile   host
  share     uts
  share     pid
  mount     ctldev /dev
  mount     ctlmods /usr/lib/modules ro
  mount     nodestate /state ro
  mount     sclibexec /mnt ro
  mount     splogs /var/log/stormpump ro
  mount     podlogs /var/log/pods ro
  # `sc` reaches the apiserver with the node CA and node-admin token (#60).
  mount     stormcertdata /data/stormcert ro
  mount     ctldata /srv optional
  # deploy/node/sshd-unit.sh: execs `sshd -D -e`, after waiting while another
  # process holds :22 (#547, rustkube-node#249).
  argv      /bin/bash /mnt/sshd-unit
start   sshd
# Which keys this node lets in, published for checks that do not log in
# (#521): ConfigMap kube-system/ssh-keys-<node>, by deploy/node/ssh-keys-report.sh
# as kube-system/ssh-keys. The script is this golden's, bound in at /mnt (a
# directory every Fedora root has), so it needs no newer fedora golden.
spec    ssh-keys
  domain    container
  root      fed
  profile   host
  share     uts
  # The host's processes, read-only use: which one holds :22 (#547).
  share     pid
  mount     sclibexec /mnt ro
  mount     stormcertdata /data/stormcert ro
  mount     nodestate /state ro
  argv      /bin/bash /mnt/ssh-keys-report
start   ssh-keys
# tlshd (#519): the TLS handshake agent for RPC-over-TLS NFS mounts
# (xprtsec=tls), which the CSI node plugin of shared claims makes
# (nextnfs-operator#17). The kernel's handshake upcall goes to a listener in
# the socket's network namespace, and the plugin mounts from the node's, so
# this is on the host network. /etc/tlshd.conf (fedora golden) trusts the node
# CA from tier-0. Foreground, logging to stderr (-s), which PID 1 keeps in
# its log for the unit and the kubelet serves as the pod's log (`logs
# combined`; tlshd is not a stormd process, so it has no stormd log volume).
#
# **/usr/bin/tlshd, where ktls-utils installs it** (#554). 12.18 exec'd
# /usr/sbin/tlshd and PID 1 refused every start with ENOENT, and the install
# never reached all-workloads-ready. Fedora's /usr/sbin is the filesystem
# package's link to bin; the program's own path does not depend on it, and
# deploy/test/bootd-exec.py now checks every unit's program in its image.
spec    tlshd
  domain    container
  root      fed
  profile   host
  mount     stormcertdata /data/stormcert ro
  logs      combined
  argv      /usr/bin/tlshd -s
start   tlshd
# The VGA console's screens tty1-tty4 (#218): the banner from PID 1, banner
# only (a shell there is the debug mode's, #513).
volume  spissue /run/stormpump
spec    console-tty1
  domain    container
  root      fed
  mount     fedclisb /opt/stormcos/cli/stormblock ro optional
  mount     fedclireg /opt/stormcos/cli/registry ro optional
  mount     fedclisd /opt/stormcos/cli/stormdrive ro optional
  profile   host
  share     pid
  mount     spissue /run/stormpump-host ro
  mount     stormcertdata /data/stormcert ro
  tty       tty1
  argv      /usr/local/bin/console-vt tty1
start   console-tty1
spec    console-tty2
  domain    container
  root      fed
  mount     fedclisb /opt/stormcos/cli/stormblock ro optional
  mount     fedclireg /opt/stormcos/cli/registry ro optional
  mount     fedclisd /opt/stormcos/cli/stormdrive ro optional
  profile   host
  share     pid
  mount     spissue /run/stormpump-host ro
  mount     stormcertdata /data/stormcert ro
  tty       tty2
  argv      /usr/local/bin/console-vt tty2
start   console-tty2
spec    console-tty3
  domain    container
  root      fed
  mount     fedclisb /opt/stormcos/cli/stormblock ro optional
  mount     fedclireg /opt/stormcos/cli/registry ro optional
  mount     fedclisd /opt/stormcos/cli/stormdrive ro optional
  profile   host
  share     pid
  mount     spissue /run/stormpump-host ro
  mount     stormcertdata /data/stormcert ro
  tty       tty3
  argv      /usr/local/bin/console-vt tty3
start   console-tty3
spec    console-tty4
  domain    container
  root      fed
  mount     fedclisb /opt/stormcos/cli/stormblock ro optional
  mount     fedclireg /opt/stormcos/cli/registry ro optional
  mount     fedclisd /opt/stormcos/cli/stormdrive ro optional
  profile   host
  share     pid
  mount     spissue /run/stormpump-host ro
  mount     stormcertdata /data/stormcert ro
  tty       tty4
  argv      /usr/local/bin/console-vt tty4
start   console-tty4
UNIT
# Written for every profile. A storage node runs this too: it is the normal
# image with the day-2 role `storage` (stormcluster#25, #77), and what it does
# not run is *user* workloads, which is a taint, not a control plane left out.
cat > "$MNT/etc/stormpump/boot.d/30-kube" << 'UNIT'
# The control plane: fastetcd and the three rustkube components, as kubelet
# static pods (#559, owner #556 (C): "static pods please"), so their startup,
# liveness and readiness are Kubernetes probes, as for every other workload.
#
# Each of the four specs below is a task, not the component: it places that
# component's pod manifest, generated into its own golden from the golden's
# stormd config (etc/kubernetes/static/<pod>.json), in the kubelet's manifest
# dir /run/kubernetes/manifests, and removes it when stopped. So the spec
# keeps what the stormd unit had: `roles=` on the start lines (a worker runs
# none of them; stormcluster's role change starts or stops them, stormpump#88)
# and env.d/<spec> overrides (#282), filled in as the manifest is placed.
#
# What stays a stormd container is `stormcert`: tier-0, every pair and token,
# the stormcert server, renew and the Cilium Secret writers. The kubelet waits
# for its own credentials before it runs any pod (60 s, then it exits), so
# those mints cannot be a pod it starts. It runs from the apiserver's golden
# with that golden's stormcert-only config.
#
# `share uts` so the syslog HOSTNAME is the node rather than the container: a
# viewer groups by that field, and four nodes' stormcerts must not collapse
# into one row.

spec    fastetcd
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/static-pod fastetcd etcd

spec    rustkube-apiserver
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/static-pod rustkube-apiserver kube-apiserver
  # The apiserver itself, not the task (#810): this task only places the static
  # pod, so its running says nothing. `after=rustkube-apiserver` on the late
  # tier waits for this to answer. /healthz is anonymous (the kubelet's ready
  # probe reads it the same way); DOWN while it comes up is expected.
  api       healthz https://127.0.0.1:6443/healthz 1000 5 ca=/data/stormcert/ca.crt

spec    rustkube-controller-manager
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/static-pod rustkube-controller-manager kube-controller-manager

spec    rustkube-scheduler
  domain    task
  argv      /usr/bin/busybox sh /usr/libexec/stormcos/static-pod rustkube-scheduler kube-scheduler

# Tier-0 (`stormcertdata`) is declared in 15-stormcert, above: the login
# container in 20-fedora reads it too, and units are read in lexical order.
# `kapi` is also stormcluster's (stormcert-agent, 40-services).
volume  kapi      /pallets/rustkube-apiserver
# /p, the real path: /pallets is a link, and a propagating bind needs the real one (#814).
volume  apipallets /p
volume  kapilogs  /logs/rustkube-apiserver
volume  stormcertsys /run/stormblock/system-data
spec    stormcert
  domain    container
  root      kapi
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     kapilogs /var/log/stormd
  # The node's images, read-only: the Cilium Secret writers run only where
  # /pallets/cilium/usr exists (--only-if-exists, #327).
  # rslave: follows an in-place update of the network image (#803).
  mount     apipallets /pallets ro rslave
  # Writable: this is the container that mints. Everyone else reads.
  mount     stormcertdata /data/stormcert
  # Forge's trust from the boot claim (stormblock#381): /run/stormblock/forge/
  # (ca.crt, url, bootstrap.token), which stormcert-forge-trust seeds forge's
  # CA from (#572). Without it the container's own /run has no such directory
  # and forge's CA never reached tier-0 (#486). `sbrun` is 00-stormblock's;
  # its directory always exists (the initramfs's handover.json is in it).
  mount     sbrun /run/stormblock ro
  # Never a new identity because tier-0 is empty *now* (#1711, forge1
  # 2026-12-03). A cold power-on of forge1 brought its kept stormcert-data up
  # empty, `stormcert-agent init` read "no CA" as "a new node" and minted one,
  # and every certificate issued from the Nov 27 CA died. Every tier-0 writer
  # in stormcert.toml inherits this from stormd: with it, the agent mints a
  # node CA, node key or SA key only when the boot's handover record says the
  # data half is new (an install: an install ticket or a flow-over) or not
  # local (a claimed or diskless boot). A local boot of an installed disk with
  # an empty tier-0 is refused, by name, and the apiserver does not start: the
  # kept volume is missing, not the node new. An agent without the guard
  # ignores the variable (stormcert#190; the empty volume is stormblock#775).
  env       STORMCERT_MINT_GUARD=/run/stormblock/handover.json
  # The CA escrow (#1726, stormcert#205). Every tier-0 writer in stormcert.toml
  # (stormcert-init, stormcert-sa*, renew) inherits it from stormd: each
  # identity is written to the escrow sealed, and an erased or damaged tier-0
  # is restored from it as the same CA (`CA restored from escrow`) before the
  # mint guard is asked. The stormcert server reads the same variable as its
  # `--escrow` and reports each directory's status.json on /metrics. With no
  # usable copy the guard refuses as before, after STORMCERT_ESCROW_WAIT (120 s)
  # for a drive that comes up late. Optional: a release from before #1726 has
  # no such volume, and then nothing is escrowed (the agent says so).
  mount     stormcertesc /data/stormcert-escrow optional
  env       STORMCERT_ESCROW=/data/stormcert-escrow
  # The escrow's wrapping key when there is no TPM (/dev/tpmrm0, the agent's
  # default, is used first). A file in system-data, the node's kept system
  # state (stormblock#355): off stormcert-data and off the escrow, so it
  # guards against the escrow volume alone being read (stormcert's README has
  # the threat model). The agent makes it, 64 hex digits, on the first write.
  env       STORMCERT_ESCROW_KEY=/system-data/stormcert/escrow.key
  # Kept data for forge-enroll's key (#486): its state dir is under here, so a
  # reinstall presents the same key. Optional (stormpump#172): on a diskless boot
  # there is none, and forge-enroll keeps its key in /run and says so.
  mount     stormcertsys /system-data optional
  logs      combined
  # The golden's stormcert-only config: config.toml less the apiserver, which
  # is a static pod (gen-stormcert-config.py).
  mount     stormdbin /.stormd ro optional
  argv      /stormd --config /etc/stormd/stormcert.toml

# The node agent: the kubelet and kube-proxy.
#
# `share pid` and the host's /run, because this one talks to the *engine* and
# not only to the apiserver. It drives stormpump over the ring, which means
# reaching a socket that belongs to PID 1 — bound in at /hostrun so the
# container's own /run stays its own.
volume  nodeagent  /pallets/rustkube-node
volume  nodelogs   /logs/rustkube-node
volume  hostrun    /run
# The node's images, at the path the engine knows them by.
#
# A golden is an image, and the ones this node ships are already mounted under
# /pallets. The kubelet has to *see* them to resolve `image: busybox` to a
# root, and it is in a container with its own mount namespace — so without
# this it looks in its own empty /pallets and reports every image missing,
# while stormpump, which resolves the path for real, would have found it.
#
# Bound at the same path on purpose: the string the kubelet checks is the
# string the engine opens, and two different paths for one filesystem is a
# bug waiting for someone to change one of them.
# /p, the real path: /pallets is a link, and a propagating bind needs the real one (#814).
volume  hostpallets /p
# Where container logs land.
#
# Kubernetes reads a container's output from
# /var/log/pods/<ns>_<pod>_<uid>/<container>/<restart>.log and nowhere else.
# The kubelet creates that directory and the engine opens the file inside it —
# and those are two different mount namespaces unless this is bound through, so
# the kubelet would make a directory the engine could not find.
volume  podlogs /var/log/pods
# Where the kubelet materialises a pod's volumes — the fourth time this shape
# has come up.
#
# Kubernetes puts a ServiceAccount token in **every** pod, written by the
# kubelet to /var/lib/kubelet/pods/<uid>/volumes/kubernetes.io~secret/... and
# then mounted into the container. The kubelet is itself in a container, so
# without this the path exists only inside it, and stormpump — which performs
# the mount from the host's namespace — gets ENOENT on the *source*. Every pod
# on the node fails, and the error names the mount step while what is missing
# is a directory in another namespace.
#
# Same reasoning as /pallets and /var/log/pods: one filesystem at one path,
# visible both to the process that writes it and the process that mounts it.
# docs/pvc.md calls this the constraint that decides everything — and it is the
# ServiceAccount token, not a PVC, that reaches it first.
volume  kubeletdir /var/lib/kubelet

# The three paths a CNI plugin lives and talks through — the fifth, sixth and
# seventh instance of the same shape.
#
# **The kubelet execs the plugin, so the plugin runs in the kubelet's mount
# namespace.** Cilium writes its config to the host's /etc/cni/net.d and its
# binaries to the host's /opt/cni/bin, and the kubelet looked in its own empty
# copies of both — so it reported "no CNI network config found" while a healthy
# Cilium sat beside it having written exactly that file. The socket is the same
# story one step later: cilium-cni talks to the agent over
# /var/run/cilium/cilium.sock, and would have found an empty directory.
#
# The container already shares the host's network and PID namespaces
# (`profile host`, `share pid`), which is what makes /proc/<holder>/ns/net
# resolvable and lets the plugin move a veth end into it. Only the mount view
# was still its own.
volume  hostcni     /etc/cni/net.d
volume  hostcnibin  /opt/cni/bin
# Two named directories out of /run, rather than the node's whole runtime tree.
#
# The agent needs the Cilium API socket — cilium-cni dials
# /var/run/cilium/cilium.sock, and /var/run is /run — and the asset table PID 1
# publishes, which is what makes the node's own services visible as pods. Both
# live in a tmpfs mounted over the root at boot, so PID 1 creates them before
# any asset starts; a volume cannot be registered on a directory that is not
# there yet.

# The host's root, for the directories a kubelet is obliged to create.
#
# **A hostPath of type DirectoryOrCreate says "create this if it is not
# there", and the kubelet cannot** — it runs in a container, so a
# `create_dir_all` on its side makes the directory in its own namespace while
# the engine mounts from the host's, where it still does not exist. Cilium
# asks for /opt/cni/bin, /etc/cni/net.d, /var/run/cilium and /run/xtables.lock
# that way; the first one failed as an ENOENT naming no path and took most of
# a day to identify.
#
# Bound at /hostroot rather than replacing /: the container keeps its own
# filesystem, and the one place it reaches through is explicit and greppable.
# A node agent having the node's filesystem is what a kubelet is — upstream
# runs on the host and has it by default.
volume  hostroot   /
# VM backup stores (#1027, rustkube-node#380): site data from install-config's
# backupStores, which stormpump writes under /state/config/backup/ (one
# <store>.token per store, 0600, a per-node credential the store's engine
# minted for backups alone, owner's B); the kubelet's BACKUP_STORES (env.d)
# names /etc/stormcos/backup/<store>.token. Read-only, and optional: a node
# with no store has no directory.
volume  kbackup    /state/config/backup
spec    rustkube-node
  domain    container
  root      nodeagent
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  share     pid
  mount     nodelogs /var/log/stormd
  mount     hostrun /hostrun
  # rslave: an in-place update mounts a new clone over /p/<c>, and the kubelet
  # looks a pod image up here (#803).
  mount     hostpallets /pallets ro rslave
  mount     podlogs /var/log/pods
  mount     kubeletdir /var/lib/kubelet
  # rslave: the kubelet reads the release through here, and an in-place switch
  # mounts over it (#803; node_status.rs, image_config.rs).
  mount     hostroot /hostroot rslave
  mount     hostcni /etc/cni/net.d
  mount     hostcnibin /opt/cni/bin
  # The host's /run.
  #
  # Narrowing this to /run/cilium and /run/stormpump was tried and reverted:
  # both are created by PID 1 before any asset starts, and the agent still
  # could not open them at spawn — something between those two points replaces
  # /run, and finding out what cost more than the grant is worth.
  #
  # The privilege argument is weaker than it looks anyway. This container
  # already has `mount hostroot /` — the node's entire root filesystem,
  # writable — because a kubelet has to create whatever hostPath a pod
  # declares. Against that, /run is not the marginal risk; /hostroot is, and
  # that one is inherent to the job. The narrowing is worth revisiting only
  # together with /hostroot, not instead of it.
  mount     hostrun /run
  mount     stormcertdata /data/stormcert ro
  mount     kbackup /etc/stormcos/backup ro optional
  # The engine's token, through the host's /run above (#104). The kubelet
  # provisions claims and VM disks through the engine and must present it
  # (rustkube-node#66).
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  # @@NODE_EXTRA_ENV@@
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd

UNIT

# Start them: stormcert first (it mints what everything else reads), the four
# placing tasks, then the kubelet, which waits for its own pairs and then runs
# whatever pods are placed. Nothing here waits on anything else: the kubelet
# watches the manifest dir, even before it exists, and its probes hold
# liveness until a startup probe passes, so a pod that comes up before what it
# needs (the apiserver before fastetcd) is restarted, not judged dead.
#
# **By role, on every profile (#38, #282).** The node's role is no longer
# baked into the image: stormpump reads `[cluster] role` from
# /state/config/stormcos.toml (absent means sno) and runs only the lines whose
# `roles=` hold, starting and stopping them live when stormcluster changes the
# role (stormpump#88). An sno or a master runs its own control plane; a worker
# runs the kubelet alone and reaches the cluster through its endpoint.
cat >> "$MNT/etc/stormpump/boot.d/30-kube" << 'UNIT'

start   stormcert                    roles=sno,master
start   fastetcd                     runs-from=/p/fastetcd roles=sno,master
start   rustkube-apiserver           runs-from=/p/rustkube-apiserver roles=sno,master
start   rustkube-controller-manager  runs-from=/p/rustkube-controller-manager roles=sno,master
start   rustkube-scheduler           runs-from=/p/rustkube-scheduler roles=sno,master
start   rustkube-node
UNIT

# A storage node registers tainted, so nothing schedules onto it without an
# explicit toleration. This is the line that means "no user containers, no user
# VMs" -- the control plane above is the node running its own cluster, which is
# a different thing entirely.
#
# Applied at registration only, matching upstream: a taint an operator removes
# later stays removed, which is what makes draining one for maintenance
# possible at all. The label is the readable half -- `oc get nodes -l
# storm.io/role=storage` is how you find the shelves.
sed -i '/  # @@NODE_EXTRA_ENV@@/d' "$MNT/etc/stormpump/boot.d/30-kube"

# The node's own web services: stormdrive, stormstorage, stormconsole.
#
# Written for every profile, `storage` included — a disk shelf is exactly the
# thing whose drives someone needs to look at, so stormdrive belongs there most
# of all. Each is a stormdbase golden, so `argv` is /stormd and what it runs is
# the config inside the golden.
#
# `profile host` because these are node services on the host's network, each on
# its own port: stormdrive 9092, stormstorage 9093, stormconsole 9094 (stormd
# itself is 9080 and stormblock 9090). `share uts` so the syslog HOSTNAME is the
# node and not the container, which is what a viewer groups by.
#
# What each keeps is a single JSON file written tmp-and-rename — one writer, no
# database — which is the easiest thing there is to put on a volume, and why
# each gets its own rather than a directory inside someone else's.
: > "$MNT/etc/stormpump/boot.d/40-services"
if [ -n "${STORMDRIVE_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
# stormdrive — the node's physical drives.
#
# The one service here with a hardware dependency: it reads SMART, wear,
# thermal and enclosure data, so it needs the host's device nodes *and* sysfs,
# which is where Linux publishes all of that. A container's own /dev and /sys
# hold none of it. Same reasoning as the stormblock container above, and the
# same two lines — this is the other container whose job is the hardware.
#
# /sys read-write (#166). stormdrive writes sysfs in four places, and each
# failed with EROFS while it was mounted read-only:
#   - a bay's locate LED: /sys/class/enclosure/*/slot*/locate, and NVMe bays'
#     /sys/bus/pci/slots/<n>/attention or NPEM brightness (locate, and "safe to
#     pull" after a drain);
#   - the rescan after a sector-size reformat (520 -> 4096, the NetApp shelf):
#     /sys/block/<sd>/device/rescan and delete, /sys/class/scsi_host/hostN/scan;
#   - the rescan after a firmware update.
# Those are reached through links into /sys/devices, which is most of what is
# writable in sysfs, so a narrower set of binds would grant nearly the same and
# break on the next path. Writable as for the stormblock container: these are the
# two whose job is the hardware. Who may ask stormdrive to do any of it is
# storage-admin (stormdrive#45, stormcos#250).
volume  sdrv      /pallets/stormdrive
volume  sdrvdata  /data/stormdrive
volume  sdrvlogs  /logs/stormdrive
volume  hostdev2  /dev
volume  hostsys   /sys
# The node's kept record of itself (#456): stormblock's /init mounts system-data
# here, and only on a node with a local data half (stormblock#355).
volume  sysdata   /run/stormblock/system-data
spec    stormdrive
  domain    container
  root      sdrv
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     sdrvdata /var/lib/stormdrive
  mount     sdrvlogs /var/log/stormd
  mount     hostdev2 /dev
  mount     hostsys  /sys
  # Its storage-admin token for the engine's destructive verbs, and the CA
  # (#296), from tier-0, read-only.
  mount     stormcertdata /data/stormcert ro
  # The engine's token (#104): stormdrive enrols drives and pushes health
  # to the engine. Same bind as the registry's.
  mount     sbrun /run/stormblock ro
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  # Drive history and hardware assets (#456, stormdrive#64): system-data
  # read-write at /system-data, its [history] dir. Optional (stormpump#172):
  # on a diskless boot there is none, the bind is skipped and /system-data is
  # never made, so stormdrive keeps history off rather than the container
  # failing. (The sbrun bind above shows it too, but read-only.)
  mount     sysdata /system-data optional
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMSTORAGE_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
# stormstorage — the storage control plane across nodes.
#
# Fleet-wide rather than per-node, so it is *defined* everywhere and started
# where the control plane starts, exactly as 30-kube treats fastetcd. A node
# that is not running it still carries it, and promoting the node is a start
# rather than an install.
#
# No device access: it decides placement and keeps a registry, and is not in
# the data path.
volume  sstor      /pallets/stormstorage
volume  sstordata  /data/stormstorage
volume  sstorlogs  /logs/stormstorage
spec    stormstorage
  domain    container
  root      sstor
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     sstordata /var/lib/stormstorage
  mount     sstorlogs /var/log/stormd
  # Its own token (kube-system/stormstorage) and the CA, from tier-0,
  # read-only: storage-admin for the engine's array verbs (#296), and
  # get/list/watch on PVs and PVCs for each node volume (#290,
  # stormstorage#28; 88-storage-identities.yaml).
  mount     stormcertdata /data/stormcert ro
  # The engine's token (#104), for /v1/nodes/capacity and placement.
  mount     sbrun /run/stormblock ro
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd

# cadvisor — what every container and VM is actually using.
#
# Reads the cgroup hierarchy stormpump writes, so it sees every domain the
# engine runs rather than only the ones a container runtime knows about.
#
# **The host's cgroup2 tree, read-only** (#520, #543). A container gets a
# fresh sysfs, whose /sys/fs/cgroup is an empty directory: cadvisor saw only
# `/` with zero CPU and never found a workload, and since cadvisor c2e3c26 it
# refuses to start without `cgroup.controllers` there (12.16: Failed on both
# pve VMs). Read-only: it reads usage and watches for new cgroups (inotify).
#
# **The host's /run, read-only, at /hostrun** (#391, cadvisor#3). The kubelet
# writes one identity record per workload in /run/rustkube/workloads/
# (rustkube-node#84: namespace, pod, container, image, io.kubernetes.* labels),
# and cadvisor reads /hostrun/rustkube/workloads by default, so pods' series get
# their labels. The kubelet makes that directory after boot, so the parent is
# bound (`hostrun`, 30-kube's volume). Without it, pods carry only `id`.
volume  cadv      /pallets/cadvisor
volume  cadvdata  /data/cadvisor
volume  cadvlogs  /logs/cadvisor
volume  hostcg    /sys/fs/cgroup
spec    cadvisor
  domain    container
  root      cadv
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  share     pid
  mount     cadvdata /var/lib/cadvisor
  mount     cadvlogs /var/log/stormd
  # stormd's [api] pair and client CAs (#371).
  mount     stormcertdata /data/stormcert ro
  mount     sbrun /run/stormblock ro
  mount     hostcg /sys/fs/cgroup ro
  mount     hostrun /hostrun ro
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

# ironprom — the node's own scraper, trend store and alarms (#64, #1019). It
# scrapes every level of this node over loopback with
# deploy/metrics/ironprom-node.yml (the registry's config_from), keeps the
# series in its -data volume on the data slab, so an install or update keeps
# them, and serves :9091 (/-/ready, /api/v1, /federate, /api/v2/alerts, which
# the console's alarm list reads at 127.0.0.1:9091). What it reads, read-only:
# tier-0 for ca.crt, ironprom.token (the control plane, #384), the
# ironprom-client pair (stormdrive, #352) and node-admin.token (the kubelet,
# #60); /run/stormblock for the engine's token (#104).
if [ -n "${IRONPROM_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

volume  iprom     /pallets/ironprom
volume  ipromdata /data/ironprom
volume  ipromlogs /logs/ironprom
spec    ironprom
  domain    container
  root      iprom
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     ipromdata /var/lib/ironprom
  mount     ipromlogs /var/log/stormd
  mount     stormcertdata /data/stormcert ro
  mount     sbrun /run/stormblock ro
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

# stormconsole is written only when there is a binary to write.
#
# Guarded rather than unconditional because the repo has a design and no code
# yet. A unit naming a golden that was never built defines a container whose
# root is an empty directory, and stormpump refuses it at start — a boot that
# reports a failure for something nobody has written is noise that trains people
# to ignore the boot.
# **Started again as of stormconsole v0.3.0** — stormconsole#3 is closed. It
# exited 1 a few seconds in and was restarted forever; it now declares
# `no_restart_exit_codes = [78]` so a deliberate refusal to run is not treated
# as a crash to retry.
#
# `STORMCONSOLE_START=0` turns it off again without an edit, because the last
# time this needed turning off it was a code change and a revert.
if [ -n "${STORMCONSOLE_BUILT:-}" ] && [ "${STORMCONSOLE_START:-1}" != "0" ]; then
    cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormconsole — the web console, and the aggregator of the others.
#
# It is what makes these services *reachable by name* rather than by port: each
# repo ships a stormd `[process.ui]` proxy declaration and the console renders
# them as one surface. See stormpump docs/routing.md for how that meets a
# wildcard domain and a VIP.
volume  scon      /pallets/stormconsole
volume  scondata  /data/stormconsole
volume  sconlogs  /logs/stormconsole
# Its own names for two host paths other units also bind (20-fedora's spissue,
# stormdrive's sysdata): those blocks are guarded, this one must not lean on them.
volume  sconrun   /run/stormpump
volume  sconsys   /run/stormblock/system-data
volume  sconinst  /state/config/console
spec    stormconsole
  domain    container
  root      scon
  # PID 1's node-wide API summary, /run/stormpump/health.json (stormpump#127),
  # for the node health page ([health] summary_file, stormconsole#123; #525).
  # Read-only, and first: binds go on in the order written, so health.d below
  # is bound read-write over it for the console's own stormd state file.
  mount     sconrun /run/stormpump ro
  mount     sphealth /run/stormpump/health.d
  # The node's kept record (#456): history/api/<process>.jsonl for "since
  # when" ([health] history_dir, stormconsole#123) and history/{installs,boots,
  # drives,assets} (stormconsole#121). Read-only; optional, as stormdrive's:
  # a diskless boot has none.
  mount     sconsys /system-data ro optional
  # What the install left for the console (#802, docs/ADMIN-LOGIN.md): the admin
  # password's hash, from install-config. Read-only; optional, as a node installed
  # with no such field has no directory.
  mount     sconinst /etc/stormconsole/install ro optional
  profile   host
  share     uts
  mount     scondata /var/lib/stormconsole
  mount     sconlogs /var/log/stormd
  # The node CA and the console's pairs: stormconsole-etcd for the datastore
  # page over fastetcd's mutual TLS (#146, stormconsole#47), stormconsole-client
  # for stormcluster's TLS-only :9102 (#294).
  mount     stormcertdata /data/stormcert ro
  # The engine's token (#104), for the stormblock plugin's reads.
  mount     sbrun /run/stormblock ro
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMLB_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormlb — the router: the L7 half of inbound.
#
# The wildcard *.storm1.<zone> resolves to a VIP — on a single node, the
# node's own address — and this is what stands at it: a Host-header demux
# over whatever HTTPRoutes the apiserver holds. See docs/routing.md. Port 80,
# which nothing else on the node claims; the demux target for a node service
# is the storm.io/backend annotation, so no manifest carries a node address.
volume  slb      /pallets/stormlb
volume  slbdata  /data/stormlb
volume  slblogs  /logs/stormlb
spec    stormlb
  domain    container
  root      slb
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     slbdata /var/lib/stormlb
  mount     slblogs /var/log/stormd
  # The node CA, read-only (#352): routes with storm.io/backend-protocol:
  # https (stormdrive's) are verified against it (`backend_ca_file`).
  mount     stormcertdata /data/stormcert ro
  # stormd's [api] pair and client CAs (#371).
  mount     sbrun /run/stormblock ro
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${VMIMAGES_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# vmimages — the cloud-image catalogue and golden lifecycle
# (vmcloud-image-operator). It answers three questions for the cluster:
# which public cloud images exist, which of them the fleet has goldened in
# sbregistry, and which nodes carry a local copy. It writes no image bytes
# itself — stormblock imports and seals, sbregistry holds and clones — so
# what it needs on a node is the apiserver and a little state.
volume  vmi      /pallets/vmimages
volume  vmidata  /data/vmimages
volume  vmilogs  /logs/vmimages
spec    vmimages
  domain    container
  root      vmi
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     vmidata /var/lib/vmimages
  mount     vmilogs /var/log/stormd
  # The CA this node verifies the apiserver with.
  #
  # Its config names /data/stormcert/ca.crt and this mount was missing, so
  # the operator started, could not read the CA, exited 1, and did so ten
  # times until stormpump gave up — with nothing anywhere saying why, because
  # stormd captures a process's own stderr to a file inside the container and
  # only its supervision chatter reaches the log group. The mirror pod
  # meanwhile still read 1/1 Running for a while, because it lags.
  #
  # Read-only, as every other service mounts it: this is the node's tier-0
  # material and nothing outside stormcert has any business writing it.
  mount     stormcertdata /data/stormcert ro
  # The engine's token (#147, missed by #104). vmimages asks the engine to
  # import and place cloud images, and since stormblock 19 every such call
  # without the token is 401: placements never finish and no VM starts.
  mount     sbrun /run/stormblock ro
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMVM_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormvm — the console doors.
#
# The kubelet starts machines through stormvm's *library*, and every start
# registers the machine in /run/stormvm: its serial socket, its QMP control
# socket, its guest-agent socket and where its console log goes. Nothing
# served those doors, so every VM in the console read
#
#   "stormvm is not answering on this node, so there is no console to open"
#
# and a machine that had been running for an hour, with a live serial socket
# and a console log being written to, could not be looked at.
#
# It is a *separate* process from whatever starts machines, deliberately:
# `serve` resolves a VM out of the run directory alone, so it restarts
# without a cluster to ask and without disturbing a running guest.
#
# Loopback, which is stormvm's own default and the right one: the port has no
# authentication of its own, and everything that legitimately opens a console
# — the console plugin — is on this node. A door opened from elsewhere needs
# a token minted here.
volume  sto      /pallets/stormvm
volume  stodata  /data/stormvm
volume  stologs  /logs/stormvm
spec    stormvm
  domain    container
  root      sto
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  # `serve` keeps nothing — it reads /run/stormvm and the console logs. The
  # data volume is here anyway, because every other service has one and a
  # component shaped unlike all the rest is what surprises somebody later.
  mount     stodata /var/lib/stormvm
  mount     stologs /var/log/stormd
  # The host's /run, because /run/stormvm is written by the kubelet and read
  # here. Two processes, one directory: that is the whole coupling, and it is
  # why this can restart on its own.
  mount     hostrun /run
  # stormd's [api] pair and client CAs (#371).
  mount     stormcertdata /data/stormcert ro
  # The engine's token (#104), through the host's /run: stormvm resolves VM
  # disks through the engine.
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  # The engine over https (#374, stormvm#110): its block client's CA lookup
  # finds the node CA at /data/stormcert/ca.crt (tier-0, bound above).
  env       STORMBLOCK_URL=https://127.0.0.1:9090
  # The console log a machine's serial output is already being appended to.
  # `serve` replays the tail of it on attach, so a console opened ten minutes
  # into a boot shows the boot rather than an empty screen.
  mount     podlogs /var/log/pods
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMIMDS_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormimds — the instance metadata service, 169.254.169.254.
#
# The endpoint a guest asks who it is. Every cloud has one at that address
# and every cloud image already knows how to ask: cloud-init, Afterburn and
# our own tinycloudinit all probe it before anything else.
#
# It is what a cloud-init *seed* cannot be. A seed is a vfat volume read
# once at first boot, so a hostname, an SSH key or a network setting can only
# be changed by recreating the machine — and anything secret in it is
# readable by whoever can read the VMI. A metadata service answers for the
# life of the guest, to that guest only, over an address that means "ask
# whoever is hosting me".
#
# Loopback, not a NIC. The address is link-local and identical everywhere by
# design; putting it on an interface would answer for it on that segment,
# including for machines this node does not run. Guests reach it because the
# node routes.

volume  stor      /pallets/stormimds
volume  stordata  /data/stormimds
volume  storlogs  /logs/stormimds
# The node's default SSH keys for a VM whose record names none (#256,
# stormimds#14): install-config's sshKey, which PID 1 writes as
# /state/config/ssh/authorized_keys. PID 1 makes that directory every boot,
# with or without a key (stormpump#165), so the bind never has a missing
# source. Only ssh/: the rest of /state/config is the apiserver's
# token-auth.csv and the registry's pull secret, which stormimds must not see.
# It is bound at the same path, stormimds's default_authorized_keys, and a
# missing file means no default key.
volume  imdsssh   /state/config/ssh
spec    stormimds
  domain    container
  root      stor
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     stordata /var/lib/stormimds
  mount     storlogs /var/log/stormd
  # Its kubelet token (#330) and the CA, from tier-0, read-only.
  mount     stormcertdata /data/stormcert ro
  # stormd's [api] pair and client CAs (#371).
  mount     sbrun /run/stormblock ro
  # VMs' default keys (#256), read-only; stormpump makes the target (#102).
  mount     imdsssh   /state/config/ssh ro
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMIPMI_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormipmi — bare-metal host management: the metal3-compatible
# BareMetalHost controller (Redfish, IPMI 2.0), power and boot for the
# fleet's physical machines, and the always-on SOL console (since stormipmi
# v0.3.0). It
# needs the apiserver and UDP 623 / HTTPS to the BMC networks, which is why
# it is `profile host`. Started on every SNO (#269), below.
volume  storm      /pallets/stormipmi
volume  stormdata  /data/stormipmi
volume  stormlogs  /logs/stormipmi
# The release's own manifest (#961, stormipmi#106): its boot-helper rows, read
# when stormcentral can't be, and always for a carried row (its volume is only on
# this node's release). Read-only, and rslave so it follows a release switch
# (#803), as stormcosrel and soptrel do.
volume  stipmirel  /etc/stormcos/release
spec    stormipmi
  domain    container
  root      storm
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     stormdata /var/lib/stormipmi
  mount     stormlogs /var/log/stormd
  # The CA this node verifies the apiserver with — its config names
  # /data/stormcert/ca.crt. vmimages crash-looped without this mount, with
  # nothing saying why; read-only, as every service mounts it.
  mount     stormcertdata /data/stormcert ro
  # The engine's token (#90): stormipmi drives boothost through the engine
  # next door (the node is a forge, stormblock#287), which refuses every call
  # without it.
  mount     sbrun /run/stormblock ro
  mount     stipmirel /etc/stormcos/release ro rslave
  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMRDP_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormrdp — RDP to every VM this node runs, firmware and boot included (#69).
# It bridges each VM's VNC socket (qemu -vnc unix:/run/stormvm/<ns>/<name>/
# vnc.sock) to standard RDP clients: :3389 RDP, :8443 HTTPS (cluster logins,
# the RD Gateway, the browser client), :9101 admin on loopback.
volume  stormr      /pallets/stormrdp
volume  stormrdata  /data/stormrdp
volume  stormrlogs  /logs/stormrdp
spec    stormrdp
  domain    container
  root      stormr
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     stormrdata /var/lib/stormrdp
  mount     stormrlogs /var/log/stormd
  # The host's /run, as stormvm has it: /run/stormvm is written by the kubelet
  # and stormvm, and exists only once a VM has run, so the parent is bound
  # rather than a directory that may not be there at boot.
  mount     hostrun /run
  # The node CA and the gateway's ServiceAccount token (kube-system/stormrdp,
  # `create tokenreviews` only), both minted by the apiserver golden. Read
  # when a cluster login uses them, not at start.
  mount     stormcertdata /data/stormcert ro
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMCLUSTER_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormcluster — the day-2 cluster operator (#47, #210). Every node boots as
# its own cluster (sno); stormcluster announces the node on the stormcast group
# (storm-cluster@0, every 15 s), discovers its peers, and forms, joins and
# splits clusters when asked. It runs on **every** profile, because every node
# announces itself and any node can be the seed. Host networking: the
# multicast group, and the other nodes' :9102, :2379, :6443 and :9098.
volume  stormc      /pallets/stormcluster
volume  stormcdata  /data/stormcluster
volume  stormclogs  /logs/stormcluster
volume  stormcosetc /etc/stormcos
volume  stormcosrel /etc/stormcos/release
# The running kernel's module tables (#529, stormcluster#47): it reads
# modules.alias/modules.dep to offer the optional kernel images (#276) to a
# node whose PCI devices need a module in them. The modules volume is mounted
# at /usr/lib/kernel, so the tree is /usr/lib/kernel/lib/modules (/lib/modules
# is a link to it). Read-only; only the core image's tables are read.
volume  hostmods    /usr/lib/kernel/lib/modules
# PID 1's request directory (stormpump#71): its own name here, so the unit does
# not depend on stormupdate's block (which declares `stureq` after this one).
volume  stcreq      /run/stormpump/requests
spec    stormcluster
  domain    container
  root      stormc
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     stormcdata /var/lib/stormcluster
  mount     stormclogs /var/log/stormd
  # The node CA: its pin is the cluster id while the node is an sno, and the
  # CA its kube and stormcert clients verify against. Read-write (#38, #282):
  # a join runs `stormcert-agent csr`/`adopt` into tier-0, and a release runs
  # `leave` + `init` on it.
  mount     stormcertdata /data/stormcert
  # stormcert-agent itself, from the apiserver golden where it ships:
  # /opt/rustkube-apiserver/usr/bin/stormcert-agent (stormcluster#21).
  mount     kapi /opt/rustkube-apiserver ro
  # The node's own declaration, read-write: stormcluster writes `[cluster]
  # role` (and env.d/<spec>) there, atomically, and stormpump follows it
  # (stormpump#88).
  mount     nodestate /state
  # The engine's token (#283, stormcluster#16): it keeps this node's forge
  # mode to the owner's rule through 127.0.0.1:9090/api/v1/forge, and lists
  # volumes before a release. Read-only, as for every engine caller (#104).
  mount     sbrun /run/stormblock ro
  # The release and edition it announces: build-manifest.tsv and the release
  # manifest. Missing, those fields are left out and nothing breaks.
  mount     stormcosetc /etc/stormcos ro
  # rslave: follows an in-place release switch (#803).
  mount     stormcosrel /etc/stormcos/release ro rslave
  mount     hostmods /usr/lib/modules ro
  # PID 1's reboot requests (stormpump#71): a release (stormcluster#21) records
  # stormblock's erase-once ticket, then writes `reboot` here to boot into it
  # (stormblock#291, #659). The bind is the permission; without it a leave
  # answers 501 and asks for no ticket.
  mount     stcreq /run/stormpump/requests
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMUPDATE_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormupdate — the cluster updater on every node (#208, stormupdate#1): the
# agent for its own node, and the controller on whichever node holds its
# Lease. One action upgrades a running cluster to the next release, node by
# node, drained and health-gated, with rollback; it also runs the golden gate's
# test goldens (stormupdate#4) and pre-pulls a release's images (#5).
volume  stormu      /pallets/stormupdate
volume  stormudata  /data/stormupdate
volume  stormulogs  /logs/stormupdate
volume  sturel      /etc/stormcos/release
volume  stublk      /etc/stormblock
volume  stureq      /run/stormpump/requests
# PID 1's run directory, read-only (#1719, stormupdate#85): the golden gate
# swaps a component with no stormd of its own (the registry's `10-registry`, a
# direct argv spec) by asking PID 1 through requests/restart, then proves it
# back from PID 1's own assets.json (running, on a run started after the
# request) and health.json (each `api` line healthy or slow, probed since). The
# directory, not the files: PID 1 replaces both by rename, so a file bind goes
# stale. Without it the gate refuses a direct spec before attaching anything.
volume  sturun      /run/stormpump
volume  stup        /p
volume  studev      /dev
# Its update token (#604, stormcentral#710): install-config's
# stormupdate.updateToken, which stormpump writes to
# /state/config/stormupdate/update-token (0600, replaced by every install).
# stormpump makes the directory every boot (stormpump#168) and this golden
# carries that stormpump, so the mount never stops the unit. stormupdate reads
# it through [api] update_token_file = /etc/stormupdate/install/update-token
# (its registry entry); without the file it refuses update writes (501).
# The catalog token (#656, stormcentral#1094) lands in the same directory:
# install-config's stormupdate.catalogToken → catalog-token, read through
# [catalog] token_file = /etc/stormupdate/install/catalog-token (registry);
# without it the catalog is read with no bearer.
volume  stucfg      /state/config/stormupdate
spec    stormupdate
  domain    container
  root      stormu
  # First and read-only: binds go on in the order written, so health.d here and
  # requests below are bound read-write over it (#1719).
  mount     sturun /run/stormpump ro
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     stormudata /data/stormupdate
  mount     stormulogs /var/log/stormd
  # The running release's version (its manifest). Shared both ways, not read-only:
  # an update with no kernel change mounts the new release volume over this path
  # and the host sees it, so the node says N+1 with no reboot (#803, stormupdate#38).
  mount     sturel /etc/stormcos/release rshared
  # The root's mount list, and its data policies: which path a volume is mounted
  # at (stormupdate [in_place] mounts_file).
  mount     stublk /etc/stormblock ro
  # The node CA and its own ServiceAccount token (kube-system/stormupdate,
  # 99-stormupdate.yaml), read-only.
  mount     stormcertdata /data/stormcert ro
  # The engine's token (#104), for /api/v1/health and the pallet calls; the
  # destructive release verbs go as its ServiceAccount (stormupdate#12, #296).
  mount     sbrun /run/stormblock ro
  # Ordered reboots (stormpump#71): it writes `reason=…` to reboot here.
  # The bind is the permission; no other unit has it.
  mount     stureq /run/stormpump/requests
  # The update and catalog tokens, read-only: nothing else is in that
  # directory (#604, #656).
  mount     stucfg /etc/stormupdate/install ro
  # The golden gate's test goldens (stormupdate#4) mount an overlay over
  # /p/<component> that PID 1 must see at that component's next spawn: the
  # host's /p, shared both ways (stormpump#92, in the stormpump golden that
  # carries this unit).
  mount     stup /p rshared
  # NVMe/TCP to the forge for test goldens: /dev/nvme-fabrics and the
  # devices it creates.
  mount     studev /dev
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${STORMOPTIONS_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# stormoptions — the options operator (#346, #128, stormcos-options#4): the
# catalog and installer of the optional services. It applies the Option CRD,
# seeds the catalog (every option disabled) and starts an option's operator
# only when its Option says enabled. On the control plane.
volume  sopt      /pallets/stormoptions
volume  soptdata  /data/stormoptions
volume  soptlogs  /logs/stormoptions
volume  soptrel   /etc/stormcos/release
spec    stormoptions
  domain    container
  root      sopt
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     soptdata /var/lib/stormoptions
  mount     soptlogs /var/log/stormd
  # The node CA and its own token (kube-system/stormoptions, 98-stormoptions.yaml).
  mount     stormcertdata /data/stormcert ro
  # stormd's [api] pair and client CAs (#371).
  mount     sbrun /run/stormblock ro
  # The running release's manifest: an operator golden with a new digest is
  # rolled one option at a time (#138).
  # rslave: follows an in-place release switch (#803).
  mount     soptrel /etc/stormcos/release ro rslave
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${SECTIONSYSTEMS_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# sectionsystems — the node's own integrity check (#227, #49, sectionsystems#1):
# at boot and at random intervals it compares each running process's binary,
# and each golden it came from, with the release manifest, and reports (an
# Event on the Node, its history on its data volume). It never acts on what it
# finds: no reboot, quarantine or restart. On every node, as stormcluster.
volume  sects       /pallets/sectionsystems
volume  sectsdata   /data/sectionsystems
volume  sectslogs   /logs/sectionsystems
spec    sectionsystems
  domain    container
  root      sects
  mount     sphealth /run/stormpump/health.d
  # Host network: the engine on 127.0.0.1:9090, the apiserver for its Event.
  # Host PIDs: each process's binary through the host's /proc.
  profile   host
  share     uts pid
  mount     sectsdata /var/lib/sectionsystems
  mount     sectslogs /var/log/stormd
  # The engine's token (/run/stormblock/engine/api_token, its default
  # engine.token_file) and stormd's [api] pair (#371). Read-only, as for every
  # engine caller (#104). Its only engine writes are a read-only export of a
  # golden it hashes and that export's removal.
  mount     sbrun /run/stormblock ro
  # Each sealed golden through its read-only ublk export (/dev/ublkbN) ...
  mount     hostdev2 /dev
  # ... found from a process's file by /sys/dev/block/<maj>:<min>/uevent.
  mount     hostsys /sys ro
  # The release it checks against: manifest.json and version.
  # rslave: follows an in-place release switch (#803).
  mount     stormcosrel /etc/stormcos/release ro rslave
  # Tier-0: the node CA and its own token for the Event (kube.ca_file,
  # kube.token_file, 96-sectionsystems.yaml), and at /etc/stormcert the CA for
  # an https engine (engine.ca_file, #374, sectionsystems#12).
  mount     stormcertdata /data/stormcert ro
  mount     stormcertdata /etc/stormcert ro
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

if [ -n "${MINISMBD_BUILT:-}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# minismbd — read-only SMB for BMC virtual media (#364, minismbd): stormipmi
# allowlists a BMC and publishes an ISO through its loopback API (:8445), and
# the BMC mounts it over SMB on :445. On every SNO, beside stormipmi (#269):
# every SNO is the bastion. Its state (the allowlist and shares stormipmi
# added) is kept in its data volume, so a restart does not refuse a mounted
# BMC's reconnect (minismbd#13, #16).
volume  msmb      /pallets/minismbd
volume  msmbdata  /data/minismbd
volume  msmblogs  /logs/minismbd
spec    minismbd
  domain    container
  root      msmb
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     msmbdata /var/lib/minismbd
  mount     msmblogs /var/log/stormd
  # stormd's [api] pair and client CAs (#371).
  mount     stormcertdata /data/stormcert ro
  mount     sbrun /run/stormblock ro
  logs      combined
  mount     stormdbin /.stormd ro optional
  argv      /stormd
UNIT
fi

# What starts at boot, and what merely exists.
#
# stormdrive starts everywhere: a node's drives are worth watching whether or
# not the node is running a control plane, and on a storage node it is the
# point of the machine. stormstorage and the console follow the control plane —
# one instance decides for a fleet, and a console on every node is three
# consoles disagreeing.
# The metadata service starts everywhere a machine might run, which is
# everywhere: a guest asks *its own node* who it is, over a link-local
# address that means exactly that. A node whose guests cannot ask has guests
# with no hostname, no keys and no identity, and there is no cluster-wide
# instance of this to fall back to — by design. See `stormimds` above.
[ -n "${STORMIMDS_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormimds after=rustkube-apiserver
UNIT
[ -n "${STORMDRIVE_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

start   stormdrive after=rustkube-apiserver
UNIT
# stormcluster on every profile (#210): every node announces itself and any
# node can be the seed of a cluster.
[ -n "${STORMCLUSTER_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormcluster after=rustkube-apiserver
UNIT
# sectionsystems on every node (#227): every node checks itself.
[ -n "${SECTIONSYSTEMS_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   sectionsystems
UNIT
if [ "$PROFILE" = sno ]; then
    [ -n "${STORMSTORAGE_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
# Masters only (#354): one elected leader per cluster, and a worker has no local
# fastetcd or a pair from the cluster CA. An SNO is its own.
start   stormstorage roles=sno,master after=rustkube-apiserver
UNIT
    [ -n "${STORMCONSOLE_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormconsole after=rustkube-apiserver
UNIT
    [ -n "${CADVISOR_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   cadvisor after=rustkube-apiserver
UNIT
    [ -n "${IRONPROM_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   ironprom after=rustkube-apiserver
UNIT
    # The router follows the control plane: it serves what HTTPRoutes
    # declare, and the apiserver holding them is the thing sno starts.
    [ -n "${STORMLB_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormlb after=rustkube-apiserver
UNIT
    [ -n "${VMIMAGES_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   vmimages after=rustkube-apiserver
UNIT
    [ -n "${STORMVM_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormvm after=rustkube-apiserver
UNIT
    [ -n "${STORMRDP_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormrdp after=rustkube-apiserver
UNIT
    # The cluster updater on every node (#208): the agent for itself, the
    # controller on the Lease holder.
    [ -n "${STORMUPDATE_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormupdate
UNIT
    # The options operator, on the control plane (#346): the one optional-
    # services component every release starts; the operators it installs stay
    # carried and not started until an Option enables them.
    [ -n "${STORMOPTIONS_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormoptions                 roles=sno,master after=rustkube-apiserver
UNIT
    # Every SNO manages servers (#269, owner 2026-10-09): stormipmi on every
    # SNO, as forge is (stormblock#287). Idle with no BareMetalHosts. A node
    # that joins a cluster stops it (roles=sno); keeping it there while it
    # still holds BareMetalHosts is stormcluster's to decide.
    [ -n "${STORMIPMI_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   stormipmi                    roles=sno after=rustkube-apiserver
UNIT
    # BMC virtual media beside stormipmi, on every SNO (#364).
    [ -n "${MINISMBD_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   minismbd                     roles=sno after=rustkube-apiserver
UNIT
    # add-component: new start lines go above this line.
    #
    # A named insertion point, because the generator used to anchor on
    # whichever component happened to be last — `start stormlb\nUNIT\nfi` —
    # and adding `vmimages` after it moved the anchor, so the next component
    # could not be generated at all. Anchoring on a marker means adding a
    # component never breaks adding the one after it.
fi


# The manifest travels *in* the image.
#
# A node that cannot say what it is running is a node whose bug reports are
# guesses. This is the root filesystem, so /etc/stormcos/build-manifest.tsv is
# on every node, and `sha256sum` of any golden under /pallets can be checked
# against it from the node itself.
#
# This golden is built first, so what travels in it is the **binary** half of
# the manifest: every component, its digest and the commit it was built from.
# That is the half that failed today — the goldens were current and their
# contents were not — and it is the half a node can check for itself, since the
# binaries are what it is running. The golden digests are completed after this
# and land beside the image.
mkdir -p "$MNT/etc/stormcos"
cp "$MANIFEST" "$MNT/etc/stormcos/build-manifest.tsv" 2>/dev/null || true
seal "$MNT"
stamp_golden stormpump "$GOLDEN_KEY" "stormpump@$(SRCKEY_PREFIX=SRCPROV_ srckey stormpump | tr -d ' ')"
report stormpump
fi
fi   # wanted stormpump

# --------------------------------------------------------------- stormblock
#
# Static musl, so the container needs nothing but the binary — no loader, no
# libc, nothing to keep in step with it.
# Named whether or not this golden is built: the initramfs is built around it.
SB_STATIC="$(musl_bin "$STORMBLOCK_SRC" stormblock)"
if wanted stormblock; then
echo "== stormblock — the storage everything clones from =="
if [ ! -x "$SB_STATIC" ]; then
    echo "   MISSING: $SB_STATIC"
    echo "   build it: cargo build $(profile_flag "$STORMBLOCK_SRC") --target x86_64-unknown-linux-musl"
    exit 1
fi
GOLDEN_KEY="$(srckey stormblock)@48M@ro@$(recipe_at $LINENO)"
if ! golden_unchanged stormblock "$GOLDEN_KEY"; then
MNT=$(mkfs_golden stormblock 48M ro)
# The mount points the 00-stormblock unit binds over: stormpump mounts only
# onto a directory the image has (stormpump#102). etc/stormcert is tier-0 for
# the engine's Kubernetes review (#296); srv/registry is the node registry's
# data, read-only, for media and blob imports (#373).
mkdir -p "$MNT"/{usr/bin,etc/stormblock,etc/stormcert,srv/registry,data,dev,proc,sys,run/stormblock,tmp}
cp "$SB_STATIC" "$MNT/usr/bin/stormblock"
chmod 755 "$MNT/usr/bin/stormblock"

# A config, rather than the defaults.
#
# No [[drives]]: this engine is handed the slab by `adopt-ublk`, which opens
# the disk itself once the previous server has stood down. One slab holds
# every volume on this node — the goldens, their clones, and the data
# containers — so there is nothing a second disk would add.
#
# /data, not /var/lib/anything. Every container that keeps state gets one data
# container mounted at the same path, so nothing has to be special-cased.
#
# TLS on :9090 (#374, stormblock#203). The pair and CA are stormcert's, in tier-0,
# which the unit binds read-only at /etc/stormcert. The engine starts long before
# they exist: until then it serves plain, then HTTPS with no restart
# (stormblock#483). `optional` takes plain and TLS on one port while callers move
# one golden at a time (stormblock#525); stormblock_mgmt_plain_requests_total says
# who is left, and at none past boot this becomes `required` and the key goes.
# The boot port is plain for good: pre-boot firmware has no TLS (stormblock#524,
# the owner's option A), and it serves the boot verbs alone.
#
# Forge's CA and CRL (#497, stormblock#379/#453): stormcert-forge-trust keeps
# them in tier-0, and the engine takes each up when it appears (stormblock#483).
# Only CN stormcentral from forge's CA is admin here; with either file absent no
# forge certificate proves anything, which is every node today: forge's CRL
# reaches a node only with stormcert#124.
cat > "$MNT/etc/stormblock/stormblock.toml" << 'CONF'
[management]
listen_addr = "0.0.0.0:9090"
data_dir = "/data"
tls_cert = "/etc/stormcert/stormblock.crt"
tls_key = "/etc/stormcert/stormblock.key"
tls_client_ca = "/etc/stormcert/ca.crt"
tls_client_crl = "/etc/stormcert/crl/root.crl"
tls_mode = "optional"
boot_listen = "0.0.0.0:9089"
tls_admin_ca = "/etc/stormcert/forge-ca.crt"
tls_admin_crl = "/etc/stormcert/forge.crl"
tls_admin_subjects = ["stormcentral"]

# An optional kernel image from forge (#571, stormblock#383). The node's enrolled
# pair is forge-enroll's, on kept data (#486). Forge's engine serves its node CA's
# certificate, which is what apiserver-ca.crt holds, not the forge CA (stormcert#136).
# All absent until the node has enrolled, and the engine answers 409 until then.
[kernel]
client_cert = "/run/stormblock/system-data/identity/forge-node.crt.pem"
client_key = "/run/stormblock/system-data/identity/forge-node.key.pem"
forge_ca = "/run/stormblock/forge/apiserver-ca.crt"
CONF
seal "$MNT"
stamp_golden stormblock "$GOLDEN_KEY" "stormblock@$(SRCKEY_PREFIX=SRCPROV_ srckey stormblock | tr -d ' ')"
report stormblock
fi
fi   # wanted stormblock

# ----------------------------------------------------------------- registry
if wanted registry; then
echo "== registry — the digest of everything =="
REG_STATIC="$(musl_bin "$REGISTRY_SRC" sbregistry)"
if [ ! -x "$REG_STATIC" ]; then
    ( cd "$REGISTRY_SRC" && cargo build $(profile_flag "$REGISTRY_SRC") --quiet --locked --target x86_64-unknown-linux-musl )
fi
GOLDEN_KEY="$(srckey registry)@32M@ro@$(recipe_at $LINENO)"
if ! golden_unchanged registry "$GOLDEN_KEY"; then
MNT=$(mkfs_golden registry 32M ro)
mkdir -p "$MNT"/{usr/bin,etc/registry,data,dev,proc,sys,run,tmp}
cp "$REG_STATIC" "$MNT/usr/bin/registry"
chmod 755 "$MNT/usr/bin/registry"
# The CA bundle the registry needs to talk to anything over TLS. A scratch
# container has none, and the failure it produces otherwise is a certificate
# error that looks like a network problem.
if [ -f "$REGISTRY_SRC/ca-certificates.crt" ]; then
    mkdir -p "$MNT/etc/ssl/certs"
    cp "$REGISTRY_SRC/ca-certificates.crt" "$MNT/etc/ssl/certs/ca-certificates.crt"
fi
seal "$MNT"
# The repo and the full commit (#1474): `registry` is the component, and a
# short sha resolves to nothing for the compliance check
# (stormcentral-compliance-operations#196). The binaries' digest as before.
_regprov=$(SRCKEY_PREFIX=SRCPROV_ srckey registry | tr -d ' ')
stamp_golden registry "$GOLDEN_KEY" "stormblock-registry@${SRCFULL_registry:-unknown}:${_regprov#*:}"
report registry
fi
fi   # wanted registry

# ------------------------------------------------------------------- fedora
#
# A Fedora userland, no kernel — the node's login container. Installed from
# Fedora's own repositories by dnf into the golden itself (`--installroot`), in
# the build user's namespace as root, so owners and setuid bits come out as the
# packages declare them (the golden's mount is idmapped). No container image
# and no container runtime (owner, 2026-09-28: "lets get rid of podman").
#
# The platform's CLIs are not in here: the `fedora` golden below is this one
# plus their goldens, so a new `sc` or stormblock never rebuilds the userland.
# The Fedora release of the node's userland (fedora-base, fips-base): the
# release the kernel set, qemu and passt are from, and the build VMs run (#685:
# irondirectory's daemons are built on the box and link fips-base's glibc and
# OpenSSL, so the two must be one release). FEDORA_RELEASE=<n> stages another.
FEDORA_RELEASE="${FEDORA_RELEASE:-44}"
# Fedora's own repositories for that release, not the build host's (#685): a
# stage on a box whose repo files point elsewhere installed fc45 packages under
# --releasever 43 and ran the image out of inodes. Only fedora + updates, each
# verified with the release's own key from the host's fedora-gpg-keys.
# Exactly two repositories for the release, by --repofrompath + --repo, as the
# kernel fetch does: --repo makes dnf use only those, whatever the box has.
# A reposdir of our own was not enough (#916): on the platform's stage host,
# with --use-host-config, its own repositories still won and installed fc45.
# Signed by the release's key from the box's fedora-gpg-keys.
fedora_repo_args() {   # [arch] (default this box's; #1489)
    local r=$FEDORA_RELEASE a key
    a=${1:-$(uname -m)}
    key="/etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-$r-$a"
    [ -s "$key" ] || { echo "   no Fedora $r key on this box ($key, fedora-gpg-keys)" >&2; return 1; }
    FEDORA_REPO_ARGS=(
        "--repofrompath=stormcos-fedora,https://download.fedoraproject.org/pub/fedora/linux/releases/$r/Everything/$a/os/"
        "--repofrompath=stormcos-updates,https://download.fedoraproject.org/pub/fedora/linux/updates/$r/Everything/$a/"
        --repo=stormcos-fedora --repo=stormcos-updates
        # Fedora's metalink as well (#968): the bare redirector sends every
        # request to a random mirror, so metadata from a current one and a
        # package from a lagging one 404'd, and with one URL dnf had nothing
        # to fail over to ("All mirrors were tried", 2026-11-16, four stages
        # in a row). The metalink lists mirrors that carry this repomd.
        "--setopt=stormcos-fedora.metalink=https://mirrors.fedoraproject.org/metalink?repo=fedora-$r&arch=$a"
        "--setopt=stormcos-updates.metalink=https://mirrors.fedoraproject.org/metalink?repo=updates-released-f$r&arch=$a"
        --setopt=stormcos-fedora.gpgcheck=1 "--setopt=stormcos-fedora.gpgkey=file://$key"
        --setopt=stormcos-updates.gpgcheck=1 "--setopt=stormcos-updates.gpgkey=file://$key"
    )
}
# No package in <root> is from a release newer than $FEDORA_RELEASE (#685: a
# box's own repositories installed fc45 under --releasever 43). An *older*
# tag is normal: a release carries every package not rebuilt since, under its
# old dist tag (#916: Fedora 45 ships jsoncpp-1.9.6-3.fc44, which mstflint
# needs), and fedora_repo_args' --repo already keeps out every other repo.
fedora_release_only() { # <root> <what>
    local newer
    newer=$(rpm --root "$1" -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}\n' 2>/dev/null \
        | awk -v r="$FEDORA_RELEASE" 'match($0, /\.fc[0-9]+/) { n = substr($0, RSTART + 3, RLENGTH - 3) + 0; if (n > r) print }' | head -5)
    [ -z "$newer" ] || { echo "   $2: packages from a newer Fedora release than $FEDORA_RELEASE: $newer" >&2; return 1; }
}
# kmod, pciutils and ethtool because this is the container you get into when
# hardware has not come up, and without them the questions you need to ask
# cannot be asked: `lsmod` to see whether a driver loaded, `lspci` to see
# whether the card is even present, `ethtool` to see whether the link is up.
# A Mellanox card that produced no interface was diagnosed by reading
# /proc/modules and /sys by hand, which is not a debugging story anyone
# should have to repeat on a console over SOL.
#
# **The control container** (#968, owner 2026-11-15: "a maint / control
# container"): where `ssh root@<node>` lands, for whoever has to maintain the
# hardware. The drives (lsscsi, sg3_utils, smartmontools, nvme-cli), the BMC
# (ipmitool), Mellanox firmware (mstflint: mstflint, mstfwmanager, mstconfig,
# mstfwreset, mstlink), USB (usbutils), and python3 beside bash for scripts and
# vendor installers. **No dnf5**: nothing is installed on a node (principle 5),
# so a package manager in the image is only attack surface and size.
# glibc-minimal-langpack by name, or the C library's dependency is met with a
# full set of locales. The golden is still called fedora-base/fedora: the
# platform stages, gates and checks it by that name.
FEDORA_PACKAGES="fedora-release glibc-minimal-langpack bash coreutils findutils grep sed gawk \
    tar gzip xz util-linux shadow-utils less hostname which ncurses vim-minimal \
    openssh-server openssh-clients iproute iputils curl procps-ng kmod pciutils \
    usbutils ethtool net-tools lsscsi sg3_utils smartmontools nvme-cli ipmitool \
    mstflint python3 ktls-utils"
if wanted fedora-base; then
echo "== fedora-base — a Fedora userland, no kernel =="
# A way in that is not the console.
#
# Every diagnosis today went through a serial console, and a serial console is
# the one channel that stops working exactly when something is wrong with it —
# it blocks when nothing is draining it, and then the shell behind it blocks
# too. ssh does not share that failure: it is a socket, the node already has an
# address by the time containers start, and it fails loudly rather than
# silently.
#
# The keys are the build host's own. Whoever can build the image can get into
# what they built, and no key material is invented or stored in the repo.
SSH_KEYS="${SSH_PUBKEY_FILE:-$HOME/.ssh/authorized_keys}"
if [ ! -s "$SSH_KEYS" ]; then
    echo "   WARNING: no authorized_keys at $SSH_KEYS — the node will have no way in"
    echo "            but the console. Set SSH_PUBKEY_FILE to a file of public keys."
    : > "$TMPDIR/sc-empty-keys"; SSH_KEYS="$TMPDIR/sc-empty-keys"
fi

# The release, the package set, the keys and this recipe. Package versions are
# whatever Fedora's repositories hold when it is built: this golden is rebuilt
# when one of these changes, and reused otherwise.
GOLDEN_KEY="fedora $FEDORA_RELEASE packages $(printf '%s' "$FEDORA_PACKAGES" | tr -s ' \n' ' ' | sha256sum | cut -c1-16) keys $(sha256sum < "$SSH_KEYS" | cut -c1-16)@$(recipe_at $LINENO)"
# fedora (below) is a clone of this; its key names this one's, so a new
# fedora-base (a package, a key, a console script) is a new fedora too (#218:
# console-vt was in a new fedora-base and fedora came back "unchanged").
FEDORA_BASE_KEY="$GOLDEN_KEY"
if ! golden_unchanged fedora-base "$GOLDEN_KEY"; then
# 768M for its inodes, not its bytes (#916): the platform's volume has one
# inode per 16 KiB, and the control container's tree on Fedora 45 needs
# about 34500. 384M gave 32768, and dnf refused ("needs 1687 more inodes").
# Thin, so the room costs nothing; stage-build checks the count against it.
MNT=$(mkfs_golden fedora-base 768M ro)
# The host's dnf, its own state kept off the host: cache and persistdir on the
# build's drive, and no countme (the host's /var/lib/dnf is not ours to write).
# --use-host-config for the box's dnf settings; the repositories are only
# fedora_repo_args' two (#685, #916).
FEDORA_DNF="${TMPDIR:-/tmp}/fedora-dnf"
mkdir -p "$FEDORA_DNF/cache" "$FEDORA_DNF/persist"
fedora_repo_args || exit 1
# What dnf's own space check will read (#916: the platform's stages fail with
# "needs N more inodes on the / filesystem").
echo "  release:     Fedora $FEDORA_RELEASE"
echo "  target:      $(df -Pi "$MNT" 2>/dev/null | awk 'NR == 2 { print $2 " inodes, " $4 " free" }'), $(df -Pm "$MNT" 2>/dev/null | awk 'NR == 2 { print $2 " MiB, " $4 " free" }')"
# shellcheck disable=SC2086
dnf5 -y -q --installroot="$MNT" --releasever="$FEDORA_RELEASE" --use-host-config \
     "${FEDORA_REPO_ARGS[@]}" \
     --setopt=install_weak_deps=False --setopt=countme=0 --setopt=tsflags=nodocs \
     --setopt=cachedir="$FEDORA_DNF/cache" --setopt=persistdir="$FEDORA_DNF/persist" \
     install $FEDORA_PACKAGES > "$FEDORA_DNF/dnf.log" 2>&1 || {
    tail -20 "$FEDORA_DNF/dnf.log" >&2
    echo "   fedora: dnf could not install the userland" >&2; exit 1; }
# What a package manager leaves behind that is not the system: its caches and
# logs, and the rpm database's lock and temp files.
rm -rf "$MNT/var/cache/dnf" "$MNT/var/cache/libdnf5" "$MNT/var/log/dnf5.log"* "$MNT/var/lib/dnf" 2>/dev/null
rm -rf "$FEDORA_DNF"
fedora_release_only "$MNT" fedora-base || exit 1
# Smaller (#968): no manuals, no translations, no locales but C.UTF-8. The
# licences stay (/usr/share/licenses): they are what the packages ship under.
# The rpm database stays too, as the record of what is in here.
rm -rf "$MNT"/usr/share/{doc,man,info,gtk-doc} "$MNT"/usr/share/locale/* 2>/dev/null
find "$MNT/usr/lib/locale" -mindepth 1 -maxdepth 1 ! -name 'C.utf8' -exec rm -rf {} + 2>/dev/null
rm -f "$MNT/usr/lib/locale/locale-archive"*
# What nothing on a node reads: debug-id links, the leap-second zone copies,
# Python's own test suite, IDLE, Tk and the bundled pip wheels, and compiled
# bytecode, which Python remakes on first import (this root is writable).
# hwdata's vendor registries (#823): the IEEE OUI and IAB lists, which nothing
# on a node reads. pci.ids and usb.ids stay (lspci, lsusb).
rm -f "$MNT"/usr/share/hwdata/oui.txt "$MNT"/usr/share/hwdata/iab.txt
rm -rf "$MNT/usr/lib/.build-id" "$MNT/usr/share/zoneinfo/right" "$MNT/usr/share/zoneinfo/posix" \
       "$MNT/usr/share/python-wheels" 2>/dev/null
for py in "$MNT"/usr/lib64/python3.* "$MNT"/usr/lib/python3.*; do
    [ -d "$py" ] || continue
    rm -rf "$py"/test "$py"/idlelib "$py"/tkinter "$py"/turtledemo "$py"/ensurepip
done
find "$MNT/usr" -depth -type d -name __pycache__ -exec rm -rf {} + 2>/dev/null
# No package manager in the finished image, whatever pulled one in.
for pm in dnf dnf5 dnf-3 yum microdnf; do
    if [ -e "$MNT/usr/bin/$pm" ] || [ -L "$MNT/usr/bin/$pm" ]; then
        echo "   fedora-base: $pm is in the control container; nothing installs on a node (#968)" >&2; exit 1
    fi
done
# **No host keys in the golden** (#1485, finding e59ffd125534): a key here is
# every node's identity at once. sshd-unit makes each node's own on first start,
# kept in control-data. Whatever the packages left is removed.
rm -f "$MNT"/etc/ssh/ssh_host_*
mkdir -p "$MNT/usr/local/bin" "$MNT/usr/local/sbin"
echo "  packages:    $(printf '%s' "$FEDORA_PACKAGES" | wc -w) asked, $(ls "$MNT/usr/lib/sysimage/rpm" >/dev/null 2>&1 && rpm --root "$MNT" -qa 2>/dev/null | wc -l) installed"
echo "  size:        $(du -sm "$MNT" | cut -f1) MiB (the control container's userland, #968)"
echo "  files:       $(find "$MNT" -xdev | wc -l) inodes in use by the tree (#916)"
# The five largest packages, at every build (#968: 226 MiB accepted; growth
# shows here first). rpm's recorded installed size, not what stripping left.
rpm --root "$MNT" -qa --qf '%{SIZE}\t%{NAME}\n' 2>/dev/null | sort -rn | awk 'NR <= 5 { printf "  largest:     %6d KiB  %s\n", $1 / 1024, $2 }' || true

# sshd, configured for a node rather than a workstation: keys only, no PAM
# stack to consult (a container has none), and root, because the only account
# on a node is the node.
mkdir -p "$MNT/root/.ssh" "$MNT/run/sshd" "$MNT/var/empty/sshd"
chmod 700 "$MNT/root/.ssh"
cat "$SSH_KEYS" > "$MNT/root/.ssh/authorized_keys"
chmod 600 "$MNT/root/.ssh/authorized_keys"
# The same keys at a path outside /root, which is what sshd reads (#968):
# the control container's /root is on kept data, so a key file there would
# outlive the image and let in keys the ssh-keys report never listed.
# /root/.ssh/authorized_keys stays for the older reporter.
install -m 0644 "$SSH_KEYS" "$MNT/etc/ssh/stormcos_authorized_keys"
# Fedora ships root *locked* — `root:!locked:` in /etc/shadow — and this sshd
# is a PAM build (it always uses PAM; `UsePAM no` was warned about on every
# login and ignored, so it is gone, #549), so it
# refuses the account before ever looking at a key: "User root not allowed
# because account is locked", and the client sees only "Permission denied".
# `*` is the unlocked-but-unusable password: key logins work, password logins
# cannot, which is exactly what the config above promises.
sed -i 's/^root:[^:]*:/root:*:/' "$MNT/etc/shadow"
cat > "$MNT/etc/ssh/sshd_config.d/10-stormcos.conf" << 'SSHD'
PermitRootLogin prohibit-password
# The build's keys, and the install-config's sshKey as stormpump applied it on
# first boot (#82, #256). A missing second file is not an error to sshd.
# Absolute, never ~/.ssh: /root is kept data in the control container (#968).
AuthorizedKeysFile /etc/ssh/stormcos_authorized_keys /state/config/ssh/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
PrintMotd no
SSHD
echo "  ssh:         $(grep -c . "$SSH_KEYS") key(s) from $SSH_KEYS"

# tlshd, the kernel's TLS handshake agent, for RPC-over-TLS NFS mounts
# (#519, xprtsec=tls): the kernel hands it a socket, it does the handshake and
# gives the socket back with kTLS on. As a client it trusts the node CA, which
# signs the nextnfs servers' stormcert certificates (nextnfs-operator#5). Run
# by boot.d 20-fedora `tlshd`, with tier-0 mounted read-only.
cat > "$MNT/etc/tlshd.conf" << 'TLSHD'
[debug]
loglevel=0
tls=0
nl=0

[authenticate.client]
x509.truststore=/data/stormcert/ca.crt
TLSHD

# The screens on the VGA console, tty1-tty4 (#218, stormpump#81/#87; owner
# 2026-10-09: (A)). Each shows the node's banner, which PID 1 keeps in
# /run/stormpump/issue (hostname, release, links and addresses, the console
# URL), redrawn when it changes, and says how to get in; nobody types here.
# **Banner only**: a shell on a VGA console is an engineering/debug capability,
# gated by the tainted debug mode (stormcluster#44) and read from the node's
# kept config, never a kernel command-line flag (#456): #513. One per VT,
# `tty ttyN` in boot.d 20-fedora.
cat > "$MNT/usr/local/bin/console-vt" << 'VT'
#!/bin/bash
# The paths are variables so deploy/test/console-vt.sh can run it.
tty="${1:?usage: console-vt ttyN}"
issue="${CONSOLE_VT_ISSUE:-/run/stormpump-host/issue}"
last=
while :; do
    cur=$(cat "$issue" 2>/dev/null)
    if [ "$cur" != "$last" ]; then
        printf '\033[H\033[2J%s\n\nNo console login on this screen: use the console at :9094, or sc.\n' \
            "${cur:-$(hostname)}"
        last=$cur
    fi
    [ -n "${CONSOLE_VT_ONCE:-}" ] && exit 0
    sleep 5
done
VT
chmod 755 "$MNT/usr/local/bin/console-vt"

# What the console container runs: ssh first, so a node that boots is
# reachable whether or not anyone is watching the console, then the getty.
cat > "$MNT/usr/local/bin/console-login" << 'LOGIN'
#!/bin/sh
# No sshd here (#547). sshd is boot.d 20-fedora's own unit (#521), which PID 1
# restarts. This script used to start one too, unless STORMCOS_SSHD_UNIT said
# not to. On pvetest2's 12.16-flowsdn second boot the two started at the same
# instant: both bound :22 (SO_REUSEADDR), this one listened first, and the
# unit's failed at listen() ("listen on [0.0.0.0]:22: Address already in use")
# and then at bind every 10 s for the rest of the run, while an sshd nothing
# supervised served the logins. Every stormpump since 12.15 carries the unit,
# so there is one sshd and it is PID 1's.

# Respawned, not exec'd. agetty runs the login program and *is replaced by it*,
# so when the shell exits, agetty is gone too. With `exec` that shell was this
# container's PID 1, so logging out took the container down and the console
# with it — `exit` and Ctrl-D appeared to hang the session, and on a machine
# reached over iDRAC SOL there is nothing else to fall back to.
#
# Looping here is what every init does for a getty, and it is why a real
# console gives you a fresh `login:` when you log out rather than silence.
#
# On the *real* terminal, not on /dev/console.
#
# /dev/console is whichever device the kernel command line named last, and it
# is not a terminal in its own right — a login shell on it can read EOF and
# exit for reasons that have nothing to do with anyone logging out. When the
# serial line became /dev/console the getty began respawning every ten
# seconds, printing a banner and an automatic login each time into the one log
# a headless node has. `/sys/class/tty/console/active` names the devices behind
# it, last one first in precedence, which is the device to open.
# /sys first, then the command line. This runs inside a container, and the
# container has /proc but not /sys/class — so the /sys lookup silently fell
# back to `console` and the loop carried on exactly as before. The banner said
# so: agetty prints the tty it opened, and it kept printing `(console)`.
# **Every** console, not the last one.
#
# `/sys/class/tty/console/active` reads `tty0 ttyS0` on this hardware: the
# kernel registered both, and taking `$NF` put the only login on the serial
# line. So the machine's own screen — and the iDRAC virtual console, which is
# that screen — showed kernel messages up to the last one the kernel printed
# and then nothing, for the life of the boot. It looks exactly like a hang at
# whatever that message happened to be; here it was
#
#     ee1004 1-0051: 512 byte EE1004-compliant SPD EEPROM, read-only
#
# and the node was up and serving. Everything after `switch_root` goes to
# `/dev/console`, which is the *last* `console=` on the command line, so a
# second console with no getty on it is a screen that can never show anything
# again.
TTYS=$(cat /sys/class/tty/console/active 2>/dev/null)
TTY=$(printf '%s' "$TTYS" | awk '{ print $NF }')
if [ -z "$TTY" ] || [ ! -e "/dev/$TTY" ]; then
    # The last console= on the command line is the one the kernel made
    # /dev/console, which is the device to open.
    TTY=$(tr ' ' '\n' < /proc/cmdline 2>/dev/null | grep '^console=' | tail -1 \
          | sed 's/^console=//; s/,.*//')
fi
# The device node, if the container's /dev does not carry it.
#
# A container gets a minimal /dev, and the serial port is not in it — so even
# with the right name in hand there was nothing to open and this fell back to
# /dev/console again. The major/minor for ttyS0..3 is 4:64+n, which is fixed
# and has been since before any of this existed.
# The device node, for each of them. `tty0` is 4:0 and the virtual terminals
# follow it; `ttyS0..3` is 4:64+n. Both are fixed and always have been.
tty_node() {
    [ -e "/dev/$1" ] && return 0
    case "$1" in
        ttyS[0-3]) mknod "/dev/$1" c 4 $(( 64 + ${1#ttyS} )) 2>/dev/null || true ;;
        tty[0-9]|tty[1-5][0-9]|tty6[0-3]) mknod "/dev/$1" c 4 "${1#tty}" 2>/dev/null || true ;;
    esac
    [ -e "/dev/$1" ]
}
tty_node "$TTY"
[ -n "$TTY" ] && [ -e "/dev/$TTY" ] || TTY=console

# The others get a login of their own, in the background. The last console is
# kept in the foreground because this script *is* the service: it has to stay
# in the foreground to stay running, and a node whose console unit exited has
# no way back in at all.
OTHERS=""
for t in $TTYS; do
    [ "$t" = "$TTY" ] && continue
    tty_node "$t" || continue
    OTHERS="$OTHERS $t"
done
echo "console: login on /dev/$TTY${OTHERS:+, and on$OTHERS}" >&2

# The sleep is a guard, not a delay anyone waits for: if agetty cannot open the
# terminal it returns immediately, and without this the loop is a spin that
# takes the node's console and a core with it.
#
# It backs off when the session did not last, because a console that cannot
# hold a shell is a console that will otherwise fill the log with the evidence
# and bury whatever else the node was trying to say. Two seconds is the test:
# a person logging out took longer than that.
# One supervision loop, run once per console.
getty_loop() {
    local tty="$1" BACKOFF=0 START
    while :; do
    START=$(cut -d. -f1 /proc/uptime)
    # `-L`: do not wait for, or act on, carrier detect.
    #
    # This is a BMC serial line, not a modem. iDRAC's serial-over-LAN toggles
    # DCD as its own session comes and goes, and agetty reads that as the line
    # hanging up: it sends the shell a HUP and exits, the loop starts another,
    # and the console fills with banners and automatic logins every twenty
    # seconds. Nothing was wrong with the shell or the device — the getty was
    # being told, repeatedly, that someone had hung up the phone.
    /sbin/agetty -L --noclear --autologin root \
        --login-program /bin/bash --login-options -l "$tty" 115200 vt100
    if [ $(( $(cut -d. -f1 /proc/uptime) - START )) -lt 2 ]; then
        BACKOFF=$(( BACKOFF < 30 ? BACKOFF + 5 : 30 ))
        [ "$BACKOFF" = 5 ] && echo "console: the login on $tty is not staying up; backing off" >&2
        sleep "$BACKOFF"
    else
        BACKOFF=0
        sleep 0.2
    fi
    done
}

# **No shell on a console unless somebody asked for one.**
#
# `agetty --autologin root --login-program /bin/bash` is an unauthenticated
# root shell on whatever console is attached, and there is no version of it
# that asks for a password: this image has no PAM stack and no shadow entry —
# root's password field is `*`, which is locked — so `login` has nothing to
# authenticate against. The shell either exists unauthenticated or it does not
# exist, and on a node that is meant to be secure it does not.
#
# It was tolerable while the only console was a serial line behind a BMC,
# because iDRAC access is already root-equivalent — it can power-cycle the
# machine and boot it into anything. It stopped being tolerable the moment the
# same shell appeared on the VGA port, which is a socket on the front of the
# machine rather than a credential on a management network.
#
# The console still shows everything the boot prints: that goes to
# /dev/console and needs no getty at all. What it no longer offers is a way to
# type at it.
#
# Break-glass stays possible and has to be asked for, per boot, by name — the
# same shape as `rd.stormblock.wipe` and `assimilate=force`. The command line
# is a pallet member, so a node running with this on says so in a place that
# can be read back and audited.
case " $(cat /proc/cmdline 2>/dev/null) " in
    *" stormcos.console=shell "*) ;;
    *)
        echo "console: read-only; no login shell (pass stormcos.console=shell to get one)" >&2
        # Nothing to supervise, but this script is the service and a service
        # that exits is a service stormpump restarts forever.
        while :; do sleep 3600; done
        ;;
esac
echo "console: stormcos.console=shell — UNAUTHENTICATED root shell on $TTY${OTHERS:+ and$OTHERS}" >&2

for t in $OTHERS; do
    getty_loop "$t" &
done
getty_loop "$TTY"
LOGIN
chmod 755 "$MNT/usr/local/bin/console-login"

# reboot, poweroff, halt, shutdown — the commands an operator actually types.
#
# Not an emulation of systemd. `reboot` on Fedora is a symlink to systemctl,
# which asks systemd over D-Bus; implementing D-Bus and org.freedesktop.systemd1
# inside PID 1 would be a large surface in the one process that must not crash,
# to support one verb. The init signal contract is older, smaller, and already
# implemented: stormpump reads signals through signalfd and maps SIGHUP to
# reboot and SIGTERM to power off, stopping containers and letting the engine
# flush before it calls reboot(2).
#
# So the whole of this is: send the right signal to PID 1. It works because the
# fedora spec has `share pid`, which puts stormpump at PID 1 in here too.
#
# Written out rather than aliased so that `which reboot` answers, scripts find
# them on PATH, and someone reading the file can see exactly what happens.
for verb in reboot poweroff halt shutdown; do
    cat > "$MNT/usr/local/bin/$verb" << 'CTL'
#!/bin/sh
# Ask PID 1 to bring the machine down. See /usr/local/bin/README-shutdown.
self=$(basename "$0")
sig=HUP        # SIGHUP: reboot
what=reboot

case "$self" in
    poweroff|halt) sig=TERM; what="power off" ;;
esac

# shutdown(8) argument forms people actually type. A delay is refused rather
# than ignored: silently rebooting immediately when someone asked for +5 is
# worse than saying it is not supported.
if [ "$self" = shutdown ]; then
    sig=TERM; what="power off"
    for a in "$@"; do
        case "$a" in
            -r|--reboot)  sig=HUP;  what=reboot ;;
            -h|-P|--poweroff|--halt) sig=TERM; what="power off" ;;
            now|-f|--force|-t*) ;;
            +*|[0-9]*:[0-9]*)
                echo "shutdown: a scheduled time is not supported here; use 'now'" >&2
                exit 1 ;;
            -c|--cancel)
                echo "shutdown: nothing is scheduled, so there is nothing to cancel" >&2
                exit 1 ;;
            -k) echo "shutdown: -k (warn only) is not supported" >&2; exit 1 ;;
            *) echo "shutdown: unrecognised argument '$a'" >&2; exit 1 ;;
        esac
    done
fi

# PID 1 must be stormpump. If this container were started without `share pid`
# the 1 in here would be console-login, and signalling it would kill the
# console while the machine kept running — so check rather than assume.
if [ ! -r /proc/1/comm ]; then
    echo "$self: cannot read /proc/1 — is /proc mounted?" >&2
    exit 1
fi
init=$(cat /proc/1/comm)
case "$init" in
    stormpump) ;;
    *)
        echo "$self: PID 1 here is '$init', not stormpump — this container is not" >&2
        echo "        sharing the host PID namespace, so there is nothing to ask." >&2
        echo "        Out of band: 'racadm serveraction powercycle', or as a last" >&2
        echo "        resort: echo s > /proc/sysrq-trigger; echo u > ...; echo b > ..." >&2
        exit 1 ;;
esac

echo "$self: asking stormpump (PID 1) to $what — containers are stopped and the"
echo "$self: storage engine flushed first, so this is not immediate."
kill -"$sig" 1
CTL
    chmod 755 "$MNT/usr/local/bin/$verb"
done

cat > "$MNT/usr/local/bin/README-shutdown" << 'DOC'
reboot / poweroff / halt / shutdown

These signal PID 1 (stormpump), which stops the containers, lets the storage
engine flush, unmounts, and then calls reboot(2). That ordering is the reason
they exist: `echo b > /proc/sysrq-trigger` resets the machine immediately and
skips all of it.

  reboot            SIGHUP  to PID 1
  poweroff, halt    SIGTERM to PID 1
  shutdown -r now   SIGHUP
  shutdown -h now   SIGTERM

A scheduled time (`shutdown -h +5`) is refused rather than silently treated as
`now`. There is no shutdown scheduler here to cancel.
DOC
chmod 644 "$MNT/usr/local/bin/README-shutdown"
# A container needs these to exist even though nothing mounts them here, plus
# the mount point for the node's logs.
mkdir -p "$MNT"/{dev,proc,sys,run,var/log/stormpump,var/log/pods,usr/local/bin}
# The control container's kept directory for scripts and firmware images
# (#968), bound from control-data by sshd-unit (boot.d 20-fedora `sshd`).
mkdir -p "$MNT/maint"

# A console probe, for when the shell on the console will not answer.
#
# A shell that echoes and runs nothing has several possible causes and they
# look identical from the far end of a serial line: input not arriving,
# the terminal not being this workload's, or the shell itself blocked. This
# reads lines and echoes them back with no terminal handling, no job control
# and no readline, so an answer means the path is sound and the shell is the
# problem, and silence means it never was.
cat > "$MNT/usr/local/bin/console-probe" << 'PROBE'
#!/bin/sh
echo "CONSOLE-PROBE-READY pid $$"
while IFS= read -r line; do
    echo "CONSOLE-PROBE-GOT: $line"
done
echo "CONSOLE-PROBE-EOF"
PROBE
chmod 755 "$MNT/usr/local/bin/console-probe"

# `sc` configured for this node on first login (stormcos#60).
#
# Before this, `sc` in here had no config and nothing to authenticate with:
# the apiserver is TLS on :6443 with a certificate from the node's own CA, and
# only the `sno` test profile lets anyone in anonymously. So the platform's
# client was on every node and could not ask the node anything.
#
# stormcert mints a token for kube-system/node-admin (bound to cluster-admin by
# rustkube) beside the CA, and the fedora unit mounts that directory read-only.
# This writes the context from them. At login rather than at container start,
# because the container starts before the apiserver and stormcert have run: on
# a first boot the token does not exist yet, and a login that finds it missing
# writes nothing and tries again next time.
#
# Only if absent. A config someone has changed — another cluster added, a
# different context made current — is theirs, and is never rewritten.
#
# The token is copied into ~/.sc/config.toml (0600, in a 0700 directory),
# because a token *value* is what `sc` reads. It stays on the node: this
# container's root is a volume on the node's own disk.
cat > "$MNT/etc/profile.d/sc.sh" << 'PROFILE'
# Configure `sc` for this node, once (stormcos#60). Sourced: no exit, no set -e.
# The control container's /root is kept data (#968), so a config this wrote
# can outlive the token in it: one that still carries the marker line and
# holds another token is rewritten. Remove the marker to keep a config as is.
__sc_cfg="${HOME:-}/.sc/config.toml"
__sc_marker='# written by /etc/profile.d/sc.sh for this node; delete this line to keep your edits'
if [ -n "${HOME:-}" ] && [ -r /data/stormcert/node-admin.token ] && [ -r /data/stormcert/ca.crt ]; then
    __sc_token=$(tr -d ' \t\r\n' < /data/stormcert/node-admin.token 2>/dev/null)
    __sc_write=
    if [ ! -e "$__sc_cfg" ]; then
        __sc_write=1
    elif grep -qxF "$__sc_marker" "$__sc_cfg" 2>/dev/null \
        && ! grep -qxF "token = \"$__sc_token\"" "$__sc_cfg" 2>/dev/null; then
        __sc_write=1
    fi
    # A JWT is base64url and dots. Anything else is not a token, and must not
    # be pasted into a TOML string where a quote would end it.
    case "$__sc_write:$__sc_token" in
        :* | 1: | 1:*[!A-Za-z0-9._-]*) ;;
        *)
            ( umask 077
              mkdir -p "$HOME/.sc" && chmod 700 "$HOME/.sc" \
              && printf '%s\n' \
                  "$__sc_marker" \
                  'current = "node"' \
                  '' \
                  '[[cluster]]' \
                  'name = "node"' \
                  'server = "https://127.0.0.1:6443"' \
                  "token = \"$__sc_token\"" \
                  'namespace = "default"' \
                  'ca = "/data/stormcert/ca.crt"' \
                  > "$HOME/.sc/config.toml.new" \
              && mv -f "$HOME/.sc/config.toml.new" "$HOME/.sc/config.toml" ) 2>/dev/null
            ;;
    esac
    unset __sc_token __sc_write
fi
unset __sc_cfg __sc_marker
PROFILE
chmod 644 "$MNT/etc/profile.d/sc.sh"

# (The console probe stays; the login script is written with sshd, above.)
seal "$MNT"
golden_source fedora-base "fedora $FEDORA_RELEASE, $(printf '%s' "$FEDORA_PACKAGES" | wc -w) packages via dnf"
stamp_golden fedora-base "$GOLDEN_KEY"
report fedora-base
fi
fi   # wanted fedora-base

# ------------------------------------------------------------------ fedora
#
# The login container as a node gets it: a copy-on-write **clone** of
# fedora-base with the platform's own command line — stormblock, sbregistry,
# stormdrive and sc — added from their goldens, sealed as a new golden (owner,
# 2026-09-28: "clone it, and then make it a new golden"). Nothing is compiled,
# installed or copied but those four files: the platform clones fedora-base
# for the output, and mounts the CLI goldens read-only in $STAGE_IN. A new CLI
# golden is a new fedora in seconds; fedora-base is built once and reused.
#
# The console needs them: without these it can inspect Linux but not the node
# — no way to ask which pallet is active, what the slab holds, whether a volume
# is mapped, what the registry has, or which pods run here. The static builds,
# because this container has its own root and does not share the host's
# libraries.
FEDORA_CLIS="sc:sc/bin/sc"
# The other three are links into the node's own images (#823), mounted by the
# units that run in this root (20-fedora: fedclisb, fedclireg, fedclisd). The
# binaries are those images' own, so the console runs the release's engine CLI
# and never a second copy of it.
FEDORA_LINKS="stormblock:/opt/stormcos/cli/stormblock/usr/bin/stormblock sbregistry:/opt/stormcos/cli/registry/usr/bin/registry stormdrive:/opt/stormcos/cli/stormdrive/usr/sbin/stormdrive"
if wanted fedora; then
echo "== fedora — fedora-base plus the platform's CLIs =="
[ -n "$STAGE_DIR" ] && [ -n "$STAGE_IN" ] || {
    echo "   fedora is a clone of fedora-base plus the CLI goldens, which only the" >&2
    echo "   platform provides (stormcentral: stage fedora)" >&2; exit 1; }
# Which fedora-base it clones, by that recipe's hash (recipe_at the line that
# sets FEDORA_BASE_KEY): known whether or not fedora-base is in this run.
FEDORA_KEY="base clone of $(recipe_at "$(grep -n '^FEDORA_BASE_KEY=' "$0" | cut -d: -f1)")"
for tool in $FEDORA_CLIS; do
    bin="$STAGE_IN/${tool#*:}"
    [ -x "$bin" ] || { echo "   fedora: no ${tool%%:*} at $bin" >&2; exit 1; }
    FEDORA_KEY="$FEDORA_KEY ${tool%%:*} $(sha256sum "$bin" | cut -c1-16)"
done
GOLDEN_KEY="$FEDORA_KEY@$(recipe_at $LINENO)"
if ! golden_unchanged fedora "$GOLDEN_KEY"; then
MNT=$(clone_golden fedora 832M fedora-base) || exit 1   # its base plus the CLIs (#916)
[ -d "$MNT/usr/local/bin" ] || { echo "   fedora: the clone is not fedora-base" >&2; exit 1; }
# Host keys its base carries (#1739): golden-fedora-base-247cb4fee033 (stormcos
# 2cfc6618a987, 2026-11-16) predates #1485's removal, and fedora-base is built
# once and reused, so every fedora since cloned the build VM's keys. Removed
# here whatever the base is; seal refuses a golden that still has one.
if ls "$MNT"/etc/ssh/ssh_host_* > /dev/null 2>&1; then
    echo "  host keys:   removed from the clone, its fedora-base carried them: $(cd "$MNT" && ls etc/ssh/ssh_host_* | tr '\n' ' ')(#1739)"
    rm -f "$MNT"/etc/ssh/ssh_host_*
fi
for tool in $FEDORA_CLIS; do
    name="${tool%%:*}"; bin="$STAGE_IN/${tool#*:}"
    cp "$bin" "$MNT/usr/local/bin/$name"
    chmod 755 "$MNT/usr/local/bin/$name"
    echo "  cli:         $name ($(du -h "$bin" | cut -f1))"
done
for link in $FEDORA_LINKS; do
    name="${link%%:*}"; target="${link#*:}"
    mkdir -p "$MNT$(dirname "$(dirname "$(dirname "$target")")")"
    ln -sfn "$target" "$MNT/usr/local/bin/$name"
    echo "  cli:         $name -> $target (the node's own image, #823)"
done
# oc and kubectl are sc (#1025, sc#41: every oc command, the same output), by
# relative link beside it, so they resolve inside this root wherever it is
# mounted. sc reads the name it was run by (sc#44), so `oc` speaks as oc.
for alias in oc kubectl; do
    ln -s sc "$MNT/usr/local/bin/$alias"
done
echo "  cli:         oc, kubectl -> sc"
seal "$MNT"
golden_source fedora "fedora-base + the sc golden; oc, kubectl -> sc; stormblock, sbregistry, stormdrive link to the node's own images (#823)"
stamp_golden fedora "$GOLDEN_KEY"
report fedora
fi
fi   # wanted fedora

# A golden from a tar, built by stormblock itself.
#
# No mkfs, no loop mount, no root. stormblock writes the ext4 directly — the
# same code the registry uses to lay a container image's layers into a volume —
# and checks the result before it ships. The shell's job is reduced to
# producing a tar and naming a size.
# How a golden is *built*, as a number that is part of every skip key.
#
# **The image digest is not the whole input.** It says what went in; it says
# nothing about what this script does with it. When the golden-from-a-tree helper changed
# to add the standard mountpoints, every container golden was already stamped
# with an unchanged digest — so the skip kept goldens built by the *previous*
# recipe, and the fix silently did not apply. That is exactly the staleness
# this build exists to prevent, reintroduced by the optimisation meant to be
# safe.
#
# **Bump this whenever golden construction changes.** It costs one rebuild of
# every container golden, which is the correct price for changing what they
# contain.

# The registry does the layers-into-a-filesystem work; nothing here shells out
# to a container runtime any more.
# The registry's own build, not whatever sits beside the stormblock binary.
#
# `dirname "$SB_STATIC"` is stormblock's target directory, and it happens to
# contain an `sbregistry` too — an old copy, from whenever it was last put
# there. So a fix to the registry could be built, pushed, pulled and compiled,
# and the build would still run the stale binary next door: the `/rootfs`
# layout fix was built at 21:36 and this ran the one from 14:42, and nothing
# said so. `$REGISTRY_SRC` is where the registry's source is, and
# `musl_bin` is how every other component here finds its binary.
SBREG="${SBREG:-$(musl_bin "$REGISTRY_SRC" sbregistry)}"
SBREG_DATA="${SBREGISTRY_DATA_DIR:-/data/sbregistry}"
# The engine the registry writes goldens into.
#
# sbregistry defaults to the engine on its own loopback (`http://127.0.0.1:9090`,
# stormblock-registry v0.21.0), and the engine the goldens go into here is
# forge's, not the build box's, so without this export the conversion fails
# against loopback. (Before v0.21.0 the default was the old stormblockmk
# address, and the failure was a `401` from a machine that was not the
# appliance.) Named, not an address, so this file does not pin one.
export SBREGISTRY_STORMBLOCK_URL="${SBREGISTRY_STORMBLOCK_URL:-http://forge.g16.lo:9090}"
# And the token for it (#89): sbregistry reads STORMBLOCKMK_API_TOKEN, and
# is handed the one this build uses for the same engine.
if [ -z "${STORMBLOCKMK_API_TOKEN:-}" ] && _t=$(engine_token) && [ -n "$_t" ]; then
    export STORMBLOCKMK_API_TOKEN="$_t"
fi
unset _t
# The one place a released image version is stated.
PINS="${PINS:-$(cd "$(dirname "$0")" && pwd)/pinned-images.txt}"

golden_from_dir() {
    # A golden from a staged directory: $1 name, $2 size, $3 the directory,
    # $4 what it was built from (`<component>@<commit>`). The directory is
    # copied into the golden itself (stormcentral#128): as root, into a volume
    # this script mounted; staged, into the output the platform mounted
    # (idmapped, so the build user's files land owned by root). No archive.
    local name="$1" size="$2" dir="$3" source="${4:-}"

    # The mountpoints every container runtime expects to find. A staged tree
    # has only what the recipe put in it, and stormpump mounts /proc, /sys and
    # /dev best-effort and *silently*: Cilium's operator once panicked in
    # `ebpf.MustPossibleCPU()` for want of /sys/devices/system/cpu/possible,
    # which read as an eBPF problem and was a missing directory.
    mkdir -p "$dir/proc" "$dir/sys" "$dir/dev" "$dir/tmp"
    chmod 1777 "$dir/tmp"

    # Skip only when the *input* is provably the same: a content digest of the
    # tree (paths, types, modes, owners, link targets, file contents), never a
    # timestamp. Rebuilding every golden takes minutes a one-binary release
    # has no business spending, and trusting mtimes once shipped a binary
    # seven hours older than the golden around it.
    local key
    key="dir@sha256:$(tree_digest "$dir")@$size@$(recipe_at $LINENO)"
    if [ -z "$STAGE_DIR" ] && [ -f "$GOLDEN_STATE/$name.src" ] && [ -f "$GOLDEN_STATE/$name.done" ] \
       && [ -f "$GOLDEN_STATE/$name.prov" ] \
       && [ "$(cat "$GOLDEN_STATE/$name.src")" = "$key" ] \
       && [ -n "$(gv_volume_field "golden-$name" id)" ]; then
        # The stamp alone is not enough: it describes a volume that has to
        # still be there.
        echo "   $name: unchanged, keeping the existing golden"
        printf '%s\tgolden-%s\t%s\t%s\n' "$name" "$name" \
            "$(cut -f1 "$GOLDEN_STATE/$name.done")" "$(cut -f2 "$GOLDEN_STATE/$name.done")" >> "$GOLDEN_MAP"
        report "$name"
        return 0
    fi

    local mnt
    mnt=$(mkfs_golden "$name" "$size" ro) || return 1
    cp -a "$dir"/. "$mnt"/ || { echo "   $name: copying $dir into the golden failed" >&2; return 1; }
    # As root the staged files are root's already; owned by root either way,
    # as every content golden is.
    [ -n "$STAGE_DIR" ] || chown -R 0:0 "$mnt"
    seal "$mnt"
    # Recorded here, not left to the caller: a checksum you have to remember
    # to take is one you will not have (the cilium goldens once shipped with
    # no manifest entry). The source when the caller knows it, the content
    # key otherwise — whose binary it is, not only which bytes (#19).
    if [ -f "$GOLDEN_STATE/$name.done" ]; then
        stamp_golden "$name" "$key" "${source:-$key}"
        report "$name"
    fi
}


# A golden from a released container image: sbregistry converts it (below),
# so the image that was released and tested becomes the image that boots, with
# nothing built from source in between.
# The digest and repository a name is pinned to, from deploy/pinned-images.txt.
#
# A golden with no line in that file does not ship: a version that lives in a
# build script is a version that can disagree with the one written somewhere
# else, which is how `CILIUM_VERSION=v1.18.1` outlived the 1.20.1 upgrade by
# days with nothing able to notice.
# Bytes from a human size, because build-image takes a number and the golden
# table is written in the units a person reads.
size_to_bytes() {
    case "$1" in
        *G|*g) echo $(( ${1%[Gg]} * 1024 * 1024 * 1024 ));;
        *M|*m) echo $(( ${1%[Mm]} * 1024 * 1024 ));;
        *K|*k) echo $(( ${1%[Kk]} * 1024 ));;
        *[!0-9]*) echo "   unrecognised size '$1'" >&2; return 1;;
        *) echo "$1";;
    esac
}

# The layer blobs a manifest names, as `--layer <path>` arguments, in order.
#
# Order matters and it is the manifest's: later layers overlay earlier ones,
# and a whiteout in one only means anything against what came before it.
manifest_layers() {
    local repo="$1" digest="$2"
    python3 - "$SBREG_DATA/registry" "$repo" "${digest#sha256:}" <<'PYLAYERS'
import json, os, sys
root, repo, digest = sys.argv[1], sys.argv[2], sys.argv[3]
path = os.path.join(root, "manifests", *repo.split("/"), digest)
if not os.path.exists(path):
    sys.exit(f"no manifest at {path}")
m = json.load(open(path))
out = []
for layer in m.get("layers", []):
    d = layer["digest"]
    p = os.path.join(root, "blobs", *d.split(":"))
    if not os.path.exists(p):
        sys.exit(f"missing layer blob {d}")
    out += ["--layer", p]
print(" ".join(out))
PYLAYERS
}

pinned_digest() {
    awk -v n="$1" '$1==n {print $3; found=1} END{exit !found}' "$PINS"
}
pinned_repo() {
    awk -v n="$1" '$1==n {print $2; found=1} END{exit !found}' "$PINS"
}
# The fourth column is the tag the digest was resolved from — a comment to the
# build, which never follows it, and the only thing that knows which *registry*
# a repository lives in.
pinned_tag() {
    awk -v n="$1" '$1==n {print $4; found=1} END{exit !found}' "$PINS"
}
pinned_registry() {
    awk -v n="$1" '$1==n {sub(/:[^:\/]*$/, "", $4); print $4; found=1} END{exit !found}' "$PINS"
}

golden_from_registry() {
    local name="$1" size="$2"
    local repo digest got
    # The registry writes these straight into forge; there is nothing to stage.
    if [ -n "$STAGE_DIR" ]; then
        echo "   $name: converted by the registry into forge, and cannot be staged" >&2
        return 1
    fi

    # The registry converts the image; this function decides *which* image and
    # proves it got that one.
    #
    # `sbregistry golden` resolves the reference, creates the volume, streams
    # the layers into it over NVMe, seals it, then clones the sealed golden
    # back and checks the content digest reproduces. Pull, write, seal and
    # verify are one operation because they are one question: is the golden
    # the image. It is idempotent — an image already converted reports
    # "already sealed - reused" and does no work — so a steady-state build
    # does nothing here and an update is a deliberate change to the pin.
    #
    # The reference is a **digest**, never a tag. A tag is a name someone else
    # controls and can move under us. This is not theoretical: CILIUM_VERSION
    # sat at v1.18.1 for days after the 1.20.1 upgrade was believed done, and
    # nothing in the build could have said so, because the build recorded what
    # it made and asserted nothing about what it was asked to make.
    repo=$(pinned_repo "$name") || {
        echo "   $name is not in $PINS — a golden that cannot be traced to a"
        echo "   pinned digest does not ship. Add it with:"
        echo "     deploy/update-golden.sh $name <registry/repo:tag>"
        return 1
    }
    digest=$(pinned_digest "$name")

    # The pin must be this machine's architecture, and that is worth asserting
    # because nothing downstream can tell.
    #
    # A published tag resolves to a multi-arch index, and the index to one
    # manifest per architecture. The pins in this file were once written as
    # the **arm64** child — `sbregistry pull` then reported one manifest and
    # picked arm64 on an x86_64 host (stormblock-registry#31, fixed 2026-09-20:
    # `SBREGISTRY_PLATFORM` now defaults to the host's own) — and the build was
    # perfectly happy with it: the conversion succeeds, the clone reproduces the content
    # digest, the golden verifies. A golden is a filesystem, and a filesystem
    # of ARM binaries is a valid filesystem. The node would have come up with
    # a cilium agent it cannot exec, and the only thing that could have said
    # so is a check here, against the image, before it becomes a golden.
    if command -v skopeo >/dev/null 2>&1; then
        local host_arch img_arch
        case "$(uname -m)" in
            x86_64)  host_arch=amd64 ;;
            aarch64) host_arch=arm64 ;;
            *)       host_arch=$(uname -m) ;;
        esac
        img_arch=$(skopeo inspect "docker://$(pinned_registry "$name")@$digest" 2>/dev/null \
            | awk -F'"' '/"Architecture"/ {print $4}')
        if [ -n "$img_arch" ] && [ "$img_arch" != "$host_arch" ]; then
            echo "   REFUSED: $name is pinned to a $img_arch image and this is $host_arch."
            echo "            A tag resolves to an index; the pin must name the"
            echo "            $host_arch child. Re-pin it:"
            echo "              deploy/update-golden.sh $name $(pinned_tag "$name")"
            return 1
        fi
    fi

    if ! $SBREG golden --name "$repo" --reference "$digest" \
            > "$TMPDIR/golden-$name.log" 2>&1; then
        echo "   FAILED to convert $name ($repo@${digest:0:19}...):"
        grep -vE "INFO|runtime:" "$TMPDIR/golden-$name.log" | tail -4 | sed 's/^/     /'
        return 1
    fi
    grep -E "^(template|entries|content|digest|verified):|already sealed" \
        "$TMPDIR/golden-$name.log" | sed 's/^/     /'

    # Assert, do not report — but assert the right thing.
    #
    # Two different digests are in play and they are not comparable. The pin is
    # the image's **manifest** digest: which artefact upstream published. The
    # `digest:` line is the **content** digest of the filesystem laid down from
    # it: what the golden holds. An earlier version of this compared the two
    # and refused every conversion, which looked like a tamper alarm and was a
    # category error.
    #
    # What the pin guarantees is already guaranteed: the conversion was asked
    # for by digest, so it cannot have resolved to another image. What is worth
    # checking is that the registry proved the golden reads back as what it
    # wrote — it clones the sealed golden and recomputes — because that is the
    # step that catches storage returning something other than what it took.
    if ! grep -q "already sealed" "$TMPDIR/golden-$name.log" \
       && ! grep -q "^verified: yes" "$TMPDIR/golden-$name.log"; then
        echo "   REFUSED: $name was converted but not verified — a clone did not"
        echo "            reproduce its content digest"
        return 1
    fi

    # The golden is the sealed volume `sbregistry golden` just made, and that
    # is the whole of it. There used to be a second write here — the same
    # layers into `$GOLDENS/$name.img` — kept only because the file-backed
    # `image build` could not consume a volume. It composes now, so the file
    # is gone and the volume is the only artefact, which is what the commit
    # that added the second write said would happen (#20, #25).
    #
    # Both digests are recorded: the manifest digest says which image this is,
    # the content digest says what the bytes are. A release needs the first to
    # be traceable and the second to be checkable.
    local vol content bytes
    vol=$(sbreg_volume_for "$repo" "$digest")
    if [ -z "$vol" ]; then
        echo "   $name: converted, but no sealed volume of it is on $GOLDEN_ENGINE"
        return 1
    fi
    content=$(awk '/^content:/ {print $2}' "$TMPDIR/golden-$name.log" | head -1)
    bytes=$(gv_volume_field "$vol" virtual_size_bytes)
    printf '%s\t%s\t%s\t%s\n' "$name" "$vol" "${content:-unknown}" "${bytes:-0}" >> "$GOLDEN_MAP"
    printf '%s\t%s\t%s\t%s\t%s\n' golden "$name" "${content:-unknown}" "${bytes:-0}" \
        "$repo@$digest content=${content:-unknown}" >> "$MANIFEST"
    printf '  %-12s %8s volume  %s\n' "$name" "$(numfmt --to=iec "${bytes:-0}")" "$vol"
}

# --------------------------------------------------------------- stormdbase
#
# The base every supervised component golden is built on.
#
# A component golden used to be a binary and nothing else: PID 1 of that
# container *was* the component. That works right up to the first thing that
# goes wrong with it. Nothing restarts it on a crash beyond stormpump starting
# the whole container again, nothing knows whether it is *healthy* as opposed
# to merely running, its output goes wherever the sandbox's log happens to
# point, and there is no way to ask it anything from outside.
#
# stormd is a container init: it supervises the binary, restarts it on the
# policy the config states, watches the APIs it declares, captures stdout and stderr
# into a rotated file on a log volume, puts every line on the fleet's multicast
# group, and serves a REST API and a web console on its own port. So the
# component golden becomes *stormd plus one binary plus a config*, and every
# component gets all of that for free and identically.
#
# Static musl, so the golden is two files and a config with no loader, no libc
# and nothing to keep in step. The busybox applet links come with it — every
# command stormd runs through argv[0] — which is what makes a component
# container something a person can look around inside when it is misbehaving.
#
# Relative link targets (`../stormd`), never `/stormd`: a golden is mounted as
# a clone, and an absolute target only resolves when the root is `/`. This cost
# stormd a whole debugging session once already.
# stormd is constant (owner, 2026-09-28): the platform hands the build the
# stormd golden's binary in STORMD_STATIC, and it is not compiled here.
STORMD_STATIC="${STORMD_STATIC:-$(musl_bin "$STORMD_SRC" stormd)}"

# The applets to link, asked of the stormd being staged (#66). A name that is
# not one of its applets does not run a command: stormd falls through to
# starting as init, loads the container's config and spawns its whole start
# order beside the real PID 1. A hand-kept list here had `ps`, which only
# exists inside stormd's ssh shell, so `/bin/ps` in any component container
# started a second supervisor. `--list-commands` prints the applets and exits
# before any of that.
stormd_applets() {
    local list
    list=$("$STORMD_STATIC" --list-commands) || {
        echo "   $STORMD_STATIC --list-commands failed: cannot tell which applets to link" >&2; return 1; }
    [ -n "$list" ] || { echo "   $STORMD_STATIC lists no applets" >&2; return 1; }
    printf '%s\n' "$list"
}

# TLS and client certificates on a stormd's process API (#371, stormd#32, #59).
# The pair is the node's one stormd pair, minted by stormcert-serving-stormd
# under stormcert's own stormd, so it is absent when these start on a first
# boot: stormd >= 64c7080 (stormd#71) starts anyway, fails handshakes until the
# pair loads, and never answers in the clear. A forge CA that isn't there is
# skipped and taken up when it appears (stormd#59).
#
# Off until the console reads over TLS: a stormd on TLS is invisible to a console
# without [node_tls] (the registry's, then a console golden), and #200's rule is
# no blind window. Turned on with that golden named in @@SHIPS_WITH; service
# goldens follow stormcentral's [build] stormd_api_tls (stormcentral#670), the
# same paths. fastetcd, the controller-manager and the scheduler have no stormd
# on a node since #559, so nothing to set in theirs.
# The API VIP in the apiserver's certificate (#362, stormcluster#10): a master's
# stormcluster writes CLUSTER_VIP to env.d/stormcert, PID 1 restarts the spec, and
# stormcert-init re-issues the pair with it. Only with a stormd that fills a
# declared variable in `args` (stormd#72, 5cfd412): an older one would hand the
# agent the literal text, the agent refuses it, and the node has no control plane.
# So this asks the stormd being staged, by running it, and leaves the line alone
# if not, as env_default_flag does.
cluster_vip_san() { # <config.toml>
    local t rc=0; t=$(mktemp -d)
    cat > "$t/c.toml" << PROBE
[general]
name = "probe"
log_dir = "$t"

[api]
bind = "127.0.0.1:0"

[[process]]
name = "probe"
command = "/bin/sh"
args = ["-c", "printf %s \"\$1\" > $t/out", "x", "[\${V}]"]
env_default = { V = "" }
on_failure = "ignore"
on_exit = "stop"
PROBE
    "$STORMD_STATIC" --config "$t/c.toml" > "$t/log" 2>&1 & local p=$!
    for _ in $(seq 40); do [ -e "$t/out" ] && break; sleep 0.25; done
    kill "$p" 2>/dev/null; wait "$p" 2>/dev/null
    if [ "$(cat "$t/out" 2>/dev/null)" != "[]" ]; then
        echo "   stormcert-init: no \${CLUSTER_VIP}: this stormd does not fill it in args (stormd#72)"
        rm -rf "$t"; return 0
    fi
    rm -rf "$t"
    python3 - "$1" << 'PY' || rc=1
import sys
path = sys.argv[1]
s = open(path).read()
old = '  "--ip", "10.96.0.1,${NODE_IP},127.0.0.1",\n'
if s.count(old) != 1:
    sys.exit("stormcert-init's --ip line is not as expected")
s = s.replace(old, '  "--ip", "10.96.0.1,${NODE_IP},127.0.0.1,${CLUSTER_VIP}",\n')
head = 'name = "stormcert-init"\n'
i = s.index(head)
j = s.index("on_failure", i)
s = s[:j] + 'env_default = { CLUSTER_VIP = "" }\n' + s[j:]
open(path, "w").write(s)
PY
    echo "   stormcert-init: --ip takes \${CLUSTER_VIP}, empty until a master's env.d sets it"
    return $rc
}
# cadvisor TLS + review auth (#143 step 2, cadvisor#27), off until one release
# turns it on everywhere at once: cadvisor's own argv (registry, the master's:
# --tls-cert-file/--tls-key-file /data/stormcert/cadvisor.{crt,key}, --auth-mode
# review, --kube-* with cadvisor.token) and its readers, here: the apiserver's
# metrics.k8s.io scrape (rustkube --cadvisor-*), and the router. An https reader
# against a plain cadvisor, or the other way round, leaves `kubectl top` empty.
# On by default (#143): cadvisor serves :9096 over TLS with review auth
# (cadvisor#27, its registry argv), so the apiserver reads it over https.
CADVISOR_TLS="${CADVISOR_TLS:-1}"
cadvisor_tls_apiserver() { # <config.toml>
    [ "$CADVISOR_TLS" = 1 ] || return 0
    local old='  "--manifest-dir", "/etc/kubernetes/manifests.d"'
    # A prefix: on sno the line goes on with --dev-anonymous-admin (APISERVER_EXTRA).
    [ "$(grep -c "^$old" "$1")" = 1 ] || { echo "cadvisor_tls_apiserver: the apiserver's --manifest-dir line is not as expected" >&2; return 1; }
    sed -i 's|^  "--manifest-dir", "/etc/kubernetes/manifests.d"|  "--cadvisor-scheme", "https",\n  "--cadvisor-ca-file", "/data/stormcert/ca.crt",\n  "--cadvisor-token-file", "/data/stormcert/cadvisor-scraper.token",\n&|' "$1"
    echo "   cadvisor (#143): the apiserver reads cadvisor over https as storm-cadvisor/cadvisor-scraper"
}
STORMD_API_TLS="${STORMD_API_TLS:-0}"
stormd_api_tls() { # <config.toml>
    [ "$STORMD_API_TLS" = 1 ] || return 0
    sed -i '/^\[api\]/,/^bind = /{/^bind = /a\
tls_cert_file = "/data/stormcert/stormd.crt"\
tls_key_file = "/data/stormcert/stormd.key"\
client_ca_file = ["/data/stormcert/ca.crt", "/run/stormblock/forge/ca.crt"]
}' "$1"
    grep -q '^tls_cert_file = "/data/stormcert/stormd.crt"$' "$1" || { echo "stormd_api_tls: no [api] bind in $1" >&2; return 1; }
}

# Move one of a process's flags into `env_default` (#282), so stormcluster's
# /state/config/env.d/<spec> can override it: stormd sets an env_default key
# only when it did not inherit it, and stormpump passes env.d in. Args always
# win over env, which is why the flag cannot stay.
#
#   env_default_flag <config.toml> <process> <--flag> <ENV_VAR>
#
# Only when the stormd being staged honours env_default (stormd#37, c34b849).
# An older stormd ignores the key without a word (its config has no
# deny_unknown_fields). fastetcd would then run on its relative default data
# dir and come up as an empty cluster. With such a stormd the flag stays in
# args, as before, and the build says so. The platform's stormd input golden
# moves to a newer stormd in stormd#43.
env_default_flag() {
    local cfg=$1 proc=$2 flag=$3 var=$4
    if ! grep -aq 'env_default' "$STORMD_STATIC"; then
        echo "   $proc: $flag stays in args: this stormd has no env_default (stormd#37, stormd#43)"
        return 0
    fi
    python3 - "$cfg" "$proc" "$flag" "$var" << 'PY' || return 1
import re, sys
path, proc, flag, var = sys.argv[1:]
lines = open(path).read().split("\n")
# The [[process]] table of that name, not [general]'s name.
def header(i):
    return next((lines[j].strip() for j in range(i, -1, -1) if lines[j].startswith("[")), "")
start = next(i for i, l in enumerate(lines) if l.strip() == f'name = "{proc}"' and header(i) == "[[process]]")
end = next((i for i in range(start + 1, len(lines)) if lines[i].startswith("[")), len(lines))
arg = re.compile(r'^\s*"' + re.escape(flag) + r'",\s*"([^"]*)",\s*$')
hit = [(i, arg.match(lines[i]).group(1)) for i in range(start, end) if arg.match(lines[i])]
if len(hit) != 1:
    sys.exit(f"{proc}: expected one `{flag}` line in its args, found {len(hit)}")
i, value = hit[0]
del lines[i]
end -= 1
at = next(i for i in range(start, end) if lines[i].startswith("on_failure"))
lines.insert(at, f'env_default = {{ {var} = "{value}" }}')
open(path, "w").write("\n".join(lines))
print(f"   {proc}: {flag} {value} -> env_default {var} (env.d may override it)")
PY
}

# stormd's defaults (rotate at 100 MiB, keep 10 rotations and 10 finished runs)
# are per process and never rotate within a 64 MiB log volume: they fill it.
# 8 MiB a file, 3 rotations, the last 3 finished runs (#1842).
#
# **Every stormd config in the image, not only config.toml.** stormcert.toml is
# made from config.toml before this runs, so it had no limits: stormcert's ~60
# one-shots kept 10 runs each and filled forge1's volume (#1842).
#
# The limits count files per process, not bytes. The directory's cap in bytes is
# the kubelet's (--node-log-max-size, rustkube-node#493), and stormd's own once
# stormd#121 is done.
stormd_log_limits() {
    local conf
    for conf in "$1"/etc/stormd/*.toml; do
        grep -q '^\[stormlog\.file\]' "$conf" && continue
        cat >> "$conf" << 'CONF'

[stormlog.file]
max_size_bytes = 8388608
max_files = 3
max_runs = 3
CONF
    done
}

# Stage a stormdbase root at $1. The caller adds the component binary and the
# config, then calls `golden_stormd`.
stormdbase_stage() {
    local stage="$1"
    mkdir -p "$stage"/{bin,usr/bin,sbin,usr/sbin,etc/stormd,data,dev,proc,sys,run,tmp}
    # The mount point for the log volume. A directory, so a container whose log
    # volume failed to mount still starts and logs to its own root — noisily
    # wrong beats not starting.
    mkdir -p "$stage/var/log/stormd"
    # The mount point for the release's one stormd (#822, phase 1,
    # docs/STORMD-SHARED.md). Empty until the units and the kubelet bind it; the
    # image keeps its own /stormd until phase 3.
    mkdir -p "$stage/.stormd"
    cp "$STORMD_STATIC" "$stage/stormd"
    chmod 755 "$stage/stormd"
    local cmd applets
    applets=$(stormd_applets) || return 1
    for cmd in $applets; do
        ln -sf ../stormd    "$stage/bin/$cmd"
        ln -sf ../../stormd "$stage/usr/bin/$cmd"
    done
}

# Build a golden from a staged stormdbase root: $1 name, $2 size, $3 stage dir,
# $4 what it was built from (`<component>@<commit>`). Without $4 the golden can
# only say which tar it is, not whose binary is in it (#19, #58).
golden_stormd() {
    local name="$1" size="$2" stage="$3" source="${4:-}"
    stormd_log_limits "$stage"
    # Deterministic, or the content key below is a hash of the clock.
    #
    # The skip exists to avoid rebuilding a golden nothing changed, and it
    # keys on the tar's digest — but a tar carries mtimes, ownership and
    # whatever order readdir returned, so two tars of identical trees hashed
    # differently and the skip could never fire once. Measured: a second build
    # with nothing changed rebuilt 45 of 50 goldens.
    golden_from_dir "$name" "$size" "$stage" "$source"   # records the asset itself
    rm -rf "$stage"
}

# ------------------------------------------------------------------ modules
#
# The kernel's drivers and firmware, as goldens in the *kernel* pallet — which
# is what they belong to. A module is built against one kernel and refuses to
# load into another, so shipping them apart from the kernel ships a mismatch
# waiting to happen; in the same pallet they are selected, replaced and rolled
# back together, and an A/B kernel switch brings its own modules with it.
#
# This is what lets the initramfs be small. It carries what is needed to
# *reach* the root — storage drivers, the network drivers it may DHCP on, and
# the firmware those two need — and everything else waits here until the root
# is up.
#
# Three of them, because a machine is one kind of machine:
#
#   modules   every kernel module, plus storage/network/microcode firmware.
#             Every node mounts this.
#   gpu       display and compute firmware. 175 MB of nvidia, amdgpu, radeon,
#             i915 and xe that a headless storage node will never load. A node
#             that has a GPU mounts it; an image for nodes that do not can
#             leave the golden out entirely and be that much smaller.
#   misc      WiFi, Bluetooth, media capture, phone SoCs. Present for the
#             machine that turns out to have one, mounted by nothing by
#             default.
#
# Anything not named in the gpu or misc lists lands in `modules`. That default
# is deliberate: a firmware directory nobody has classified is more likely to
# be some new NIC or HBA than a new GPU, and being present when needed beats
# being tidy.
# The kernel this build is for, resolved before anything that needs it.
#
# `build-image.sh` used to be the only entry point: it fetched the kernel RPMs,
# set KVER and MODROOT, built the initramfs, and only then called this script.
# Builds are run from here now, so those steps happened once and then never
# again — and nothing said so. A release composed the ordinary way shipped an
# initramfs from the previous day, with a change to the boot path missing from
# it, and the build, the manifest and the compose were all silent. The
# initramfs is the worst artefact to get wrong: it is what finds the slab and
# exports the root, so a stale one fails in the least legible place there is.
#
# So the kernel tree is found here — from what a previous run left, falling
# back to the build host's own — and the initramfs is built here too.
#
# `KERNEL` chooses: `keep` (the default) uses the tree a previous run fetched,
# `running` uses the build host's own, and a releasever or an n-v-r fetches
# that one. Keeping is the default deliberately — a kernel is a decision, not
# something to re-take on every build, and re-downloading one per build would
# make every build need the network and the mirror to agree.
#
# What it must not do is keep one *silently*, which is what happened: the
# kernel and the initramfs were both inherited with nothing saying so.
KERNEL="${KERNEL:-keep}"

# The kernel, the initramfs and the three module goldens, together: under
# ONLY they are built when one of the goldens is named, and otherwise not
# looked at — a staged stormpump has no business resolving a kernel.
if wanted_any modules gpu misc kernel-rpms; then
if [ "$KARCH" != x86_64 ] && { [ "$KERNEL" = keep ] || [ "$KERNEL" = running ]; }; then
    echo "   ERROR: GOLDEN_ARCH=$KARCH fetches its kernel: name it, KERNEL=<n-v-r> (#666)" >&2; exit 1
fi
if wanted kernel-rpms && { [ "$KERNEL" = keep ] || [ "$KERNEL" = running ]; }; then
    echo "   ERROR: kernel-rpms keeps a fetched kernel's RPMs: name it, KERNEL=<n-v-r> (#578)" >&2; exit 1
fi
if [ "$KERNEL" != keep ] && [ "$KERNEL" != running ]; then
    echo "== kernel — fetching $KERNEL =="
    # **Nothing is removed until its replacement is in hand.** This cleared the
    # tree and the RPMs first and downloaded second, so a fetch that failed —
    # the mirrors had moved past 7.2.5, the kernel the Dell runs — destroyed
    # the only copy of that kernel on the box and left a build that could not
    # go forward or back (stormcos#56). Staged beside it, swapped on success.
    # A fetched kernel belongs to the build that fetched it. KROOT names the
    # release build's tree so KERNEL=keep can read it, but a stage must never
    # write there (it isn't the job's, and nothing is kept between jobs); a
    # staged fetch reached this only once the fetch itself worked (#199).
    [ -n "$STAGE_DIR" ] && KROOT="$BUILD/kernel-root"
    KSTAGE="$BUILD/kernel-root.new"
    DL="$BUILD/kernel-rpms.new"
    rm -rf "$KSTAGE" "$DL"; mkdir -p "$KSTAGE" "$DL"
    # Staged, dnf's own state stays on the build's drive: the host's
    # /var/cache/dnf and /var/lib/dnf are not the build user's to write, and
    # nothing a build does is kept (stormcentral#128).
    KDNF=""
    if [ -n "$STAGE_DIR" ]; then
        # The log too (#199): staged, dnf runs as uid 0 in the build's user
        # namespace, takes itself for root, tries /var/log/dnf5.log, and exits 1
        # before fetching anything ("Cannot open log file … Permission denied").
        mkdir -p "$BUILD/tmp/kdnf/cache" "$BUILD/tmp/kdnf/persist" "$BUILD/tmp/kdnf/log"
        KDNF="--setopt=cachedir=$BUILD/tmp/kdnf/cache --setopt=persistdir=$BUILD/tmp/kdnf/persist --setopt=logdir=$BUILD/tmp/kdnf/log --setopt=countme=0"
    fi
    # Resolve to one exact version first, then download that.
    #
    # `dnf download kernel-core` for a releasever brings whatever the repos
    # offer, and F43 offers both its GA kernel and its updates — one fetch
    # left three trees on the build box. The old code then took
    # `ls | head -1`, which is directory order, so it picked 6.17.1 over
    # 7.2.5 and every image since was built on the GA kernel while the
    # distribution had moved four releases past it. Nothing reported that,
    # because a build that picks a kernel and succeeds looks the same either
    # way.
    case "$KERNEL" in
        # An exact n-v-r names its release (…fc44): ask that release's repos,
        # not the build host's — a .fc44 kernel is not in F43's.
        *-*.*) NVR="$KERNEL"
               _krel=$(printf '%s' "$KERNEL" | sed -n 's/.*\.fc\([0-9][0-9]*\).*/\1/p')
               REL="${_krel:+--releasever=$_krel}" ;;
        *)     REL="--releasever=$KERNEL"
               # shellcheck disable=SC2086
               NVR=$(dnf $REL $KDNF $KFORCE repoquery --quiet --latest-limit=1 --qf '%{version}-%{release}' kernel-core 2>/dev/null | tail -1)
               [ -n "$NVR" ] || { echo "   ERROR: no kernel-core in '$KERNEL'" >&2; exit 1; }
               echo "   $KERNEL resolves to $NVR" ;;
    esac
    # kernel-modules-internal (#850): Fedora's test-only modules, from the same
    # build and signed by the same key. Only scsi_debug is taken from it (below),
    # for stormraid's real-kernel tests (pi-scsi-debug, bringup-scsi-debug).
    # kernel-modules-extra (#1512): only net/sctp/sctp.ko is taken from it
    # (below), for SCTP Services (flowsdn#457). Fedora builds SCTP as a module
    # and ships it there.
    SEL="kernel-core-$NVR kernel-modules-core-$NVR kernel-modules-$NVR kernel-modules-internal-$NVR kernel-modules-extra-$NVR"
    # Signed by a key this host trusts, or not used. A kernel is the one
    # artefact every other byte of the image runs under.
    #
    # Against exactly the key of the Fedora release the kernel is from (#199),
    # in a keyring of its own: the build host's rpm keyring holds only its own
    # release's key, so a .fc44 kernel on a Fedora 43 box was "SIGNATURES NOT
    # OK" however it was fetched. The key file comes from the host's
    # fedora-gpg-keys, which carries the next releases' keys too. rpmkeys with
    # a private --dbpath works as the build user and in stage mode's namespace.
    # Set up before anything is fetched: Koji's signed copies are filed under
    # the key's id (#578).
    _kfc=$(printf '%s' "$NVR" | sed -n 's/.*\.fc\([0-9][0-9]*\).*/\1/p')
    _kkey="/etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-${_kfc}-${KARCH}"
    [ -n "$_kfc" ] && [ -r "$_kkey" ] || {
        echo "   ERROR: no Fedora key for $NVR (${_kkey}); update fedora-gpg-keys on the build host" >&2
        rm -rf "$KSTAGE" "$DL"; exit 1; }
    rm -rf "$BUILD/kkeys" && mkdir -p "$BUILD/kkeys"
    rpmkeys --dbpath "$BUILD/kkeys" --import "$_kkey" || {
        echo "   ERROR: cannot import $_kkey" >&2; rm -rf "$KSTAGE" "$DL"; exit 1; }
    # Koji files signed copies under the key's short id, the last 8 hex digits
    # of its fingerprint, lowercase. rpm 6 reports the whole fingerprint as the
    # pubkey's version, older rpm the short id; either way, the last 8.
    _kkeyid=$(rpm --dbpath "$BUILD/kkeys" -q gpg-pubkey --qf '%{version}\n' 2>/dev/null | head -1 | tr 'A-F' 'a-f')
    _kkeyid=${_kkeyid: -8}
    # KERNEL_SKIP (a test hook): sources not to try, e.g. "mirrors archive" to
    # show the Koji path works.
    KERNEL_SKIP="${KERNEL_SKIP:-}"
    FWDL="$BUILD/firmware-rpms.new"; rm -rf "$FWDL"; mkdir -p "$FWDL"
    # Where the kernel's RPMs come from, in the owner's order (#578, 10-14):
    #   0. the kernel-rpms input golden, when the platform mounts one for this
    #      n-v-r ($STAGE_IN/kernel-rpms/<nvr>/): no network at all;
    #   1. the configured mirrors (they keep only the newest kernel);
    #   2. Fedora's updates archive, every past update of a supported release;
    #   3. Koji's signed copies, for anything older or end-of-life.
    # Whatever the source, every RPM is checked against the release's key
    # below. 7.2.8-200.fc44 left the mirrors on 10-14 while releases still ran
    # it, and the stage stopped there.
    KRPMS_IN="${STAGE_IN:+$STAGE_IN/kernel-rpms/$NVR}"
    KCACHE="/build/cache/kernel/$NVR"
    [ -n "$STAGE_DIR" ] && KCACHE="$BUILD/tmp/no-kernel-cache"
    KSRC=""
    if [ -n "$KRPMS_IN" ] && [ -f "$KRPMS_IN/kernel/kernel-core-$NVR.$KARCH.rpm" ]; then
        cp "$KRPMS_IN"/kernel/*.rpm "$DL"/ && cp "$KRPMS_IN"/firmware/*.rpm "$FWDL"/ \
            || { echo "   ERROR: the kernel-rpms input for $NVR is incomplete" >&2; exit 1; }
        KSRC="the kernel-rpms input golden"
    elif [ -f "$KCACHE/kernel-core-$NVR.$KARCH.rpm" ]; then
        # The cache (an unstaged build's /build/cache); staged, there is none.
        cp "$KCACHE"/kernel-core-"$NVR".$KARCH.rpm "$KCACHE"/kernel-modules-core-"$NVR".$KARCH.rpm \
           "$KCACHE"/kernel-modules-"$NVR".$KARCH.rpm "$DL"/ \
            || { echo "   ERROR: $KCACHE is incomplete for $NVR" >&2; exit 1; }
        cp "$KCACHE"/kernel-modules-internal-"$NVR".$KARCH.rpm "$DL"/ 2>/dev/null || true
        cp "$KCACHE"/kernel-modules-extra-"$NVR".$KARCH.rpm "$DL"/ 2>/dev/null || true
        KSRC="$KCACHE"
    else
        # dnf's own words are kept: "cannot download" alone hid a log-file
        # permission error for four days (#199).
        # shellcheck disable=SC2086
        if case " $KERNEL_SKIP " in *" mirrors "*) echo "skipped (KERNEL_SKIP)" > "$BUILD/kdnf.out"; false ;; esac \
           && ( cd "$DL" && dnf $REL $KDNF $KFORCE download $SEL >"$BUILD/kdnf.out" 2>&1 ); then
            KSRC="the mirrors"
        else
            tail -3 "$BUILD/kdnf.out" | sed 's/^/     mirrors: /' >&2
            _karch="https://fedoraproject-updates-archive.fedoraproject.org/fedora/$_kfc/$KARCH/"
            rm -f "$DL"/*.rpm
            # shellcheck disable=SC2086
            if case " $KERNEL_SKIP " in *" archive "*) echo "skipped (KERNEL_SKIP)" > "$BUILD/kdnf-archive.out"; false ;; esac \
               && ( cd "$DL" && dnf $REL $KDNF $KFORCE --repofrompath="updates-archive,$_karch" --repo=updates-archive \
                     download $SEL >"$BUILD/kdnf-archive.out" 2>&1 ); then
                KSRC="Fedora's updates archive ($_karch)"
            else
                tail -3 "$BUILD/kdnf-archive.out" | sed 's/^/     archive: /' >&2
                rm -f "$DL"/*.rpm
                _kv=${NVR%-*}; _kr=${NVR##*-}
                _koji="https://kojipkgs.fedoraproject.org/packages/kernel/$_kv/$_kr/data/signed/$_kkeyid/$KARCH"
                for _p in kernel-core kernel-modules-core kernel-modules kernel-modules-internal; do
                    curl -fsSL --retry 3 -o "$DL/$_p-$NVR.$KARCH.rpm" "$_koji/$_p-$NVR.$KARCH.rpm" || {
                        echo "   ERROR: $NVR is on none of: the mirrors, $_karch, $_koji/ ($_p)" >&2
                        rm -rf "$KSTAGE" "$DL"; exit 1; }
                done
                curl -fsSL --retry 3 -o "$DL/kernel-modules-extra-$NVR.$KARCH.rpm" "$_koji/kernel-modules-extra-$NVR.$KARCH.rpm" \
                    || { rm -f "$DL/kernel-modules-extra-$NVR.$KARCH.rpm"; echo "   kernel-modules-extra-$NVR: not on Koji; no sctp (#1512)"; }
                KSRC="Koji's signed copies ($_koji)"
            fi
        fi
    fi
    echo "   $NVR from $KSRC"
    rpmkeys --dbpath "$BUILD/kkeys" -K "$DL"/*.rpm | grep -v "digests signatures OK" | grep . && {
        echo "   ERROR: kernel RPMs failed signature verification against $_kkey" >&2; rm -rf "$KSTAGE" "$DL"; exit 1; }
    # The three the kernel is, plus kernel-modules-internal (#850) when the source
    # has it: a kernel-rpms input made before #850 carries only the three, and a
    # stage from one says so rather than failing.
    # The three the kernel is must be there; internal (#850) and extra (#1512)
    # may be missing from an older source, and are said below.
    for _p in kernel-core kernel-modules-core kernel-modules; do
        [ -e "$DL/$_p-$NVR.$KARCH.rpm" ] || { echo "   ERROR: no $_p-$NVR in $(ls "$DL")" >&2; exit 1; }
    done
    _kn=$(ls "$DL"/*.rpm | wc -l)
    [ "$_kn" -le 5 ] || { echo "   ERROR: unexpected kernel RPMs for $NVR: $(ls "$DL")" >&2; exit 1; }
    for r in "$DL"/*.rpm; do
        case "${r##*/}" in
            # Only scsi_debug from the test-only package (#850); nothing else in
            # it (kunit, the self-tests) ships.
            kernel-modules-internal-*) ( cd "$KSTAGE" && rpm2cpio "$r" | cpio -idm --quiet '*/kernel/drivers/scsi/scsi_debug.ko*' ) ;;
            # Only sctp from the extra modules (#1512). Fedora's own
            # sctp-blacklist.conf is not taken: SCTP loads on first use here.
            kernel-modules-extra-*) ( cd "$KSTAGE" && rpm2cpio "$r" | cpio -idm --quiet '*/kernel/net/sctp/sctp.ko*' ) ;;
            *) ( cd "$KSTAGE" && rpm2cpio "$r" | cpio -idm --quiet ) ;;
        esac
    done
    if ls "$KSTAGE"/lib/modules/*/kernel/drivers/scsi/scsi_debug.ko* >/dev/null 2>&1 \
       || ls "$KSTAGE"/usr/lib/modules/*/kernel/drivers/scsi/scsi_debug.ko* >/dev/null 2>&1; then
        echo "   scsi_debug: from kernel-modules-internal-$NVR (#850)"
    else
        echo "   scsi_debug: not carried: $KSRC has no kernel-modules-internal-$NVR (#850)"
    fi
    if ls "$KSTAGE"/lib/modules/*/kernel/net/sctp/sctp.ko* >/dev/null 2>&1 \
       || ls "$KSTAGE"/usr/lib/modules/*/kernel/net/sctp/sctp.ko* >/dev/null 2>&1; then
        echo "   sctp: from kernel-modules-extra-$NVR (#1512)"
    else
        echo "   sctp: not carried: $KSRC has no kernel-modules-extra-$NVR (#1512)"
    fi
    # The firmware, from the same release's signed packages (#465), never from
    # the build host: a build VM has no /usr/lib/firmware at all, and a host's
    # disk traces to nothing (#447). Every package of the linux-firmware source
    # package (linux-firmware itself and its per-vendor splits: amd-gpu-firmware,
    # intel-gpu-firmware, iwlwifi-*-firmware, …). Verified against the kernel's own release key, extracted into
    # the same tree, and listed in usr/lib/firmware/.fedora-packages.tsv.
    # From the kernel-rpms input when there is one (copied above), else the
    # release's repos.
    if [ -z "$(ls "$FWDL")" ]; then
    # shellcheck disable=SC2086
    # Every package built from the linux-firmware source package: the
    # per-vendor splits are weak dependencies (Recommends) of linux-firmware in
    # Fedora 44, so `--requires --resolve` found 4 of them and no GPU firmware.
    FWPKGS=$(dnf $REL $KDNF $KFORCE repoquery --quiet --latest-limit=1 --qf '%{name} %{sourcerpm}\n' '*firmware*' 2>/dev/null \
              | awk '$2 ~ /^linux-firmware-[0-9]/ { print $1 }' | sort -u | tr '\n' ' ')
    [ -n "${FWPKGS// /}" ] || { echo "   ERROR: no firmware packages found in the release's repos (#465)" >&2; exit 1; }
    # shellcheck disable=SC2086
    ( cd "$FWDL" && dnf $REL $KDNF $KFORCE download $FWPKGS >"$BUILD/fwdnf.out" 2>&1 ) || {
        tail -15 "$BUILD/fwdnf.out" | sed 's/^/     dnf: /' >&2
        echo "   ERROR: cannot download the firmware packages: $FWPKGS (#465)" >&2; exit 1; }
    fi
    rpmkeys --dbpath "$BUILD/kkeys" -K "$FWDL"/*.rpm | grep -v "digests signatures OK" | grep . && {
        echo "   ERROR: firmware RPMs failed signature verification against $_kkey (#465)" >&2; exit 1; }
    # The RPMs themselves, kept (#578): an input golden `kernel-rpms` holding
    # <nvr>/kernel/*.rpm and <nvr>/firmware/*.rpm exactly as verified above, so
    # a later stage of modules/gpu/misc for this n-v-r, given it as input at
    # $STAGE_IN/kernel-rpms, needs no mirror, archive or Koji at all.
    if wanted kernel-rpms; then
        _kb=$(du -sm "$DL" "$FWDL" | awk '{ s += $1 } END { print s }')
        _ksz=$(( (_kb * 12 / 10 + 32 + 15) / 16 * 16 ))M
        GOLDEN_KEY="kernel-rpms $NVR $(sha256sum "$DL"/*.rpm "$FWDL"/*.rpm | sha256sum | cut -c1-16)@$(recipe_at $LINENO)"
        if ! golden_unchanged kernel-rpms "$GOLDEN_KEY"; then
            KRPMS_MNT=$(mkfs_golden kernel-rpms "$_ksz" ro)
            mkdir -p "$KRPMS_MNT/$NVR/kernel" "$KRPMS_MNT/$NVR/firmware"
            cp "$DL"/*.rpm "$KRPMS_MNT/$NVR/kernel/"
            cp "$FWDL"/*.rpm "$KRPMS_MNT/$NVR/firmware/"
            ( cd "$KRPMS_MNT/$NVR" && sha256sum kernel/*.rpm firmware/*.rpm > SHA256SUMS )
            printf '%s\nfedora %s, key %s, kernel from %s\n' "$NVR" "$_kfc" "$_kkeyid" "$KSRC" > "$KRPMS_MNT/$NVR/SOURCE"
            seal "$KRPMS_MNT"
            golden_source kernel-rpms "kernel $NVR rpms"
            for r in "$DL"/*.rpm "$FWDL"/*.rpm; do
                golden_origin kernel-rpms fedora "package=$(rpm -qp --qf '%{NEVRA}' "$r" 2>/dev/null);key=$_kkeyid;sha256=$(sha256sum "$r" | cut -d' ' -f1)"
            done
            stamp_golden kernel-rpms "$GOLDEN_KEY" "kernel $NVR rpms"
            report kernel-rpms
            echo "   kernel-rpms: $NVR, $(ls "$DL" | wc -l) kernel + $(ls "$FWDL" | wc -l) firmware RPMs, $_ksz"
        fi
    fi
    for r in "$FWDL"/*.rpm; do ( cd "$KSTAGE" && rpm2cpio "$r" | cpio -idm --quiet ); done
    mkdir -p "$KSTAGE/usr/lib/firmware"
    # Every signed package this kernel set is made of, the kernel's own and the
    # firmware (#465, #447): with the .rpm's own sha256, so the golden stays
    # traceable after Fedora's mirrors drop the packages (Koji keeps them).
    {
        printf '# fedora %s: every package this kernel set is made of (stormcos#465, #447)\n# role\tNEVRA\tsignature\tsha256-header\tbuild-time\tsha256-rpm\n' "$_kfc"
        for r in "$DL"/*.rpm "$FWDL"/*.rpm; do
            case "$r" in "$DL"/*) role=kernel ;; *) role=firmware ;; esac
            printf '%s\t%s\t%s\n' "$role" \
                "$(rpm -qp --qf '%{NEVRA}\t%{RSAHEADER:pgpsig}\t%{SHA256HEADER}\t%{BUILDTIME:date}' "$r" 2>/dev/null)" \
                "$(sha256sum "$r" | cut -d' ' -f1)"
        done
    } > "$KSTAGE/usr/lib/firmware/.fedora-packages.tsv"
    echo "   firmware: $(ls "$FWDL" | wc -l) signed fedora $_kfc packages, $(du -sh "$KSTAGE/usr/lib/firmware" | cut -f1)"
    rm -rf "$FWDL"
    # Exactly one tree was asked for; if more than one is here the fetch did
    # not do what it was told, and guessing which to use is how this went
    # wrong before.
    KVER=$(ls "$KSTAGE/lib/modules")
    if [ "$(printf '%s\n' "$KVER" | wc -l)" -ne 1 ]; then
        echo "   ERROR: $KSTAGE holds more than one kernel after fetching $NVR:" >&2
        printf '%s\n' "$KVER" | sed 's/^/     /' >&2
        exit 1
    fi
    # A kernel RPM ships no modules.dep — it runs depmod in a scriptlet at
    # install time, which extracting the payload skips. Without the tables the
    # initramfs cannot close the driver set, and that ships a node with no
    # network.
    depmod -b "$KSTAGE" "$KVER" 2>/dev/null || { echo "   ERROR: depmod failed for $KVER" >&2; exit 1; }
    [ -f "$KSTAGE/lib/modules/$KVER/vmlinuz" ] || { echo "   ERROR: no vmlinuz in $KVER" >&2; exit 1; }
    # The options a release needs (#266, deploy/kernel-requirements.txt), from
    # the kernel's own config. A kernel without one is refused here, before it
    # becomes a modules golden, naming the option and who needs it.
    "$(dirname "$0")/check-kernel-config.sh" "$KSTAGE/lib/modules/$KVER/config" \
        || { echo "   ERROR: kernel $KVER lacks options a release needs (#266)" >&2; exit 1; }
    # And what the architecture's machines need (#666: the Orion O6N's SoC, NIC
    # and boot path for aarch64), from deploy/kernel-requirements-<arch>.txt.
    if [ -f "$(dirname "$0")/kernel-requirements-$KARCH.txt" ]; then
        "$(dirname "$0")/check-kernel-config.sh" "$KSTAGE/lib/modules/$KVER/config" "$(dirname "$0")/kernel-requirements-$KARCH.txt" \
            || { echo "   ERROR: kernel $KVER lacks options its $KARCH machines need (#666)" >&2; exit 1; }
    fi
    # Everything checked: now, and only now, the old tree goes.
    rm -rf "$KROOT" "$BUILD/kernel-rpms"
    mv "$KSTAGE" "$KROOT"
    mv "$DL" "$BUILD/kernel-rpms"
    # And the cache keeps what this release is built on (not staged).
    [ -n "$STAGE_DIR" ] || { mkdir -p "$KCACHE" && cp -n "$BUILD/kernel-rpms"/*.rpm "$KCACHE"/ 2>/dev/null || true; }
    cp "$KROOT/lib/modules/$KVER/vmlinuz" "$BUILD/vmlinuz"
    date -u +%Y-%m-%dT%H:%M:%SZ > "$KROOT/.fetched"
    MODROOT="$KROOT"
    KERNEL_FETCHED=1
    echo "   kernel $KVER (from $KERNEL)"
elif [ "$KERNEL" = running ]; then
    KVER="${KVER:-$(uname -r)}"
    MODROOT=""
    cp "/boot/vmlinuz-$KVER" "$BUILD/vmlinuz" 2>/dev/null || true
    echo "== kernel — $KVER, the build host's own =="
elif [ -d "$KROOT/lib/modules" ]; then
    MODROOT="${MODROOT:-$KROOT}"
    # **The kernel the image is already built from, not the newest tree.**
    #
    # The tree can hold several — a fetch leaves what it fetched — and picking
    # by version order picked rawhide 7.2.5 over the 6.17.1 every golden in
    # the image was built against, which is a modules golden and an initramfs
    # for two different kernels. A module is built against one kernel and
    # refuses to load into another, so that is a node with no drivers.
    #
    # The modules golden's own stamp says which kernel it holds, and that is
    # the only authority worth having here: it is what the image *is*.
    if [ -z "${KVER:-}" ] && [ -f "$GOLDEN_STATE/modules.src" ]; then
        KVER=$(sed -n 's/^kernel \([^ ]*\) .*/\1/p' "$GOLDEN_STATE/modules.src" | head -1)
    fi
    if [ -z "${KVER:-}" ]; then
        _trees=$(ls "$MODROOT/lib/modules" | wc -l)
        if [ "$_trees" -gt 1 ]; then
            echo "== kernel — ERROR: $_trees trees in $KROOT and nothing says which ==" >&2
            ls "$MODROOT/lib/modules" | sed 's/^/     /' >&2
            echo "   no modules golden to ask, so name one: KVER=<version> or KERNEL=<releasever>" >&2
            exit 1
        fi
        KVER=$(ls "$MODROOT/lib/modules")
    fi
    echo "== kernel — $KVER, kept from $(cat "$KROOT/.fetched" 2>/dev/null || echo "an earlier build") =="
    # Say when a newer one exists, without fetching it.
    #
    # Keeping and being current are different things, and the gap between
    # them is how an image sat on F43's GA kernel while the distribution was
    # four releases past it — for weeks, silently, because a build that keeps
    # a kernel and succeeds looks exactly like a build that is up to date.
    #
    # Metadata only, bounded, and best effort: a build box with no network
    # still builds and simply does not say. This is the whole reason not to
    # download every time — you can know you are behind without paying for a
    # kernel you did not ask for.
    _rv="${KERNEL_RELEASEVER:-$(echo "$KVER" | sed -n 's/.*\.fc\([0-9]*\)\..*/\1/p')}"
    if [ -n "$_rv" ]; then
        _latest=$(timeout 25 dnf --releasever="$_rv" repoquery --quiet --latest-limit=1 \
                    --qf '%{version}-%{release}' kernel-core 2>/dev/null | tail -1)
        if [ -n "$_latest" ] && [ "${KVER%.$KARCH}" != "$_latest.$KARCH" ] \
           && [ "$KVER" != "$_latest.$KARCH" ]; then
            echo "   BEHIND: fc$_rv now offers $_latest — KERNEL=$_rv to move to it"
        elif [ -n "$_latest" ]; then
            echo "   latest for fc$_rv"
        fi
    fi
    echo "   KERNEL=<releasever|n-v-r> to fetch another, KERNEL=running for this host's"
else
    KVER="${KVER:-$(uname -r)}"
    MODROOT=""
    echo "== kernel — $KVER, the build host's own (nothing fetched yet) =="
fi

# `ONLY=kernel-rpms` alone keeps the RPMs and stops here (#578): the module
# goldens are built together, and only when one of them is asked for.
if wanted_any modules gpu misc; then
# Everything that names a kernel must name the same one.
#
# Never a download — the tree is what it is — but the four things that have to
# agree are checked every build: the modules tree exists for this version, the
# vmlinuz beside it is the one in the build, the modules golden was built for
# it, and the initramfs below is built for it. Any of those drifting is a node
# that boots a kernel whose modules will not load into it, and that failure
# arrives as missing hardware rather than as a version mismatch.
echo "== kernel: everything agrees =="
[ -d "$MODROOT/lib/modules/$KVER/kernel" ] || {
    echo "   ERROR: no module tree at $MODROOT/lib/modules/$KVER" >&2; exit 1; }
echo "   modules tree     $KVER"
if [ -f "$MODROOT/lib/modules/$KVER/vmlinuz" ]; then
    if [ ! -f "$BUILD/vmlinuz" ] || ! cmp -s "$MODROOT/lib/modules/$KVER/vmlinuz" "$BUILD/vmlinuz"; then
        # Copied rather than refused: the tree is the authority and the stray
        # copy is the thing that is wrong. Refusing would strand a build over
        # a file it can correct.
        cp "$MODROOT/lib/modules/$KVER/vmlinuz" "$BUILD/vmlinuz"
        echo "   vmlinuz          replaced — it was not the one in $KVER"
    else
        echo "   vmlinuz          matches"
    fi
fi
if [ -f "$GOLDEN_STATE/modules.src" ]; then
    _mk=$(sed -n 's/^kernel \([^ ]*\) .*/\1/p' "$GOLDEN_STATE/modules.src" | head -1)
    if [ -n "$_mk" ] && [ "$_mk" != "$KVER" ]; then
        if [ -n "${KERNEL_FETCHED:-}" ]; then
            # A kernel was deliberately fetched, so everything built against
            # the old one is stale by definition. Dropping the stamps is the
            # point of having asked: refusing here would make a kernel move
            # impossible without deleting state by hand.
            #
            # All three, because all three are built from the module tree —
            # `gpu` and `misc` are firmware split out of the same fetch, and
            # leaving them would put one kernel's drivers beside another's.
            echo "   kernel changed $_mk -> $KVER: rebuilding modules, gpu, misc"
            rm -f "$GOLDEN_STATE"/modules.src "$GOLDEN_STATE"/gpu.src "$GOLDEN_STATE"/misc.src
            # And the initramfs, which carries the modules that reach the root.
            # Its key already contains the kernel version so it would rebuild
            # anyway; removing the stamp says so rather than leaving it to be
            # inferred from a key nobody reads.
            rm -f "$GOLDEN_STATE/initramfs.src"
        else
            # Not asked for: the tree and the golden have drifted apart, and
            # building on would ship modules that cannot load into the kernel
            # beside them.
            echo "   ERROR: the modules golden holds $_mk but this build is $KVER" >&2
            echo "          a module built against one kernel will not load into another" >&2
            echo "          KERNEL=<releasever|n-v-r> to move deliberately, or KVER=$_mk to stay" >&2
            exit 1
        fi
    else
        echo "   modules golden   $_mk"
    fi
fi

echo "== initramfs — what finds the slab and exports the root =="
KVER="${KVER:-$(uname -r)}"
MODROOT="${MODROOT:-}"
INITRAMFS="$BUILD/initramfs.img"
INITRD_SCRIPT="$STORMBLOCK_SRC/scripts/build-stormblock-initramfs.sh"
SB_STATIC="$(musl_bin "$STORMBLOCK_SRC" stormblock)"
if [ "$KARCH" != x86_64 ]; then
    # This stormblock is x86_64; an aarch64 initramfs needs an aarch64 one, and
    # the platform builds it from this modules golden (#666).
    echo "   initramfs: not built for $KARCH here (the platform's, from an $KARCH stormblock)"
elif [ ! -x "$SB_STATIC" ] || [ ! -f "$INITRD_SCRIPT" ]; then
    # Not fatal: a build box with no stormblock source can still assemble
    # goldens. It must not quietly ship yesterday's initramfs as though it
    # were this build's, so it says which.
    if [ -f "$INITRAMFS" ]; then
        echo "   WARNING: no stormblock source — keeping the initramfs from $(date -r "$INITRAMFS" '+%Y-%m-%d %H:%M')" >&2
        echo "            it is NOT built from this build's commits" >&2
    else
        echo "   WARNING: no initramfs and no stormblock source to build one" >&2
    fi
else
    # Keyed like a golden: the binary that goes in it, the script that builds
    # it, and the kernel whose modules it carries. Any of the three moving is
    # a different initramfs.
    INITRD_KEY="sb $(sha256sum "$SB_STATIC" | cut -c1-16) script $(sha256sum "$INITRD_SCRIPT" | cut -c1-16) kernel $KVER"
    INITRD_STAMP="$GOLDEN_STATE/initramfs.src"
    if [ -f "$INITRAMFS" ] && [ -f "$INITRD_STAMP" ] \
       && [ "$(cat "$INITRD_STAMP")" = "$INITRD_KEY" ]; then
        echo "   initramfs: unchanged, keeping the existing one"
    else
        ( cd "$STORMBLOCK_SRC" && MODROOT="$MODROOT" \
            ./scripts/build-stormblock-initramfs.sh "$SB_STATIC" "$KVER" "$INITRAMFS" ) \
            >"$TMPDIR/initramfs.log" 2>&1 || {
                echo "   ERROR: the initramfs would not build — see $TMPDIR/initramfs.log" >&2
                tail -5 "$TMPDIR/initramfs.log" >&2
                exit 1
            }
        printf '%s\n' "$INITRD_KEY" > "$INITRD_STAMP"
        INITRD_BUILT=yes
        echo "   initramfs: built for $KVER ($(du -h "$INITRAMFS" | cut -f1))"
    fi
fi
# Named the way every other asset is: the commit it came from, and the
# kernel it was built for. Those are the two questions anyone asks of an
# initramfs, and a bare digest answers neither.
# The commit it was *built* from, which is not always the current one.
#
# This read the live stormblock commit, so an initramfs that was kept —
# "unchanged, keeping the existing one" — was still recorded under whatever
# commit the tree had moved to since. 11.05 recorded an initramfs as
# stormblock@2e9528b that had been built the previous evening from 281de3b.
#
# The stamp already holds the key the initramfs was built at, so the commit
# is stored beside it and read back here rather than re-derived.
INITRD_PROV="$GOLDEN_STATE/initramfs.commit"
if [ -n "${INITRD_BUILT:-}" ] || [ ! -f "$INITRD_PROV" ]; then
    printf '%s\n' "$(SRCKEY_PREFIX=SRCPROV_ srckey stormblock 2>/dev/null | cut -d: -f1 | tr -d ' ')" \
        > "$INITRD_PROV"
fi
record_asset initramfs initramfs "$INITRAMFS" \
    "stormblock@$(cat "$INITRD_PROV" 2>/dev/null) kernel $KVER"
# The kernel it is paired with, recorded rather than built: the RPM fetch
# still lives in build-image.sh. Recording it is what lets anyone see that a
# release's kernel and its modules golden are the same version.
record_asset kernel vmlinuz "$BUILD/vmlinuz" "kernel $KVER"

echo "== modules — the kernel's drivers and firmware =="
MODSRC="$MODROOT/lib/modules/$KVER"
if [ ! -d "$MODSRC/kernel" ]; then
    echo "   MISSING: $MODSRC — no modules for kernel $KVER"
    exit 1
fi
# The fetched kernel's own firmware tree (#465): Fedora's signed firmware
# packages for its release, extracted beside it. Only a build on the host's
# running kernel (KERNEL=running) reads the host's firmware; a staged build
# never does, because a build VM has none and a host's disk traces to nothing.
if [ -n "${MODROOT:-}" ] && [ -d "$MODROOT/usr/lib/firmware" ]; then
    FWSRC="$MODROOT/usr/lib/firmware"
elif [ -n "$STAGE_DIR" ]; then
    echo "   ERROR: no fetched firmware at ${MODROOT:-<no kernel tree>}/usr/lib/firmware; a staged kernel golden never takes the host's (#465)" >&2
    exit 1
else
    FWSRC="$(ls -d /usr/lib/firmware /lib/firmware 2>/dev/null | head -1 || true)"
fi

# Firmware is shipped for the hardware the fleet has, not for the hardware
# Linux knows about.
#
# Measured on 10.35: `gpu` was 160 MB used and `misc` 128 MB, out of 1.5 GB for
# the whole deployment. That is 19% of every node, every clone and every
# release, spent on:
#
#   gpu    nvidia 103M, amdgpu 26M, i915 9.1M, xe 3.4M, radeon 1.8M
#   misc   mediatek 32M, ath11k 20M, ath12k 15M, ath10k 8.4M, brcm 6.4M,
#          mrvl 5.5M, rtw89 5.3M, ti-connectivity 4.7M, cirrus 4.5M
#
# The fleet is rack servers: Matrox G200eR2 for video, which needs no firmware
# at all; ConnectX-4 Lx, which carries its own on the card (`mlx5_core
# firmware version 14.32.1010` — no file is loaded); Broadcom NetXtreme; an LSI
# SAS3008. No GPU, no WiFi, no Bluetooth, no audio, no SoC media block. None of
# the above can ever be asked for.
#
# Since #254 these are no longer excluded and thrown away: GPU firmware goes
# into the optional `gpu` image and wifi/media firmware into `misc`, each with
# its drivers, and a server release simply does not carry them. That is the
# composition-time choice this comment used to wish for (stormpump#20).
# Since #254 every set is built, always: which ones a machine carries is the
# release's choice (a server release carries `modules` only), not the build's.
# Since the firmware comes from Fedora's packages rather than a host's disk
# (#465), the whole of linux-firmware arrives, and the core took 445 MB of it.
# Not the fleet's either, so out to the optional images: qcom (181 MB: SoC,
# modem, Adreno, audio), mellanox (103 MB: Spectrum *switch* ASICs; ConnectX
# NICs carry their firmware on the card) and the parts of intel/ that are not a
# NIC (wireless, Bluetooth, audio, sensor hub, cameras, NPU). intel/ice (the
# E810's DDP package) stays in the core. An entry may be a subdirectory
# (`intel/iwlwifi`): the core keeps the rest of its parent.
FW_GPU="nvidia amdgpu radeon i915 xe amdnpu intel/ivpu intel/vpu"
FW_MISC="mediatek ath9k_htc ath10k ath11k ath12k ath6k ar3k brcm cypress rtw88
         rtw89 rtlwifi iwlwifi cirrus qca ti-connectivity mrvl libertas mwl8k
         rsi wfx av7110 cpia2 as102 ene-ubox go7007 s2250 s5p-mfc vpu mt76
         rockchip amlogic sun8i-a83t meson tegra qcom mellanox
         intel/iwlwifi intel/ibt intel/avs intel/catpt intel/ish intel/ipu intel/vsc
         dpaa2 netronome nxp liquidio vxge rtl_bt ti atmel"
# The last line (#824, 15 MiB that hardly compresses): NXP Layerscape SoC
# networking (dpaa2) and NXP's wireless/Bluetooth (nxp), Netronome Agilio and
# Cavium LiquidIO SmartNICs, Neterion X3100 (vxge), Realtek Bluetooth (rtl_bt;
# the r8169 NIC's firmware is rtl_nic and stays), TI audio/DSP parts (ti; the
# TI wireless is ti-connectivity, already here), Atmel wireless/touch. None is
# on a machine of the fleet listed above; misc keeps them for one that is.
[ -n "${FW_PROFILE:-}" ] && echo "   FW_PROFILE is no longer used (#254): every set is built, the release picks"

# Sized from what goes in: a read-only golden that is mostly free space is slab
# wasted on every node that carries it.
golden_for() {
    local name="$1" want_k="$2"; shift 2
    local size=$(( (want_k * 13 / 10 + 32768) / 1024 ))
    # Uppercase: `truncate` took either, the engine's size parser takes `M`.
    mkfs_golden "$name" "${size}M"
}

# Every helper this script calls must actually exist.
#
# `bash -n` does not catch a missing function: a call to one that was never
# defined parses fine and fails at run time as "command not found", or worse,
# as whatever the function was guarding silently not happening.
#
# This is not hypothetical. Removing the sqlite golden deleted the range
# `pinned_repo` and `pinned_digest` had been added to, so every golden looked
# unpinned and the build refused all of them — the assertion firing correctly
# on a missing *lookup* rather than a missing pin, which is a considerably
# more confusing thing to read at one in the morning.
#
# Cheap, and it fails before anything is written rather than partway through.
for _fn in pinned_repo pinned_digest golden_from_registry golden_from_dir \
           mkfs_golden blank_golden golden_for seal report record_asset audit_source \
           srckey golden_unchanged stamp_golden \
           audit_goldens preflight drop_stale_golden size_to_bytes \
           manifest_layers; do
    if ! declare -F "$_fn" >/dev/null 2>&1; then
        echo "internal error: $_fn is called by this script and is not defined." >&2
        echo "               An edit removed it. Nothing was written." >&2
        exit 1
    fi
done
unset _fn

# --- the split (#254) --------------------------------------------------
#
# Owner, 2026-10-03: servers need no wireless or sound, and the GPU drivers are
# a separate image that is optional: off on a server, on for an AI server or a
# laptop. Laptops carry everything in their own image; servers take the
# optional images from the site forge (tier 2) when they need them.
#
#   modules  every module but the two sets below, and every firmware file but
#            theirs. What a server release carries.
#   gpu      GPU and compute drivers (amdgpu, radeon, i915, xe, nouveau,
#            accel) with their firmware. Mounted at /usr/lib/kernel-gpu.
#   misc     wireless, bluetooth, sound and media drivers with their firmware.
#            Mounted at /usr/lib/kernel-wireless.
#
# **One index for all three.** The moved modules go to extra/<set>/ in one tree
# and depmod runs once over all of it; in the modules golden, extra/gpu and
# extra/wireless are links into the optional images' mount points, and so are
# their firmware directories. Where an optional image is not mounted its links
# dangle and its modules are simply not there; where it is, modprobe and the
# firmware loader find them through the same paths, with no depmod on the node.
# modsplit.py keeps in the core anything a core module depends on, so the
# core always loads on its own.
MODSPLIT="$BUILD/modsplit"
rm -rf "$MODSPLIT"; mkdir -p "$MODSPLIT/lib/modules"
cp -a "$MODSRC" "$MODSPLIT/lib/modules/"
python3 "$(dirname "$0")/kernel/modsplit.py" "$MODSPLIT/lib/modules/$KVER" > "$MODSPLIT/split.json" \
    || { echo "   ERROR: the module split failed" >&2; exit 1; }
depmod -b "$MODSPLIT" "$KVER" 2>/dev/null || { echo "   ERROR: depmod over the split tree failed" >&2; exit 1; }
python3 - "$MODSPLIT/split.json" << 'PY'
import json, os, sys
d = json.load(open(sys.argv[1]))
n = lambda ms: ", ".join(sorted({os.path.basename(m).split(".ko")[0] for m in ms})[:20])
print(f"   split: {d['total']} modules; " + ", ".join(f"{k} {v}" for k, v in d["moved"].items()) + " moved")
print(f"   split: joined their set ({len(d['joined'])}): {n(d['joined'])}")
print(f"   split: kept in the core for its own dependencies ({len(d['kept'])}): " + "; ".join(f"{os.path.basename(k).split('.ko')[0]} ({os.path.basename(v.split()[-1]).split('.ko')[0]})" for k, v in list(d["kept"].items())[:20]))
PY
MODCORE="$MODSPLIT/lib/modules/$KVER"
OPT_GPU=/usr/lib/kernel-gpu
OPT_WIRELESS=/usr/lib/kernel-wireless

# --- modules: the core ---
MOD_K=$(du -sk --exclude=extra "$MODCORE" | cut -f1)
FW_K=0; [ -n "$FWSRC" ] && FW_K=$(du -sk "$FWSRC" | cut -f1)
EXCL_K=0
for d in $FW_GPU $FW_MISC; do
    [ -e "$FWSRC/$d" ] && EXCL_K=$(( EXCL_K + $(du -sk "$FWSRC/$d" | cut -f1) ))
done
GOLDEN_KEY="kernel $KVER split tree $(tree_key "$MODSRC" "$FWSRC")@$(recipe_at $LINENO)"
if ! golden_unchanged modules "$GOLDEN_KEY"; then
MNT=$(golden_for modules $(( MOD_K + FW_K - EXCL_K )))
mkdir -p "$MNT/lib/modules/$KVER" "$MNT/lib/firmware"
# System.map is not carried (#824, 12 MiB): nothing on a node reads it
# (/proc/kallsyms is the running kernel's), and the kernel-rpms golden keeps
# kernel-core's RPM, which has it, for a vmcore read off the node.
# Nor is vmlinuz (#824, 18 MiB): it is the boot blob byte for byte, and
# stormcentral's initramfs stage takes the release's vmlinuz from the
# kernel-rpms golden of the same n-v-r, checked against its SHA256SUMS, and
# refuses a release with none (stormcentral#1572). This build keeps its own
# copy in $BUILD/vmlinuz, from the fetched tree.
( cd "$MODCORE" && tar --exclude=./extra --exclude=./System.map --exclude=./vmlinuz -cf - . ) | ( cd "$MNT/lib/modules/$KVER" && tar -xf - )
mkdir -p "$MNT/lib/modules/$KVER/extra"
ln -s "$OPT_GPU/modules" "$MNT/lib/modules/$KVER/extra/gpu"
ln -s "$OPT_WIRELESS/modules" "$MNT/lib/modules/$KVER/extra/wireless"
# Copied selectively, not copied-then-pruned: the golden is sized for what it
# keeps, so staging the whole 310 MB inside it first runs it out of space
# before the delete ever happens.
if [ -n "$FWSRC" ]; then
    for entry in "$FWSRC"/* "$FWSRC"/.[!.]*; do
        [ -e "$entry" ] || continue
        base=$(basename "$entry")
        skip=""
        for d in $FW_GPU; do
            [ "$base" = "$d" ] && { ln -s "$OPT_GPU/firmware/$d" "$MNT/lib/firmware/$d"; skip=yes; break; }
        done
        [ -n "$skip" ] && continue
        for d in $FW_MISC; do
            [ "$base" = "$d" ] && { ln -s "$OPT_WIRELESS/firmware/$d" "$MNT/lib/firmware/$d"; skip=yes; break; }
        done
        [ -n "$skip" ] && continue
        # Listed subdirectories of this one (intel/iwlwifi) go to their
        # optional image; the core keeps a link to where it mounts. Left out
        # while copying, never copied then pruned (#578): the golden is sized
        # for what it keeps, and intel/ with iwlwifi in it ran 7.2.8's out of
        # space on the platform.
        _ex=()
        for d in $FW_GPU $FW_MISC; do
            case "$d" in "$base"/*) _ex+=(--exclude="$d") ;; esac
        done
        ( cd "$FWSRC" && tar "${_ex[@]}" -cf - "$base" ) | ( cd "$MNT/lib/firmware" && tar -xf - ) \
            || { echo "   ERROR: copying firmware $base into modules" >&2; exit 1; }
        for d in $FW_GPU $FW_MISC; do
            case "$d" in "$base"/*) ;; *) continue ;; esac
            [ -e "$FWSRC/$d" ] || continue
            case " $FW_GPU " in *" $d "*) opt="$OPT_GPU" ;; *) opt="$OPT_WIRELESS" ;; esac
            ln -s "$opt/firmware/$d" "$MNT/lib/firmware/$d"
        done
    done
fi
# The initramfs build reads lib/modules/<kver>/modules.dep from this golden to
# close its driver set (#246). A golden without it is sealed, recorded and
# then refused by every initramfs build after it, so it is refused here.
for _f in modules.dep modules.dep.bin; do
    [ -s "$MNT/lib/modules/$KVER/$_f" ] || {
        echo "   ERROR: modules golden has no lib/modules/$KVER/$_f" >&2
        find "$MNT" -maxdepth 5 -name 'modules.dep*' 2>/dev/null | sed 's/^/     found: /' >&2
        exit 1; }
done
echo "   modules: $(du -sh --exclude=extra "$MNT/lib/modules/$KVER" | cut -f1) of modules (of $(du -sh "$MODSRC" | cut -f1) before the split), $(du -sh "$MNT/lib/firmware" | cut -f1) of firmware"
seal "$MNT"
golden_source modules "kernel $KVER modules (core) + firmware, no GPU/wireless/sound/media"
stamp_golden modules "$GOLDEN_KEY"
report modules
fi

# --- the optional images: their modules and their firmware ---
#   opt_golden <name> <set> <firmware dirs> <what>
opt_golden() {
    local name=$1 set=$2 fw=$3 what=$4 k
    echo "== $name — $what =="
    k=$(du -sk "$MODCORE/extra/$set" 2>/dev/null | cut -f1); k=${k:-0}
    for d in $fw; do
        [ -e "$FWSRC/$d" ] && k=$(( k + $(du -sk "$FWSRC/$d" | cut -f1) ))
    done
    GOLDEN_KEY="kernel $KVER $name split $(tree_key "$MODSRC" "$FWSRC")@$(recipe_at $LINENO)"
    golden_unchanged "$name" "$GOLDEN_KEY" && return 0
    MNT=$(golden_for "$name" $(( k > 0 ? k : 1024 )))
    mkdir -p "$MNT/modules" "$MNT/firmware"
    [ -d "$MODCORE/extra/$set" ] && cp -a "$MODCORE/extra/$set/." "$MNT/modules/"
    for d in $fw; do
        # A subdirectory entry (intel/iwlwifi) keeps its parent's path, so the
        # core's link to $OPT/firmware/<entry> resolves.
        [ -e "$FWSRC/$d" ] && mkdir -p "$MNT/firmware/$(dirname "$d")" && cp -a "$FWSRC/$d" "$MNT/firmware/$(dirname "$d")/"
    done
    echo "   $name: $(find "$MNT/modules" -name '*.ko*' | wc -l) modules, $(du -sh "$MNT" | cut -f1) with firmware"
    seal "$MNT"
    golden_source "$name" "kernel $KVER $what"
    stamp_golden "$name" "$GOLDEN_KEY"
    report "$name"
}
opt_golden gpu gpu "$FW_GPU" "GPU and compute drivers with their firmware (optional, /usr/lib/kernel-gpu)"
opt_golden misc wireless "$FW_MISC" "wireless, bluetooth, sound and media drivers with their firmware (optional, /usr/lib/kernel-wireless)"
fi   # wanted modules, gpu or misc (the module goldens)
fi   # wanted modules, gpu, misc or kernel-rpms

# ----------------------------------------------------------- control plane
#
# fastetcd and the three rustkube components, each a stormdbase golden: stormd
# supervises the binary, restarts it, probes it, and keeps its output on a log
# volume and on the fleet's multicast group.
#
# A golden like any other, so the slab takes a CoW clone and the clone is what
# runs — which means a node *carries* the control plane whether or not it is
# running it. Promoting a node is then four container starts rather than an
# install (stormcos/docs/CLUSTER.md), and that is why the boot manifest defines
# these without starting them.
#
# Ports, all on the host's network because every container here uses
# `profile host`:
#
#   fastetcd           2379 client, 2380 peer      stormd API 9081
#   apiserver          6443                        stormd API 9082
#   controller-manager 10257 /healthz, /metrics (https)  stormd API 9083
#   scheduler          10259 /healthz, /metrics (https)  stormd API 9084
#
# The last two serve only /healthz and /metrics, over HTTPS on 0.0.0.0 with
# their node-CA serving pairs, /metrics behind a bearer (rustkube#90, #384),
# where stormd watches /healthz as their API (#458; liveness is Kubernetes', #523).
# fastetcd is built from source like every other component of ours, at the
# commit the build fetched: nothing is downloaded from a release (owner,
# 2026-09-28). Its data golden (1G, below) is headroom on top of the
# datastore's own bounded growth (fastetcd#14), not the fix for it.

# qemu and cloud-hypervisor need no stormd (they run in the node's own mount
# view, not under a supervisor), so they are built before the control-plane
# block and are not held by it (#447, as #216 did for fips-base).
# qemu, for a VM that needs what a microVM has not got.
#
# The measurement is the reason this is here rather than assumed impossible:
# qemu-system-x86_64's **whole shared-library closure is about 11 MB**, plus
# 1.8 MB of BIOS images and VGA ROMs and two 2 MB OVMF builds. Tens of
# megabytes, not the hundreds "ship qemu in an image" is usually taken to mean
# — and with it come the things cloud-hypervisor does not have at all: a
# framebuffer and VNC, a BIOS guest, secure boot with SMM, and every emulated
# device (SATA, NVMe, USB, audio).
#
# A machine domain runs in the node's mount view rather than a chroot, so the
# golden's libraries are on no search path. stormvm starts it through the
# pallet's **own loader** —
# `/pallets/qemu/lib64/ld-linux-x86-64.so.2 --library-path /pallets/qemu/lib64 …`
# — with `-L /pallets/qemu/share/qemu` so it finds its ROMs. The closure is
# copied from this build host, which is why the golden records what it was
# taken from.
echo "== qemu — the full-VM hypervisor =="
QEMU_BIN="${QEMU_BIN:-/usr/bin/qemu-system-x86_64}"
if ! wanted qemu; then
    :
elif [ -x "$QEMU_BIN" ]; then
# The modules the golden carries (#651): the four displays stormvm can render
# (stormvm_spec::Vga) and the two UI modules they load. Not every module the
# build host has: a build VM with Fedora's whole qemu (GTK, audio, gluster,
# rbd, iscsi, curl, nfs block drivers) took the golden from 6 modules and 83
# packages to 40 and 230, 218 MB, over its 112M. A module stormvm never asks
# for is a closure of libraries nobody runs. Exported: qemu-provenance.sh
# traces the same list.
export QEMU_MODULES="hw-display-virtio-vga.so hw-display-virtio-gpu.so hw-display-virtio-gpu-pci.so hw-display-qxl.so ui-opengl.so ui-spice-core.so"
GOLDEN_KEY="qemu $(sha256sum "$QEMU_BIN" | cut -d' ' -f1) mods $( (cd /usr/lib64/qemu 2>/dev/null && cat $QEMU_MODULES 2>/dev/null); cat /usr/share/seavgabios/*.bin 2>/dev/null) | sha256sum | cut -c1-16) mods-list $(echo "$QEMU_MODULES" | sha256sum | cut -c1-8) fedora $(. /etc/os-release && echo "$VERSION_ID")@$(recipe_at $LINENO)"
if ! golden_unchanged qemu "$GOLDEN_KEY"; then
    QEMU_MNT=$(mkfs_golden qemu 112M ro)
    mkdir -p "$QEMU_MNT/usr/bin" "$QEMU_MNT/lib64" "$QEMU_MNT/share/qemu" "$QEMU_MNT/share/edk2"
    cp "$QEMU_BIN" "$QEMU_MNT/usr/bin/qemu-system-x86_64"
    # Every library it names, plus the loader itself — resolved with ldd rather
    # than listed, because a list goes stale silently and the failure is an
    # exec that fails at boot on the node.
    # Split on tabs as well as spaces. ldd indents every line with a tab, and
    # the **loader's** line is a bare path — so splitting on spaces alone
    # leaves it as "<tab>/lib64/ld-linux-x86-64.so.2", which does not start
    # with a slash and is dropped. Every library came across and the one file
    # that runs them did not; the VM then failed to start with ENOENT at the
    # exec step, which names no path at all.
    ldd "$QEMU_BIN" | tr ' \t' '\n\n' | grep '^/' | sort -u \
        | while read -r lib; do cp -L "$lib" "$QEMU_MNT/lib64/"; done
    # The interpreter is the one file whose absence is not a missing symbol
    # but a start that never happens. Checked rather than assumed, because
    # that failure arrives as a bare errno on a node with no shell.
    # The display modules.
    #
    # Fedora splits every adapter past plain VGA into a loadable module under
    # /usr/lib64/qemu — `hw-display-virtio-gpu.so` and friends — and the
    # golden copied the binary and its libraries and not these. So qemu ran,
    # and answered `-device virtio-gpu-pci: 'virtio-gpu-pci' is not a valid
    # device`, which reads as a qemu built without it rather than a module
    # nobody shipped. Every machine that asked for a virtio display died at
    # start.
    #
    # Their own libraries too: a module is a shared object with its own
    # dependencies, and one that cannot resolve them is a device that is
    # still not valid, for a second reason.
    if [ -d /usr/lib64/qemu ]; then
        mkdir -p "$QEMU_MNT/lib64/qemu"
        for _m in $QEMU_MODULES; do
            m=/usr/lib64/qemu/$_m
            [ -e "$m" ] || continue
            cp -L "$m" "$QEMU_MNT/lib64/qemu/"
            # `|| true` on the pipeline, not decoration.
            #
            # `set -o pipefail` is on, and `grep` exits 1 when it matches
            # nothing — which happens for a module whose dependencies are all
            # already listed. That failed the pipeline, `set -e` killed the
            # script, and the build ended mid-qemu with no error printed
            # anywhere: the log simply stopped.
            ldd "$m" 2>/dev/null | tr ' \t' '\n\n' | grep '^/' | sort -u \
                | while read -r lib; do
                    [ -e "$QEMU_MNT/lib64/$(basename "$lib")" ] || cp -L "$lib" "$QEMU_MNT/lib64/" 2>/dev/null || true
                done || true
        done
        # Every display stormvm can render must have its module here.
        #
        # Fedora ships each qemu display as its own package, and a module that
        # is not installed on the build host is not copied, not mentioned, and
        # not missed until a VM asking for that adapter dies at start with
        # `<model> is not a valid device model name`. That is how
        # `virtio-gpu-pci` was unavailable for weeks: the host had
        # qemu-device-display-virtio-gpu and -virtio-vga and not
        # -virtio-gpu-pci, so two of the three were present and the build
        # reported "2 display/device module(s)" as though that were a
        # complete answer.
        #
        # The list is what `stormvm_spec::Vga` can emit. `VGA` is built into
        # qemu itself and has no module, so it is not here.
        for _mod in hw-display-virtio-vga.so hw-display-virtio-gpu.so \
                    hw-display-virtio-gpu-pci.so hw-display-qxl.so; do
            [ -e "$QEMU_MNT/lib64/qemu/$_mod" ] || {
                echo "   qemu: $_mod is not in the golden." >&2
                echo "   stormvm can be asked for that display, and a VM asking" >&2
                echo "   for it would die at start with 'not a valid device model" >&2
                echo "   name'. Fedora ships each display as its own package:" >&2
                echo "     dnf install qemu-device-display-virtio-gpu-pci \\" >&2
                echo "                 qemu-device-display-qxl \\" >&2
                echo "                 qemu-device-display-virtio-gpu \\" >&2
                echo "                 qemu-device-display-virtio-vga" >&2
                umount "$QEMU_MNT" 2>/dev/null; exit 1
            }
        done
        echo "   qemu: $(ls "$QEMU_MNT/lib64/qemu" | wc -l | tr -d ' ') display/device module(s)"
    fi
    QEMU_INTERP=$(readelf -p .interp "$QEMU_BIN" 2>/dev/null | grep -o '/[^ ]*ld-[^ ]*')
    if [ -n "$QEMU_INTERP" ] && [ ! -e "$QEMU_MNT/lib64/$(basename "$QEMU_INTERP")" ]; then
        cp -L "$QEMU_INTERP" "$QEMU_MNT/lib64/" 2>/dev/null || true
    fi
    if [ ! -e "$QEMU_MNT/lib64/$(basename "${QEMU_INTERP:-ld-linux-x86-64.so.2}")" ]; then
        echo "   MISSING: the dynamic loader is not in the golden — qemu could not start"
        seal "$QEMU_MNT"
        drop_stale_golden qemu
        false
    fi
    # BIOS images, VGA ROMs, keymaps: qemu compiles its prefix in, and without
    # -L pointing here a guest gets no BIOS and the error names a ROM.
    cp -a /usr/share/qemu/. "$QEMU_MNT/share/qemu/" 2>/dev/null || true
    [ -d /usr/share/seabios ] && cp -a /usr/share/seabios/. "$QEMU_MNT/share/qemu/" 2>/dev/null
    # The VGA BIOS ROMs, which are not in /usr/share/seabios.
    #
    # Fedora ships them in `seavgabios-bin` under /usr/share/seavgabios —
    # vgabios-stdvga.bin, vgabios-cirrus.bin, vgabios-virtio.bin and the
    # rest — and the golden copied seabios and not these. A VGA adapter then
    # names a romfile that is not in the one directory `-L` points at, and
    # the VM dies at start with `failed to find romfile vgabios-stdvga.bin`.
    #
    # The same failure as the virtio NIC option ROM above, one adapter
    # along, and for the same reason: qemu finds these through a
    # distro-patched search path the golden does not reproduce.
    [ -d /usr/share/seavgabios ] && cp -aL /usr/share/seavgabios/. "$QEMU_MNT/share/qemu/" 2>/dev/null
    # The NIC option ROMs. On Fedora they are not under /usr/share/qemu at
    # all — qemu finds them through a distro-patched search path that also
    # looks in /usr/share/ipxe/qemu — and the golden's -L names one directory,
    # so a ROM that is not in it does not exist. A device that names a romfile
    # it cannot find is a VM that never starts: the first VM with a virtio NIC
    # died at "failed to find romfile efi-virtio.rom". Dereferenced (-L), so a
    # symlink farm comes across as files rather than as dangling links.
    [ -d /usr/share/ipxe/qemu ] && cp -aL /usr/share/ipxe/qemu/. "$QEMU_MNT/share/qemu/" 2>/dev/null
    # UEFI: the plain build and the secure-boot build, plus the variable
    # template a VM gets its own writable copy of.
    for fw in OVMF_CODE.fd OVMF_CODE.secboot.fd OVMF_VARS.fd; do
        for d in /usr/share/edk2/ovmf /usr/share/OVMF; do
            [ -f "$d/$fw" ] && cp "$d/$fw" "$QEMU_MNT/share/edk2/$fw" && break
        done
    done
    record_asset binary qemu-system-x86_64 "$QEMU_MNT/usr/bin/qemu-system-x86_64" \
        "$(rpm -q --qf '%{NAME}-%{VERSION}' qemu-system-x86-core 2>/dev/null || echo qemu)"
    # The ROMs are copied; check they arrived.
    #
    # Each copy above is `[ -d X ] && cp ... 2>/dev/null`: on a host without
    # the package it copies nothing, says nothing, and returns success. The
    # golden is then sealed, recorded in the manifest and shipped, and the
    # first sign of trouble is a VM that will not start on a node —
    # `failed to find romfile vgabios-stdvga.bin` — a day later and a machine
    # away from the build that caused it. Both halves have happened.
    #
    # That is the shape of most of what goes wrong here: not a step that
    # fails, a step that quietly does nothing. A golden is sealed and cloned
    # by every node, so the cheap moment to find a file missing is now, while
    # it is still a mounted directory.
    #
    # This check belongs *after* every copy. Placed after the VGA block alone
    # it failed on the NIC ROM that the next block had not copied yet — a
    # guard that reports a problem it created is worse than none.
    for _rom in vgabios-stdvga.bin vgabios-virtio.bin efi-virtio.rom; do
        [ -s "$QEMU_MNT/share/qemu/$_rom" ] || {
            echo "   qemu: $_rom is not in the golden." >&2
            echo "   qemu needs it to start a VM with a display or a virtio NIC;" >&2
            echo "   a device naming a romfile qemu cannot find is a VM that never" >&2
            echo "   starts. The VGA ROMs come from seavgabios-bin and the NIC ROMs" >&2
            echo "   from ipxe-roms-qemu — install what is missing on this host." >&2
            umount "$QEMU_MNT" 2>/dev/null; exit 1
        }
    done
    printf '   %s libs, %s firmware\n' \
        "$(ls "$QEMU_MNT/lib64" | wc -l)" "$(ls "$QEMU_MNT/share/edk2" | wc -l)"
    # The trace (#447): every file above belongs to a signed Fedora package of
    # the build host's release, listed in share/qemu-rpms.tsv; refused if not.
    QEMU_PROV=$("$(dirname "$0")/members/qemu-provenance.sh" "$QEMU_MNT" "$QEMU_BIN" 2> "$BUILD/qemu-prov.err") || {
        sed 's/^/   qemu-provenance: /' "$BUILD/qemu-prov.err" >&2
        echo "   MISSING: qemu has files with no package trace (#447)"; umount "$QEMU_MNT" 2>/dev/null; drop_stale_golden qemu; exit 1; }
    echo "   qemu: $QEMU_PROV"
    cp "$QEMU_MNT/share/qemu-origins.tsv" "$BUILD/qemu-origins.tsv" 2>/dev/null || true
    seal "$QEMU_MNT"
    golden_source qemu "$QEMU_PROV"
    # One fedora source row per package (#447): qemu-provenance.sh wrote them.
    [ -s "$BUILD/qemu-origins.tsv" ] || { echo "   ERROR: qemu: no origins (#447)" >&2; exit 1; }
    while IFS= read -r _o; do golden_origin qemu fedora "$_o"; done < "$BUILD/qemu-origins.tsv"
stamp_golden qemu "$GOLDEN_KEY" "$QEMU_PROV"
report qemu
fi
else
    echo "   MISSING: no qemu at $QEMU_BIN — a full VM (framebuffer, BIOS, secure boot) cannot start"
    drop_stale_golden qemu
fi

# passt, for a VM whose NIC is `pod:passt` (#565, stormvm#7): stormvm puts one
# passt per such NIC on the hypervisor's stormpump spec as a helper, which the
# engine starts in the hypervisor's namespaces before it. Like qemu it runs in
# the node's mount view, so it is started through the pallet's own loader:
#   /pallets/passt/lib64/ld-linux-x86-64.so.2 --library-path /pallets/passt/lib64 \
#       /pallets/passt/usr/bin/passt --foreground --socket … --tcp-ports … --udp-ports …
# (stormvm_vmm::passt::argv). Fedora's build, from the build host's release, as
# qemu is: the binary, its closure (libc and the loader) and a trace of every
# file to a signed package (deploy/members/qemu-provenance.sh, PROV_MEMBER=passt).
# passt.avx2 is carried too, beside it. passt re-execs <its own path>.avx2 on
# an AVX2 CPU, and under the loader its own path is the loader's, so that finds
# nothing: it says "Can't run AVX2 build, using non-AVX2 version" once and runs
# the portable build. stormvm can start usr/bin/passt.avx2 itself where the CPU
# has AVX2 (the X9 blades' may not, so the portable build stays the default).
echo "== passt — pod:passt networking for VMs =="
PASST_BIN="${PASST_BIN:-/usr/bin/passt}"
if ! wanted passt; then
    :
elif [ -x "$PASST_BIN" ]; then
GOLDEN_KEY="passt $(sha256sum "$PASST_BIN" | cut -c1-16) libs $(ldd "$PASST_BIN" | tr ' \t' '\n\n' | grep '^/' | sort -u | xargs -r cat | sha256sum | cut -c1-16) fedora $(. /etc/os-release && echo "$VERSION_ID")@$(recipe_at $LINENO)"
if ! golden_unchanged passt "$GOLDEN_KEY"; then
    PASST_MNT=$(mkfs_golden passt 16M ro)
    mkdir -p "$PASST_MNT/usr/bin" "$PASST_MNT/lib64"
    cp "$PASST_BIN" "$PASST_MNT/usr/bin/passt"
    [ -x "$PASST_BIN.avx2" ] && cp "$PASST_BIN.avx2" "$PASST_MNT/usr/bin/passt.avx2"
    # Every library it names and the loader (tabs too: ldd's loader line is a
    # bare path, which qemu's golden once dropped).
    ldd "$PASST_BIN" | tr ' \t' '\n\n' | grep '^/' | sort -u \
        | while read -r lib; do cp -L "$lib" "$PASST_MNT/lib64/"; done
    PASST_INTERP=$(readelf -p .interp "$PASST_BIN" 2>/dev/null | grep -o '/[^ ]*ld-[^ ]*')
    [ -n "$PASST_INTERP" ] && [ -e "$PASST_MNT/lib64/$(basename "$PASST_INTERP")" ] \
        || cp -L "${PASST_INTERP:-/lib64/ld-linux-x86-64.so.2}" "$PASST_MNT/lib64/" 2>/dev/null || true
    [ -e "$PASST_MNT/lib64/ld-linux-x86-64.so.2" ] || {
        echo "   MISSING: the dynamic loader is not in the passt golden — a pod:passt VM could not start" >&2
        umount "$PASST_MNT" 2>/dev/null; drop_stale_golden passt; exit 1; }
    PASST_PROV=$(PROV_MEMBER=passt "$(dirname "$0")/members/qemu-provenance.sh" "$PASST_MNT" "$PASST_BIN" 2> "$BUILD/passt-prov.err") || {
        sed 's/^/   passt-provenance: /' "$BUILD/passt-prov.err" >&2
        echo "   MISSING: passt has files with no package trace (#447)"; umount "$PASST_MNT" 2>/dev/null; drop_stale_golden passt; exit 1; }
    echo "   passt: $PASST_PROV; $(ls "$PASST_MNT/lib64" | tr '\n' ' ')"
    cp "$PASST_MNT/share/passt-origins.tsv" "$BUILD/passt-origins.tsv" 2>/dev/null || true
    seal "$PASST_MNT"
    golden_source passt "$PASST_PROV"
    [ -s "$BUILD/passt-origins.tsv" ] || { echo "   ERROR: passt: no origins (#447)" >&2; exit 1; }
    while IFS= read -r _o; do golden_origin passt fedora "$_o"; done < "$BUILD/passt-origins.tsv"
stamp_golden passt "$GOLDEN_KEY" "$PASST_PROV"
report passt
fi
else
    echo "   MISSING: no passt at $PASST_BIN — a pod:passt VM cannot start (#565)"
    drop_stale_golden passt
fi

# rtbench (#1477, stormpump#252): the real-time measurement tools as a pod's
# image, cyclictest (realtime-tests; Fedora's rt-tests is the Request Tracker suite) and stress-ng for the load. Fedora's signed
# packages, installed into the golden from the two repositories fedora-base
# uses; the rpm database stays in it as the record of what is there. No
# manuals, no translations. Carried and mounted by no node (image.toml): the
# kubelet roots a pod of `image: rtbench` at /pallets/rtbench.
RTBENCH_PACKAGES="realtime-tests stress-ng"
if wanted rtbench; then
echo "== rtbench — cyclictest and stress-ng for the real-time measurement =="
GOLDEN_KEY="rtbench fedora $FEDORA_RELEASE packages $(printf '%s' "$RTBENCH_PACKAGES" | sha256sum | cut -c1-16)@$(recipe_at $LINENO)"
if ! golden_unchanged rtbench "$GOLDEN_KEY"; then
    MNT=$(mkfs_golden rtbench 256M ro)
    RTD="${TMPDIR:-/tmp}/rtbench-dnf"; mkdir -p "$RTD/cache" "$RTD/persist"
    fedora_repo_args || exit 1
    # shellcheck disable=SC2086
    dnf5 -y -q --installroot="$MNT" --releasever="$FEDORA_RELEASE" --use-host-config \
         "${FEDORA_REPO_ARGS[@]}" \
         --setopt=install_weak_deps=False --setopt=countme=0 --setopt=tsflags=nodocs \
         --setopt=cachedir="$RTD/cache" --setopt=persistdir="$RTD/persist" \
         install $RTBENCH_PACKAGES > "$RTD/dnf.log" 2>&1 || {
        tail -20 "$RTD/dnf.log" >&2; echo "   rtbench: dnf could not install $RTBENCH_PACKAGES" >&2; exit 1; }
    rm -rf "$MNT/var/cache/dnf" "$MNT/var/cache/libdnf5" "$MNT/var/log/dnf5.log"* "$MNT/var/lib/dnf" "$RTD"
    rm -rf "$MNT"/usr/share/{doc,man,info} "$MNT"/usr/share/locale/* 2>/dev/null
    fedora_release_only "$MNT" rtbench || exit 1
    # Where the packages put them, asked of rpm, not assumed; a link from
    # /usr/bin when that is not where (a pod's command names /usr/bin/<b>).
    for pb in realtime-tests:cyclictest stress-ng:stress-ng; do
        b=${pb#*:}
        f=$(rpm --root "$MNT" -ql "${pb%%:*}" 2>/dev/null | grep -E "/$b\$" | head -1 || true)
        [ -n "$f" ] && [ -x "$MNT$f" ] || {
            echo "   rtbench: no $b in ${pb%%:*}: $(rpm --root "$MNT" -q "${pb%%:*}" 2>&1 || true); its bin files: $(rpm --root "$MNT" -ql "${pb%%:*}" 2>&1 | grep -E 'bin/' | head -8 | tr '\n' ' ' || true); installed: $(rpm --root "$MNT" -qa 2>&1 | grep -iE 'rt-tests|stress|rt_tests' | tr '\n' ' ' || true)" >&2; exit 1; }
        [ "$f" = "/usr/bin/$b" ] || ln -sfn "$f" "$MNT/usr/bin/$b"
        echo "   rtbench: $b at $f"
    done
    RTV=$(rpm --root "$MNT" -q realtime-tests stress-ng | tr '\n' ' ')
    echo "   rtbench: $RTV; $(rpm --root "$MNT" -qa | wc -l) packages, $(du -sm "$MNT" | cut -f1) MiB"
    seal "$MNT"
    golden_source rtbench "fedora $FEDORA_RELEASE ${RTV}via dnf"
stamp_golden rtbench "$GOLDEN_KEY" "fedora $FEDORA_RELEASE rtbench"
report rtbench
fi
fi   # wanted rtbench

# The hypervisor a virtual machine on this node is actually started with.
#
# **Not qemu**, and the reason is what a machine domain is. stormpump runs a
# hypervisor in the *node's* mount view — no chroot, deliberately, because a
# VMM needs /dev/kvm and the node's device nodes and the guest's isolation is
# its own kernel. So a golden full of qemu's shared libraries would not be on
# the loader's path: qemu is a couple of hundred megabytes of glib, pixman,
# seabios, edk2 and keymaps that would all have to be *on the node* rather than
# in a pallet. cloud-hypervisor is one statically linked binary of about 6 MB,
# and it needs nothing.
#
# What it gives up is a framebuffer, a BIOS guest and secure boot.
# `VmSpec::resolve_vmm` routes any spec that needs those to qemu, so nothing is
# silently downgraded — a VM asking for a screen is refused on the node that
# has no screen rather than started without one.
#
# Upstream's static release binary, as pinned (#447, stormcentral#570; owner
# 2026-10-08: not rebuilt from source, but traced): deploy/members/
# cloud-hypervisor.sh fetches the pinned asset, refuses any other sha256, and
# writes the provenance (tag, the tag's commit, asset, sha256, release notes).
if wanted cloud-hypervisor; then
echo "== cloud-hypervisor — the VMM, upstream's release as pinned =="
CHV_OUT=$(mktemp -d)
if "$(dirname "$0")/members/cloud-hypervisor.sh" "$CHV_OUT" "$ASSET_CACHE"; then
CHV_PROV=$(sed -n 1p "$CHV_OUT/.provenance")   # the binary's line; the firmware's is line 2 (#930)
GOLDEN_KEY="chv $(sha256sum "$CHV_OUT/cloud-hypervisor" | cut -d' ' -f1) fw $(sha256sum "$CHV_OUT/CLOUDHV.fd" | cut -d' ' -f1)@$(recipe_at $LINENO)"
if ! golden_unchanged cloud-hypervisor "$GOLDEN_KEY"; then
    CHV_MNT=$(mkfs_golden cloud-hypervisor 32M ro)
    cp "$CHV_OUT/cloud-hypervisor" "$CHV_MNT/cloud-hypervisor"
    chmod 755 "$CHV_MNT/cloud-hypervisor"
    # Its UEFI firmware (#930): stormvm boots a UEFI guest with
    # --kernel /pallets/cloud-hypervisor/CLOUDHV.fd; without it every disk or
    # cloud-image guest exits "Cannot open kernel file".
    install -m 644 "$CHV_OUT/CLOUDHV.fd" "$CHV_MNT/CLOUDHV.fd"
    # Where it came from, inside the golden too (as qemu's share/qemu-rpms.tsv): tag,
    # commit, asset and sha256 travel with the bytes (#447).
    cp "$CHV_OUT/.provenance" "$CHV_MNT/PROVENANCE"
    record_asset binary cloud-hypervisor "$CHV_MNT/cloud-hypervisor" "$CHV_PROV"
    record_asset firmware CLOUDHV.fd "$CHV_MNT/CLOUDHV.fd" "$(sed -n 2p "$CHV_OUT/.provenance")"
    seal "$CHV_MNT"
    golden_source cloud-hypervisor "$CHV_PROV"
    read -r _ _chvtag _chvcommit _chvurl _chvsha _ <<< "$(awk '!/^#/ && $1 == "cloud-hypervisor"' "$(dirname "$0")/upstream-pins.txt")"
    golden_origin cloud-hypervisor upstream "project=cloud-hypervisor;tag=$_chvtag;commit=$_chvcommit;url=$_chvurl;sha256=$_chvsha"
stamp_golden cloud-hypervisor "$GOLDEN_KEY" "$CHV_PROV"
report cloud-hypervisor
fi
else
    echo "   MISSING: cloud-hypervisor as pinned — VMs will not start"
    drop_stale_golden cloud-hypervisor
fi
rm -rf "$CHV_OUT"
fi   # wanted cloud-hypervisor


# Every golden built inside this block is named here (deploy/test/only-guards.sh,
# #216): one that is not is skipped when ONLY names it alone.
if ! wanted_any fastetcd rustkube-apiserver rustkube-controller-manager rustkube-scheduler; then
    :   # ONLY names none of these
elif [ ! -x "$STORMD_STATIC" ]; then
    echo "== control plane — SKIPPED: no stormd at $STORMD_STATIC =="
    echo "   build it: cd $STORMD_SRC && cargo build $(profile_flag "$STORMD_SRC") --target x86_64-unknown-linux-musl"
else


if wanted fastetcd; then
echo "== fastetcd — the datastore =="
FE_STAGE=$(mktemp -d)
stormdbase_stage "$FE_STAGE"
for _b in fastetcd fastetcd-ctl fastetcd-migrate; do
    cp "$(musl_bin "$FASTETCD_SRC" "$_b")" "$FE_STAGE/usr/bin/$_b"
    chmod 755 "$FE_STAGE/usr/bin/$_b"
done
cat > "$FE_STAGE/etc/stormd/config.toml" << 'CONF'
# fastetcd under stormd.
[general]
name = "fastetcd"
log_dir = "/var/log/stormd"

[api_health]
# This container's API health for PID 1's node summary (#458, stormd#52):
# stormd writes its probes' states here, and the unit binds health.d in.
state_file = "/run/stormpump/health.d/fastetcd.json"

[api]
# The node's address, not loopback: a component nothing off the node can reach
# cannot be asked what is wrong with it, and that is the moment someone wants
# to ask. Each component has its own port because they share the host's
# network.
bind = "0.0.0.0:9081"

[[process]]
name = "fastetcd"
command = "/usr/bin/fastetcd"
args = [
  "--data-dir", "/data/fastetcd",
  # Every address, not 127.0.0.1: the default binds loopback, and an apiserver
  # on another node then cannot reach it. A single-node cluster still works.
  "--listen-client-urls", "https://0.0.0.0:2379",
  "--listen-peer-urls", "https://0.0.0.0:2380",
  # What a peer is told to dial. A wildcard is what to *listen* on and says
  # nothing about how to be reached; advertising one would hand every member a
  # address that means "itself".
  "--advertise-client-urls", "https://${NODE_IP}:2379",
  "--initial-advertise-peer-urls", "https://${NODE_IP}:2380",
  # Mutual TLS on the client port (#146): the whole datastore, every Secret
  # included, was plaintext and anonymous on the node's address. A serving
  # pair from the node CA, and only clients holding a pair from the same CA
  # (the apiserver, the console, stormcluster) are answered. Tier-0 is mounted
  # read-only at /etc/stormcert. The pairs are minted by the apiserver golden;
  # until they exist fastetcd exits and stormd restarts it.
  "--cert-file", "/etc/stormcert/fastetcd.crt",
  "--key-file", "/etc/stormcert/fastetcd.key",
  "--trusted-ca-file", "/etc/stormcert/ca.crt",
  "--client-cert-auth",
  # Mutual TLS between members on the peer port too (#350, fastetcd#23): raft
  # between masters was plaintext and unauthenticated. One pair, serverAuth
  # and clientAuth, from `stormcert-agent peer` (stormcert#70): issued by the
  # node CA before a join, and on a joined node the adopted cluster
  # certificate with ca.crt set to the cluster's anchors, so members on
  # different nodes trust each other. fastetcd refuses a plaintext peer URL
  # while this is on, so stormcluster's [etcd] peer_scheme is "https" in the
  # same release.
  "--peer-cert-file", "/etc/stormcert/etcd-peer.crt",
  "--peer-key-file", "/etc/stormcert/etcd-peer.key",
  "--peer-trusted-ca-file", "/etc/stormcert/ca.crt",
  "--peer-client-cert-auth",
  # Prometheus /metrics on every address, not just loopback: WAL fsync,
  # checkpoint and group-commit times are read off the node by stormcentral's
  # probes, which may not ssh in (#242). The listener serves /metrics and
  # nothing else (no client API), read-only. 0.0.0.0 rather than ${NODE_IP}
  # so the node's own scraper (deploy/metrics/ironprom-node.yml) keeps
  # reading 127.0.0.1:2381. fastetcd's flag is singular and takes host:port.
  "--listen-metrics-url", "0.0.0.0:2381",
]
on_failure = "restart"
on_exit = "restart"

# No liveness here (owner 2026-10-10, #523): "liveness should be done by
# kubernetes; liveness from stormd is obsolete". stormd has ignored the old
# liveness table since stormd#48, and this runs as a stormd process in one of
# PID 1's containers, not a kubelet pod, so nothing kills it for being slow to
# answer: a large store takes as long to open as it takes.

# API health (#458, stormd#49): whether the store answers. /readyz runs etcd's checks (leader, alarms, a
# read; fastetcd#69) over the client port's mutual TLS, presenting the
# apiserver's etcd client pair. Slow and stalled are logged and kept, never
# acted on: restarting the datastore takes the cluster's store with it.
[[process.api]]
name = "readyz"
url = "https://127.0.0.1:2379/readyz"
p99_ms = 50
timeout_secs = 5
client_cert_file = "/etc/stormcert/apiserver-etcd-client.crt"
client_key_file = "/etc/stormcert/apiserver-etcd-client.key"
CONF
# The data dir from env, so a node that joins or is promoted starts on a fresh
# one that stormcluster writes into env.d/fastetcd (#282, stormcluster#21).
env_default_flag "$FE_STAGE/etc/stormd/config.toml" fastetcd --data-dir FASTETCD_DATA_DIR || exit 1
# And its membership (#635, stormcluster#21): a promoted or joining master is
# a new member of an existing cluster, so stormcluster writes FASTETCD_NAME,
# FASTETCD_INITIAL_CLUSTER and FASTETCD_INITIAL_CLUSTER_STATE into
# env.d/fastetcd beside the data dir. fastetcd reads all three from its
# environment; the defaults are its own, so an SNO starts exactly as before:
# `default`, empty (a cluster of one) and `new`. Its raft timing too (#648):
# until fastetcd#167 separates the replication timeout from the heartbeat, a
# member on an HDD/SMR disk falls behind at 250/1000 ms; stormcluster sets
# FASTETCD_HEARTBEAT_INTERVAL=1000 and FASTETCD_ELECTION_TIMEOUT=5000 for
# such a master. Not everywhere: a lone member waits one election timeout
# for its own vote at every start, so 5000 would cost every SNO ~4 s a boot. Added to the same
# env_default table, so the static pod's placer and an old stormpump's
# stormd unit both honour them.
python3 - "$FE_STAGE/etc/stormd/config.toml" << 'PY' || exit 1
import re, sys
path = sys.argv[1]
text = open(path).read()
pat = re.compile(r'^env_default = \{ FASTETCD_DATA_DIR = "([^"]*)" \}$', re.M)
if not pat.search(text):
    print("   fastetcd: no env_default (stormd without it): membership stays fastetcd's defaults")
    sys.exit(0)
extra = ('FASTETCD_NAME = "default", FASTETCD_INITIAL_CLUSTER = "", FASTETCD_INITIAL_CLUSTER_STATE = "new", '
         'FASTETCD_HEARTBEAT_INTERVAL = "250", FASTETCD_ELECTION_TIMEOUT = "1000"')
text = pat.sub(lambda m: f'env_default = {{ FASTETCD_DATA_DIR = "{m.group(1)}", {extra} }}', text, count=1)
open(path, "w").write(text)
print("   fastetcd: env.d may set FASTETCD_NAME, FASTETCD_INITIAL_CLUSTER, FASTETCD_INITIAL_CLUSTER_STATE (#635), FASTETCD_HEARTBEAT_INTERVAL, FASTETCD_ELECTION_TIMEOUT (#648)")
PY
# Its static pod (#559), from the config above: the kubelet runs it, boot.d's
# fastetcd task places it. The config stays for a stormpump from before.
# The templates' probes (deploy/static-pods/, #596): startup every 1 s × 600,
# readiness every 2 s. stormcentral's stage key sees only this file
# (stormcentral#515), so a template change is said here too.
python3 "$(cd "$(dirname "$0")" && pwd)/static-pods/gen-static-pod.py" "$FE_STAGE" fastetcd "$(cd "$(dirname "$0")" && pwd)/static-pods/etcd.yaml" || exit 1
# The empty FASTETCD_INITIAL_CLUSTER default needs the placer that allows an
# empty value where the default is empty (#635, a7ac474): an older stormpump's
# static-pod.sh refuses the etcd pod. So this golden ships with a stormpump
# from then on (stormcentral#668); the first ones are stormcos@a146a8e's.
echo "@@SHIPS_WITH fastetcd stormpump@>=golden-stormpump-b954ec5b4ade"
golden_stormd fastetcd 64M "$FE_STAGE" "fastetcd@$(src_commit fastetcd)"
fi   # wanted fastetcd


# The control plane, static, with no distribution under it.
#
# The released images are Distroless — Debian — and the binary inside them is a
# dynamically linked PIE, so the base has to be there: 12 MB of apiserver on
# 26 MB and 1,280 files of glibc, documentation, licences and dictionaries that
# a control-plane process never opens. Built for musl instead, the same
# apiserver is a 12 MB static binary that needs nothing at all, which is the
# choice stormblock, stormpump and stormd already made.
#
# It is not only size. A dynamically linked binary boots if and only if its
# loader and libraries are exactly where it expects them, and this stack has
# spent a day on failures of that shape. A static binary in a golden has one
# file to be wrong about.
#
# Built from source here because the *release* ships Distroless images. When
# rustkube publishes static musl artifacts this goes back to consuming them —
# see rustkube#50.
if ! wanted_any rustkube-apiserver rustkube-controller-manager rustkube-scheduler; then
    :
elif [ -d "$RUSTKUBE_SRC" ]; then
    ( cd "$RUSTKUBE_SRC" && cargo build $(profile_flag "$RUSTKUBE_SRC") --quiet --locked --target x86_64-unknown-linux-musl )

    bin="$(musl_bin "$RUSTKUBE_SRC" kube-apiserver)"
    if ! wanted rustkube-apiserver; then
        :
    elif [ -x "$bin" ]; then
        echo "== rustkube-apiserver =="
        stage=$(mktemp -d); stormdbase_stage "$stage"
        cp "$bin" "$stage/usr/bin/kube-apiserver"; chmod 755 "$stage/usr/bin/kube-apiserver"
        # The stormcert server's config (#286): the external CSR signer. Flags
        # given beside --config (tier, data dir, tier-0, listen) override it.
        cat > "$stage/etc/stormcert-server.toml" << 'CONF'
# stormcert server (the apiserver golden's `stormcert` process), stormcos#286.
# Both required in a config file whatever the flags say; the values are what
# the server ran with before it had one (--tier cluster, the default domain).
tier = "cluster"
trust-domain = "localdomain"

[kubernetes]
server = "https://127.0.0.1:6443"
ca-file = "/data/stormcert/ca.crt"
cert-file = "/data/stormcert/stormcert-signer.crt"
key-file = "/data/stormcert/stormcert-signer.key"

[csr-signer]
interval = "5s"
[csr-signer.signers]
# The test runner's client pairs (stormcentral#464), approved by the runner.
"kubernetes.io/kube-apiserver-client" = "root"
# Kubelet pairs, for when a kubelet files CSRs: today its client and serving
# pairs are minted into tier-0 (#76, #81), so none come. No Policy approves
# them, so a kubelet CSR stays Pending for a person.
"kubernetes.io/kube-apiserver-client-kubelet" = "root"
"kubernetes.io/kubelet-serving" = "root"
# SQLair's serving pairs (#1764, sqlair-operator#2), signed by the node CA, which
# every pod trusts as its ServiceAccount ca.crt (kube-root-ca.crt). Only the
# policy sqlair-operator-serving below approves them.
"storm.io/sqlair-serving" = "root"

[revocation]
# The apiserver loads crl/root.crl (#481), so a revocation (stormcluster's
# split, POST /api/v1/revocations) is really enforced: answer 201, not 501.
apiserver-enforces = true


[forge]
# Every SNO is a forge (stormblock#287), #490, stormcert#78/#81: it mints the
# forge CA, approves and signs storm.io/forge-node and forge-client CSRs, and
# gives its engine the CA and a bootstrap token, which the engine hands to every
# node booting from it. Its start needs no apiserver, so the CRL the apiserver
# waits for is written first (stormcert#135). The engine is plain on loopback
# over https against the node CA (#374); the engine also answers plain while
# tls_mode is optional. The bearer is kube-system/stormcert-forge (84-forge-signer.yaml),
# read on every call. apiserver-ca-file: this apiserver's certificate is from the
# node CA, not the forge CA, so a booting node is told both, apart (stormcert#136).
signer = "forge"
engine-url = "https://127.0.0.1:9090"
engine-ca-file = "/data/stormcert/ca.crt"
engine-token-file = "/data/stormcert/stormcert-forge.token"
apiserver-ca-file = "/data/stormcert/ca.crt"

# Zero-touch forge onboarding (#1553, stormcentral#1676, stormcert#171): stormcentral
# gets `CN=stormcentral, O=stormcentral:forge` from this node's CA with nobody
# approving. The first certificate is filed through the install's bootstrap
# token (group system:bootstrappers:stormcentral, stormpump#320); renewals are
# filed over mTLS with the one it holds (99-stormcentral-forge.yaml lets that
# group create and get CSRs).
# - Nothing else is signed: exactly that CN and O, no SANs, 720 h at most.
# - Any other requester waits for a person.
# Seeded at every start (stormcert#129): the file wins for these names, and a
# bad entry stops the server rather than signing with a looser one.
[[policy]]
name = "stormcentral-forge-first"
signer = "kubernetes.io/kube-apiserver-client"
matches = { requesterGroups = ["system:bootstrappers:stormcentral"], usages = ["clientAuth"] }
allow = { subjectPattern = "^stormcentral$", organizations = ["stormcentral:forge"], noSans = true, maxDuration = "720h" }

[[policy]]
name = "stormcentral-forge-renew"
signer = "kubernetes.io/kube-apiserver-client"
matches = { requesterGroups = ["stormcentral:forge"], usages = ["clientAuth"], subjectPattern = "^stormcentral$" }
allow = { subjectPattern = "^stormcentral$", organizations = ["stormcentral:forge"], noSans = true, maxDuration = "720h" }

# A named client is issued by stormcentral's enrolled identity only (#1709,
# stormcert#188). The client key stays with the CLI or browser. Each requested O
# is one scope; it never carries stormcentral:forge, whose binding is admin.
# stormcert refuses a wider CN, O, SAN or lifetime (refuseOverMaxDuration: a
# longer expirationSeconds is denied, not capped).
#
# matches.subjectPattern on this policy and on stormcentral-forge-renew (#1712):
# both match the same requester group, and a matching policy's deny wins, so
# without it each denied the other's subjects, stormcentral's own renewal
# included. Each now matches only its own CNs.
#
# delegate.revoke: stormcentral (O=stormcentral:forge, its node-CA client pair)
# lists and revokes what *this policy* approved, at :9098
# /api/v1/delegations/stormcentral-forge-named-client, and nothing else: not its
# own certificate, not POST /api/v1/revocations, policies or signers. A revoked
# name is retired until an admin releases it. The node CA's CRL carries it.
[[policy]]
name = "stormcentral-forge-named-client"
signer = "kubernetes.io/kube-apiserver-client"
matches = { requesterGroups = ["stormcentral:forge"], usages = ["clientAuth"], subjectPattern = "^forge-client:" }
allow = { subjectPattern = "^forge-client:[a-z0-9][a-z0-9-]{0,62}$", organizations = ["stormcentral:forge-client:read", "stormcentral:forge-client:map", "stormcentral:forge-client:seal"], noSans = true, maxDuration = "720h", refuseOverMaxDuration = true }
delegate = { revoke = true }

# SQLair's serving certificates (#1764, sqlair-operator#2, stormcert#220). The
# operator files a CSR per SqlAirInstance for `<instance>.<namespace>.svc` and
# `.svc.cluster.local`, CN the first, with serverAuth, and mounts the pair in
# the instance's pods. Clients verify it with the root every pod already has.
# - Only ServiceAccount kube-system/sqlair-operator: requesterUsernames. Its
#   group is every kube-system ServiceAccount's, so another one in it is denied.
# - Only `<name>.<namespace>.svc[.cluster.local]`, for the CN and every DNS SAN:
#   dnsPattern, matched whole, so a deeper name (`a.b.ns.svc`) is denied.
# - Never the apiserver's names: the root signs both, and a pod would take one
#   for the apiserver. No IP SANs (none is the operator's own address).
# - serverAuth only (`digital signature` and `key encipherment` are not
#   usages here); 720 h at most, the operator's 30 days.
[[policy]]
name = "sqlair-operator-serving"
signer = "storm.io/sqlair-serving"
matches = { requesterGroups = ["system:serviceaccounts:kube-system"], requesterUsernames = ["system:serviceaccount:kube-system:sqlair-operator"], usages = ["serverAuth"] }
allow = { dnsPattern = '[a-z0-9]([-a-z0-9]*[a-z0-9])?\.[a-z0-9]([-a-z0-9]*[a-z0-9])?\.svc(\.cluster\.local)?', dnsExclude = ["kubernetes.default.svc", "kubernetes.default.svc.cluster.local"], dnsSuffixes = ["svc", "svc.cluster.local"], maxDuration = "720h" }

# ktest's fleet issuer (#1826, stormcert#223, ktest#48). ktest's coordinator
# holds one client pair from this node's CA (CN ktest-fleet-issuer, O
# ktest:fleet-issuer) and signs its nodes' CSRs with it at :9098
# /api/v1/delegations/ktest-fleet/certificates: a forge client `ktest:<node>`,
# or a serving pair for `<node>.g16.lo` and ktest.g8.lo. It lists and revokes
# what it issued, and does nothing else.
# - `.g16.lo` only (owner, 2026-12): `.g8.lo` would cover stormcentral and
#   every other host on the main LAN.
# - On every node, and inert there: it answers only a certificate from that
#   node's own CA, which is minted by an admin, on forge1 alone (docs/FORGE.md).
# - delegate.issue is an endpoint's permission: ordinary CSRs skip this policy.
[[policy]]
name = "ktest-fleet"
signer = "root"
matches = { requesterGroups = ["ktest:fleet-issuer"], requesterUsernames = ["ktest-fleet-issuer"] }
allow = { dnsSuffixes = [".g16.lo"], maxDuration = "720h" }
delegate = { issue = true, revoke = true }

# The issuer's own pair: filed and renewed by a stormcert admin, for 30 days
# (an admin's request no policy matches gets a day). matches.subjectPattern is
# what keeps this off everything else: a matching policy's deny wins, so without
# it every other client certificate an admin files on `root` would be refused
# (as #1712).
[[policy]]
name = "ktest-fleet-issuer-bootstrap"
signer = "root"
matches = { requesterGroups = ["stormcert:admins"], usages = ["clientAuth"], subjectPattern = "^ktest-fleet-issuer$" }
allow = { subjectPattern = "^ktest-fleet-issuer$", organizations = ["ktest:fleet-issuer"], noSans = true, maxDuration = "720h" }
CONF
        cat > "$stage/etc/stormd/config.toml" << 'CONF'
[general]
name = "rustkube-apiserver"
log_dir = "/var/log/stormd"

[api_health]
# This container's API health for PID 1's node summary (#458, stormd#52):
# stormd writes its probes' states here, and the unit binds health.d in.
state_file = "/run/stormpump/health.d/rustkube-apiserver.json"

[api]
bind = "0.0.0.0:9082"

# Mint this node's own certificate authority and the apiserver's serving
# certificate, once, before anything can use them.
#
# `stormcert-agent init` is idempotent: a node that already has tier-0 keeps
# it, so this runs on every boot and issues on the first. The key is generated
# here and never leaves — that is the whole point of tier-0, and why the
# certificate cannot be built into the image.
#
# The SANs are what make it usable rather than merely valid. `10.96.0.1` is the
# `kubernetes` Service address that client-go dials from inside a pod, and it
# is an *IP* SAN: a certificate with DNS names alone fails hostname
# verification for every in-cluster caller, and reports a TLS error rather than
# a missing name.
#
# on_exit = "stop" because this is a task, not a service. The apiserver waits
# for it by name.
[[process]]
name = "stormcert-init"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "apiserver",
  "--dns", "kubernetes,kubernetes.default,kubernetes.default.svc,kubernetes.default.svc.cluster.local,localhost",
  "--ip", "10.96.0.1,${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
# `fail` rather than `restart`: if the node cannot mint its own certificate,
# the apiserver must not start. Serving without TLS is the thing this replaces,
# and retrying a deterministic failure forever only hides it.
on_failure = "fail"
on_exit = "stop"

# The ServiceAccount token signing key.
#
# Without a durable one the apiserver mints an ephemeral per-process key, so
# every token in the cluster stops validating the moment it restarts — and the
# pods holding them fail authentication against a control plane that looks
# healthy. A key, not a certificate: nothing here has an identity to prove.
[[process]]
name = "stormcert-sa"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "keypair",
  "--name", "sa-token",
  "--out-dir", "/data/stormcert",
]
on_failure = "fail"
on_exit = "stop"
# No depends_on (#270): its RSA key is made under a tier-0 lock and written by
# rename (stormcert 32b8255), so it overlaps stormcert-init instead of following it.

# A token for kube-system/node-admin (cluster-admin, bootstrapped by rustkube),
# signed with the key above, for `sc` in the node's ssh login (stormcos#60).
# The fedora container reads it read-only and /etc/profile.d/sc.sh puts it in
# ~/.sc/config.toml. It never leaves the node.
#
# Idempotent (stormcert#5): a token that still verifies is kept; it is
# re-minted only when the SA key changed or it has used 80% of its ten-year
# life, and written 0600 by rename, so a login never reads half of one.
# `stormcertctl node-admin-token --tier0 /data/stormcert --write` rotates it.
#
# `ignore`, not `fail`: failing here would fail this container, and an
# apiserver refused because a login convenience could not be minted is the
# wrong trade. The failure is in this container's log, and the login simply
# gets no config.
[[process]]
name = "stormcert-node-admin"
command = "/usr/bin/stormcert-agent"
args = ["--tier0", "/data/stormcert", "node-admin-token"]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The RDP gateway's token (#69): kube-system/stormrdp, which RBAC lets do one
# thing, `create tokenreviews`, so stormrdp can ask who a login's token
# belongs to. Written to tier-0 (0600), where stormrdp reads it read-only.
# `ignore`, like node-admin: an apiserver refused over a gateway's token is
# the wrong trade, and a missing token makes a cluster login answer 502.
[[process]]
name = "stormcert-sa-stormrdp"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-rdp/stormrdp",
  "--out", "/data/stormcert/stormrdp.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormcluster's token (#278): kube-system/stormcluster, bound to
# stormcos:stormcluster (87-stormcluster.yaml): the cluster.storm.io objects,
# their CRDs, and cordon/evict/delete of Nodes and Pods for drain and split.
# stormcluster reads it read-only as kube.token_file. `ignore`, like stormrdp.
[[process]]
name = "stormcert-sa-stormcluster"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-cluster/stormcluster",
  "--out", "/data/stormcert/stormcluster.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormlb's token (#395, 85-stormlb.yaml): storm-lb/stormlb, the router's own
# identity for HTTPRoutes and their backends ([router] token_file, stormlb#33).
# `ignore`, like stormcluster's: a router with no token routes what it routed.
[[process]]
name = "stormcert-sa-stormlb"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-lb/stormlb",
  "--out", "/data/stormcert/stormlb.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormipmi's token (#380, 86-stormipmi.yaml): storm-ipmi/stormipmi, the
# BareMetalHost controller's own identity ([kube] tokenFile, the stormipmi
# side). `ignore`, like stormlb's: until its config names the file it calls
# as it did before.
[[process]]
name = "stormcert-sa-stormipmi"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-ipmi/stormipmi",
  "--out", "/data/stormcert/stormipmi.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormfn's token (#636, 98-stormfn.yaml): kube-system/stormfn, the functions
# controller's (stormfn.toml token_file). `ignore`, like stormrdp: a function
# platform nobody uses yet is no reason to hold the apiserver back.
[[process]]
# The forge server's bearer for its engine (#490, 84-forge-signer.yaml).
name = "stormcert-sa-stormcert-forge"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-cert/stormcert-forge",
  "--out", "/data/stormcert/stormcert-forge.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

[[process]]
name = "stormcert-sa-stormfn"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-fn/stormfn",
  "--out", "/data/stormcert/stormfn.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormblock's token (#296, 88-storage-identities.yaml): the engine's own, for its TokenReview and SubjectAccessReview of bearers.
[[process]]
name = "stormcert-sa-stormblock"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-block/stormblock",
  "--out", "/data/stormcert/stormblock.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormdrive's token (#296, 88-storage-identities.yaml): slab format and drive close on the engine, as storage-admin.
[[process]]
name = "stormcert-sa-stormdrive"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-drive/stormdrive",
  "--out", "/data/stormcert/stormdrive.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormstorage's token (#296, 88-storage-identities.yaml): arrays and members on the engine, as storage-admin.
[[process]]
name = "stormcert-sa-stormstorage"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-storage/stormstorage",
  "--out", "/data/stormcert/stormstorage.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormimds's token (#330, 93-stormimds.yaml): the kubelet's
# GET /vmInstance/{address}, which answers guests' metadata. The kubelet
# authenticates it by TokenReview and does not authorise (rustkube-node#180).
[[process]]
name = "stormcert-sa-stormimds"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-imds/stormimds",
  "--out", "/data/stormcert/stormimds.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# vmimages' token (#241, 98-vmimages.yaml): its own identity, for other
# nodes' engines (storage-user) and, once its registry config names it, the
# apiserver in place of anonymous admin (#76).
[[process]]
name = "stormcert-sa-vmimages"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-vmimages/vmimages",
  "--out", "/data/stormcert/vmimages.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormraid's token (#293, 94-stormraid.yaml): the RaidSet controller
# (`stormraid daemon --kube`) reads and keeps status on storage.storm.io's
# RaidSet/RaidPool/RaidSpare as kube-system/stormraid.
[[process]]
name = "stormcert-sa-stormraid"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-raid/stormraid",
  "--out", "/data/stormcert/stormraid.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormport's token (#960, 99-stormport.yaml): each node's NetworkPort
# controller (stormpump#236) as kube-system/stormport.
[[process]]
name = "stormcert-sa-stormport"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-port/stormport",
  "--out", "/data/stormcert/stormport.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The node registry's token (#1043, 95-registry.yaml): every node's registry is
# the registry.storm.io Image controller (stormblock-registry#187), as
# kube-system/registry. 10-registry reads it from /etc/stormcert at each request.
[[process]]
name = "stormcert-sa-registry"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-registry/registry",
  "--out", "/data/stormcert/registry.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# Live migration's credential for the cluster stormstorage (#682,
# stormstorage#117, 88-storage-identities.yaml): kube-system/vm-migration, which
# may only create and update vmmigrations. The kubelet sends it as its
# --stormstorage-token-file; the leader reviews it at the apiserver. A worker
# gets the cluster's token for it from its join (stormcluster service_tokens).
[[process]]
name = "stormcert-sa-vm-migration"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "kube-system/vm-migration",
  "--out", "/data/stormcert/vm-migration.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The console's own apiserver identity (#802, #76 step 2, 89-stormconsole.yaml):
# kube-system/stormconsole, with the rights stormconsole names (its watches and
# listed writes, and signing users in from storm-users). The console reads it as
# `[kubernetes] token_file`; until its registry config names the file (with #200)
# nothing presents it. Not console-admin.token, which is :9094's bearer and is
# bound to nothing. `ignore`, like the others.
[[process]]
name = "stormcert-sa-stormconsole"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-console/stormconsole",
  "--out", "/data/stormcert/stormconsole.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The node scraper's token (#384, 95-ironprom.yaml): kube-system/ironprom, bound
# to system:monitoring, for the control plane's /metrics (rustkube#90).
[[process]]
name = "stormcert-sa-ironprom"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-ironprom/ironprom",
  "--out", "/data/stormcert/ironprom.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# cadvisor's own token (#143, cadvisor#27, 96-cadvisor.yaml): it reviews each
# caller's bearer (TokenReview + SubjectAccessReview, system:auth-delegator).
# Nothing reads it until cadvisor's argv turns review on (step 2 on #143).
[[process]]
name = "stormcert-sa-cadvisor"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-cadvisor/cadvisor",
  "--out", "/data/stormcert/cadvisor.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The apiserver's token for scraping each node's cadvisor (metrics.k8s.io,
# rustkube --cadvisor-token-file; #143): get nodes/metrics only.
[[process]]
name = "stormcert-sa-cadvisor-scraper"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-cadvisor/cadvisor-scraper",
  "--out", "/data/stormcert/cadvisor-scraper.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormfw's token (#877, 95-stormfw.yaml): the node host firewall's controller
# (HostFirewallPolicies to the backend's cluster-wide policy). Its image's
# kubeconfig names it as a tokenFile.
[[process]]
name = "stormcert-sa-stormfw"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-fw/stormfw",
  "--out", "/data/stormcert/stormfw.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# sectionsystems' token (#227, 96-sectionsystems.yaml): the Event on its Node
# after each verification pass (get nodes, create events in default).
[[process]]
name = "stormcert-sa-sectionsystems"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-sectionsystems/sectionsystems",
  "--out", "/data/stormcert/sectionsystems.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The console's own bearer (#200): the node's admin credential for :9094, one
# per node, minted here rather than written into the console's golden, which
# every node shares and forge publishes. The console reads it from tier-0
# (`[api] auth_token_file`, stormconsole#102), and an admin reads it over ssh
# from the login container, which mounts tier-0 read-only. A ServiceAccount
# token, because that is what stormcert mints offline; nothing binds
# kube-system/stormconsole-admin, so it opens nothing at the apiserver.
# `ignore`, like the others: a missing token leaves the console closed, not open.
[[process]]
name = "stormcert-console-admin"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-console/stormconsole-admin",
  "--out", "/data/stormcert/console-admin.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# Client identities for the control plane (#76, stormcert#27). Without them
# the controller-manager, scheduler and kubelet reach the apiserver as
# system:anonymous, which only works because sno makes anonymous
# cluster-admin. Each is a client certificate signed by the node CA, 0600 in
# tier-0's directory; the consumers mount it read-only and read as root.
#
# Idempotent: a pair is kept while it verifies against the CA, names the same
# subject, matches its key and is short of 80% of its 365 days, and is
# re-issued otherwise, so a renamed node gets a new system:node: certificate
# at its next boot, and renewed while the node runs by `stormcert-renew`
# below (`stormcert-agent renew`, stormcert#14, #119).
#
# `ignore`, and nothing here depends on them: a one-shot that fails under
# ignore never satisfies a depends_on (stormd), so an apiserver waiting on one
# would never start. They run beside it and finish long before it answers
# /healthz, which is what every consumer waits for. A consumer whose pair is
# missing fails loudly and is restarted (the kubelet instead falls back to
# anonymous, rustkube-node#69).
#
# ${NODE_NAME} is the hostname, and the kubelet's container shares this one's
# UTS namespace, so the certificate names the node the kubelet registers.
# The stormcert server's identity on the apiserver as its CSR signer (#286):
# CN stormcert:csr-signer, which 84-csr-signer.yaml lets read Nodes, list CSRs
# and write their approval and status for the three signerNames it signs.
[[process]]
name = "stormcert-client-stormcert-signer"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "stormcert-signer", "--cn", "stormcert:csr-signer",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on, as the other client pairs (#270).

[[process]]
name = "stormcert-client-kube-controller-manager"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "kube-controller-manager", "--cn", "system:kube-controller-manager",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

[[process]]
name = "stormcert-client-kube-scheduler"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "kube-scheduler", "--cn", "system:kube-scheduler",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

[[process]]
name = "stormcert-client-kubelet"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "kubelet", "--cn", "system:node:${NODE_NAME}",
  "--org", "system:nodes",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# fastetcd's mutual TLS (#146): its serving pair, named for what clients dial
# (the node's name and address, and loopback), and a client pair for each
# process that talks to it: the apiserver, the console's datastore page, and
# stormcluster (member add/remove on join and release). fastetcd starts once
# its pair exists (it exits on a missing file and stormd restarts it).
[[process]]
name = "stormcert-serving-fastetcd"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "fastetcd",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

[[process]]
name = "stormcert-client-apiserver-etcd"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "apiserver-etcd-client", "--cn", "kube-apiserver-etcd-client",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# stormstorage's pair for fastetcd, its store on more than one node (#354,
# stormstorage#56). fastetcd has no auth on, so a pair from the CA is all it takes.
[[process]]
name = "stormcert-client-stormstorage-etcd"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "stormstorage-etcd", "--cn", "stormstorage-etcd",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

[[process]]
name = "stormcert-client-stormconsole-etcd"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "stormconsole-etcd", "--cn", "stormconsole-etcd",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# The console's pair for stormcluster's :9102 (#294, stormcluster#5,
# stormconsole#89). stormcluster lets any certificate from the node CA read
# its feed; writing the record needs the group stormcluster:nodes, so this
# pair has no organisation. Its own pair, not stormconsole-etcd's: one
# credential per server it is for.
[[process]]
name = "stormcert-client-stormconsole"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "stormconsole-client", "--cn", "stormconsole",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

[[process]]
name = "stormcert-client-stormcluster-etcd"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "stormcluster-etcd", "--cn", "stormcluster-etcd",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# stormcluster's own pairs for :9102 (#279, stormcluster#5): TLS only there,
# plain HTTP answers /healthz alone. The serving pair names the node's name and
# address; the client pair (O stormcluster:nodes) is what it presents when it
# pushes its record to another node's stormcluster. Both at the paths
# stormcluster reads by default, and it picks the serving pair up when it
# appears, so the order against stormcluster's own start does not matter.
# The console's :9094 serving pair (#200, stormconsole#48): sign-in sends a
# password, so the console serves TLS once its registry config names this pair
# ([api] tls_cert_file/tls_key_file). The node's name and address, and
# 127.0.0.1 (stormconsole#104: the console calls itself and the registry on
# loopback). The console unit binds tier-0 read-only already. Minted now, used
# when the config turns sign-in on; until then nothing reads it.
[[process]]
name = "stormcert-serving-stormconsole"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "stormconsole-serving",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

[[process]]
name = "stormcert-serving-stormcluster"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "stormcluster-serving",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

[[process]]
name = "stormcert-client-stormcluster"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "stormcluster-client", "--cn", "stormcluster:${NODE_NAME}",
  "--org", "stormcluster:nodes",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# The kubelet's serving certificate (#81). Without it the kubelet serves
# :10250 with a self-signed pair it makes at start (rcgen), which nothing can
# verify, so the apiserver and every scraper either skip verification or fail.
# From the node CA like every other listener here, named for what callers dial:
# the node's address and name. `kubelet-serving`, not `kubelet`: a serving pair
# is written under its CN, and kubelet.crt is already the kubelet's client pair.
[[process]]
name = "stormcert-serving-kubelet"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "kubelet-serving",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# vmimages' serving pair for :9099 (#320, vmcloud-image-operator#16): TLS from
# the node CA, at the paths vmimages reads by default (api.certFile/keyFile),
# for the node's name and address and loopback. Re-read when it changes.

# kube-controller-manager's and kube-scheduler's serving pairs for :10257 and
# :10259 (#384, rustkube#90): with --tls-cert-file those ports speak HTTPS
# only, and rustkube follows the pair on disk for renewal.
[[process]]
name = "stormcert-serving-kube-controller-manager"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "kube-controller-manager-serving",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

[[process]]
name = "stormcert-serving-kube-scheduler"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "kube-scheduler-serving",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# cadvisor's :9096 serving pair (#143, cadvisor#27): the node CA, for the
# node's name and address and loopback. Unused until its argv names it.
[[process]]
name = "stormcert-serving-cadvisor"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "cadvisor",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
[[process]]
name = "stormcert-serving-registry"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "registry",
  # And the name the apiserver's aggregator verifies it by (#1557): it dials
  # the storm-registry/registry Service's ClusterIP for image.openshift.io and
  # checks <name>.<namespace>.svc. The pair is kept only for exactly these
  # names, so a node's existing pair is re-issued with it.
  # `--node-names` (#1740, stormcert#218): the node's FQDN, every global
  # address and what DNS calls each (stormcert >= ded09cf), so
  # https://forge1-p2.g16.lo:5100 and https://forge1.g16.lo:5100 verify; the
  # short name alone failed TLS. vmimages, cadvisor and the router, also dialled
  # from off the node, carry it too.
  "--dns", "${NODE_NAME},localhost,registry.storm-registry.svc",
  "--ip", "${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# The node registry's serving pair for :5100 (#355, stormblock-registry#55):
# the node CA, the node's name and address and loopback, as vmimages' below.
[[process]]
name = "stormcert-serving-vmimages"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "vmimages",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# The storage engine's serving pair for :9090 (#374, stormblock#203): the node
# CA, for the node's name and address and loopback. The stormblock golden's config
# names it. The engine starts long before this unit and picks the pair up when it
# appears (stormblock#483). Its unit binds tier-0 read-only at /etc/stormcert.
# `--node-names` (#1553, stormcert#173, stormblock#662): the pair also names the
# hostname, its FQDN and every global address, found again at each renew, so a
# caller on a second uplink (forge1's .203, server8's .114) or by FQDN
# (stormcentral: forge1.g16.lo) passes the name check. The same on the other
# pairs stormcentral dials from off the node: the apiserver, stormdrive, stormd.
[[process]]
name = "stormcert-serving-stormblock"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "stormblock",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# stormdrive's serving pair for :9092 (#352, stormdrive#19): TLS from the node
# CA at its default paths, for the node's name and address and loopback (the
# router dials it on 127.0.0.1 and verifies that IP).
[[process]]
name = "stormcert-serving-stormdrive"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "stormdrive",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# The router's certificate (#363, stormlb#14): *.storm1.<zone>, the wildcard
# the routes in 85-routes.yaml use, plus the node's name and address. stormlb
# picks it by SNI once [router.tls] is on (stormlb#21) and re-reads it when it
# changes. The zone is the one the shipped routes hard-code (g8.lo); making it
# the site's own, for the routes and this name together, is #379.
[[process]]
name = "stormcert-serving-router"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "router",
  "--dns", "*.storm1.g8.lo,${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# Hubble's server on :4244 (mutual TLS since #482, stormcos-cilium#10). Hubble clients verify the wildcard name (`default` is the cluster name).
# The pair reaches Cilium as a kube-system Secret (#327: stormcert#89 writes it).
[[process]]
name = "stormcert-serving-hubble-server"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "hubble-server",
  "--dns", "*.default.hubble-grpc.cilium.io,${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# Hubble's metrics on :9965 (mutual TLS since #482); the node scraper reads it over loopback.
# The pair reaches Cilium as a kube-system Secret (#327: stormcert#89 writes it).
[[process]]
name = "stormcert-serving-hubble-metrics"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "hubble-metrics",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# cilium-operator's metrics on :9963 (mutual TLS since #482); read over loopback.
# The pair reaches Cilium as a kube-system Secret (#327: stormcert#89 writes it).
[[process]]
name = "stormcert-serving-cilium-operator-metrics"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "cilium-operator-metrics",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# hubble-relay's client pair (#327): it dials every agent's :4244, which
# refuses a client without a node-CA certificate since #482.
[[process]]
name = "stormcert-client-hubble-relay"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "hubble-relay-client", "--cn", "hubble-relay",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# Cilium reads its TLS material only from kube-system Secrets (#327): the four
# pairs above, written there by stormcert-agent k8s-secret (stormcert#89) as
# kube-system/cilium-certs (59-cilium-certs.yaml: get/create/update on
# Secrets in kube-system). Recorded, so stormcert-renew refreshes each Secret
# after it re-issues the pair. Only where Cilium is the network (the same gate
# as its manifests: its golden at /pallets/cilium); on flowsdn each exits 0.
# Retried until the apiserver answers (on_failure restart), then done.
[[process]]
name = "stormcert-sa-cilium-certs"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "kube-system/cilium-certs",
  "--out", "/data/stormcert/cilium-certs.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# Every stormd's process API (#371, stormd#32): one serving pair per node,
# since every stormd on the node listens on the host network at the node's
# address (9081-9085, port + 100). Each golden's [api] tls_cert_file /
# tls_key_file names it once its clients present certificates (the console's
# fleet view, the node scraper, stormcentral); until then the APIs stay as
# they are (stormcos#200's rule: no blind window).
[[process]]
name = "stormcert-serving-stormd"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "stormd",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--node-names",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# stormoptions' token (#346, 98-stormoptions.yaml): the options operator's
# identity on the apiserver, in place of sno's anonymous admin.
[[process]]
name = "stormcert-sa-stormoptions"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-options/stormoptions",
  "--out", "/data/stormcert/stormoptions.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The ssh-keys reporter's token (#521, 98-ssh-keys.yaml): config maps in
# kube-system, to publish which keys this node lets in.
[[process]]
name = "stormcert-sa-ssh-keys"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-control/ssh-keys",
  "--out", "/data/stormcert/ssh-keys.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormupdate's token (#208, 99-stormupdate.yaml): the cluster updater's own
# identity, for the apiserver and for the engine's release verbs (stage,
# activate, discard, rollback), which the engine reviews (stormupdate#12).
[[process]]
name = "stormcert-sa-stormupdate"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-update/stormupdate",
  "--out", "/data/stormcert/stormupdate.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# stormupdate's aggregated listener (#1637, stormupdate#80): update.storm.io
# Releases through the apiserver. Its [aggregated] cert_file/key_file, read in
# its container through the read-only tier-0 bind. The aggregator verifies it
# as stormupdate.storm-update.svc (the Service in 99-stormupdate-api.yaml).
# stormupdate re-reads the pair when it changes and serves nothing until it
# exists.
[[process]]
name = "stormcert-serving-stormupdate"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "stormupdate",
  "--dns", "${NODE_NAME},localhost,stormupdate.storm-update.svc",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# stormgit's HTTPS (#1542, stormgit#80): stormfn reaches
# https://stormgit.stormgit.svc trusting only the cluster CA, and stormgit
# serves the pair from the Secret stormgit/stormgit-tls, which stormgit-secret
# below writes. Server names only: a pod reaches it by the Service's name.
[[process]]
name = "stormcert-serving-stormgit"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "serving",
  "--cn", "stormgit",
  "--dns", "stormgit.stormgit.svc,stormgit.stormgit.svc.cluster.local",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# The stormgit-tls writer's token (#1542): kube-system/stormgit-certs, whose
# rights in `stormgit` come with the option's own manifest (stormgit's
# deploy/stormgit.yaml, Role stormgit-certs), so it has none where the option
# is off.
[[process]]
name = "stormcert-sa-stormgit-certs"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "kube-system/stormgit-certs",
  "--out", "/data/stormcert/stormgit-certs.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# The caBundle injector's token (#1637, #1557, stormcert#178): may get and
# patch only the aggregated APIServices it keeps (95-apiservice-cabundle.yaml).
[[process]]
name = "stormcert-sa-stormcert-cabundle"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "sa-token", "--serviceaccount", "storm-cert/stormcert-cabundle",
  "--out", "/data/stormcert/stormcert-cabundle.token",
]
on_failure = "ignore"
on_exit = "stop"
depends_on = ["stormcert-sa"]

# fastetcd's peer pair (#350, stormcert#70): serverAuth + clientAuth with the
# node's names, for raft between members. Before a join it is issued from the
# node CA; on a joined node it is the adopted cluster certificate and ca.crt
# the cluster's anchors. Recorded, so renew keeps it.
[[process]]
name = "stormcert-peer-etcd"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "peer",
  "--name", "etcd-peer",
  "--cn", "${NODE_NAME}",
  "--dns", "${NODE_NAME},localhost",
  "--ip", "${NODE_IP},127.0.0.1",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# The node scraper's client pair (#352, #64): ironprom reads stormdrive's
# :9092 with it (deploy/metrics/ironprom-node.yml). stormdrive serves reads to
# any node-CA client certificate; no group, so it is no one's admin.
[[process]]
name = "stormcert-client-ironprom"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "ironprom-client", "--cn", "ironprom",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"
# No depends_on: the agent creates tier-0 under its own lock if init has not
# yet (stormcert 32b8255), so this runs beside stormcert-init (#270).

# The apiserver's front-proxy identity (#1557, rustkube#83): the client pair
# it presents to aggregated API servers (the node registry's image.openshift.io,
# stormblock-registry#235) when it says who asked in X-Remote-User/-Group.
# From the node CA, as every client pair here: that adds no trust, since the
# apiserver already takes any node-CA client certificate as its CN
# (--client-ca-file). What makes it the front proxy is its CN, which both the
# apiserver's --requestheader-allowed-names and the registry's
# SBREGISTRY_REQUESTHEADER_ALLOWED_NAMES name. No group: it is no one's admin.
[[process]]
name = "stormcert-client-front-proxy"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "client", "--name", "front-proxy-client", "--cn", "front-proxy-client",
  "--out-dir", "/data/stormcert",
]
on_failure = "ignore"
on_exit = "stop"

# The certificate plane, running.
#
# Everything above this is a one-shot: `stormcert-agent` mints what the
# apiserver needs and exits, which is right for a task and leaves nobody
# minding the result. A certificate issued at first boot with a year's
# validity is fine on day one and a silent outage on day three hundred and
# sixty six, and the count of certificates on a node only goes up — every
# service that gains an identity gains one of these.
#
# So the server runs: it holds the cluster CA and exposes the API the rest of
# the platform asks through. It does **not** renew this node's certificates:
# that is `stormcert-agent renew` (stormcert#14), the `stormcert-renew`
# process below (#119). The node CA lasts 3650 days. `--tier cluster`
# because a node is not the site: the site tier signs intermediates rarely and
# sits on no critical path, and putting it here would make every node a root.
#
# It shares `/data/stormcert` with the agent deliberately — that is tier-0,
# the release-independent volume opened before the network, holding the key
# that never leaves this node. The agent creates it on first boot; this keeps
# it current afterwards.
#
# `restart` rather than `fail`: unlike the initial mint, a renewal plane that
# is briefly down is not a reason to refuse to serve. What is already issued
# stays valid, and the node keeps working while this comes back.
[[process]]
name = "stormcert"
command = "/usr/bin/stormcert"
# `--tier0` too (#289, stormcert#49): the server's bootstrap signer is then
# the agent's node CA (`node-ca.{crt,key}.pem` in tier-0, read on every load,
# never minted or copied), so its API and admin certificates and everything it
# signs chain to /data/stormcert/ca.crt, the CA every consumer on the node
# already trusts. One CA per node. On a node that has joined a cluster
# (`enrollment.json`) it refuses to start and refuses to sign.
#
# HTTPS since stormcert#9, with a serving certificate from its own CA that
# covers localhost, loopback and the host name. `--tls-name ${NODE_IP}` adds
# the node's address, which is how other nodes dial it: stormcluster's
# coordinator creates join Enrollments at https://<seed-ip>:9098
# (stormcluster#6), and without the address in the certificate that
# handshake fails (#148).
#
# And the apiserver's external CSR signer (#286, stormcert#51): with
# /etc/stormcert-server.toml's [csr-signer] it signs the cluster apiserver's
# CSRs for kube-apiserver-client, kube-apiserver-client-kubelet and
# kubelet-serving with `root`, the node CA (#289), which the apiserver trusts
# as its client CA. The controller-manager leaves those three alone
# (--csr-external-signer-names, rustkube#199). Its [kubernetes] identity is
# the stormcert-signer pair minted below, which it reads once at start, so it
# waits for that mint. HOSTNAME: stormcert's identity and [forge]'s own node
# name default to it (#490), and a container's environment needn't carry it.
env = { HOSTNAME = "${NODE_NAME}" }
args = [
  "--config", "/etc/stormcert-server.toml",
  "--tier", "cluster",
  "--data-dir", "/data/stormcert",
  "--tier0", "/data/stormcert",
  "--listen", "0.0.0.0:9098",
  "--tls-name", "${NODE_IP}",
]
on_failure = "restart"
on_exit = "restart"
depends_on = ["stormcert-init", "stormcert-client-stormcert-signer"]

# API health (#458): /readyz answers only if its store does.
[[process.api]]
name = "readyz"
url = "https://127.0.0.1:9098/readyz"
p99_ms = 200
timeout_secs = 10
restart_after_stalled_secs = 600

# The apiserver's client trust (#572, stormcert#118): forge's CA beside the
# node CA, so stormcentral's forge-CA certificate (CN stormcentral, O
# stormcentral:checks, stormcert#117) authenticates and 99-stormcentral-checks
# authorizes it. `forge-trust` keeps forge's CA in tier-0 (seeded from
# /run/stormblock/forge/ca.crt on a boot that claimed from a forge, kept for
# local boots) and writes `client-ca.crt` (node CA and anchors, plus forge's
# CA only while a current forge CRL is held) and `client.crl` (forge's CRL,
# else an empty one from the node CA). Both always exist, which matters:
# rustkube's apiserver waits for every --client-crl-file at start (#260).
#
# No --crl-url: forge moves (#187), so forge-trust derives it from the claim's url
# (https://<forge>:9098/api/v1/crl/forge, stormcert#124) and keeps it for local
# boots, checking the TLS against the claim's apiserver-ca.crt (stormcert#136).
# Without a CRL forge's CA stays out, failing closed for forge's certificates and
# never for the node's own. Long-running: it re-signs the node's empty CRL at half
# its week and picks up forge's when it has one.
[[process]]
name = "stormcert-forge-trust"
command = "/usr/bin/stormcert-agent"
# --node-crl (#481, stormcert fa95bf2): while forge's CRL is not in use,
# client.crl is a checked copy of the server's node-CA CRL, not an empty one.
# webpki checks a certificate against only the first CRL of its issuer, so an
# empty node-CA client.crl ahead of crl/root.crl would hide every revocation.
args = ["--tier0", "/data/stormcert", "forge-trust", "--node-crl", "/data/stormcert/crl/root.crl"]
on_failure = "restart"
on_exit = "restart"
depends_on = ["stormcert-init"]

# This node's certificate from the forge it booted from (#486, stormcert#79/#128).
# Long-running, on every node: it reads /run/stormblock/forge at each step and
# idles (status.json `no-forge`) while there is none, so nothing is wrong on a
# node with no forge. It sends nothing to an apiserver that does not verify
# against forge's CA. Serial and MACs come from /sys. --release is left out: argv
# can't read /etc/stormcos/release and it only fills an annotation.
[[process]]
name = "stormcert-forge-enroll"
command = "/usr/bin/stormcert-agent"
args = ["--tier0", "/data/stormcert", "forge-enroll", "--state-dir", "/system-data/identity", "--node-name", "${NODE_NAME}"]
on_failure = "restart"
on_exit = "restart"
depends_on = ["stormcert-init"]

[[process]]
name = "apiserver"
command = "/usr/bin/kube-apiserver"
# The node's own address, not loopback.
#
# --advertise-address is what the apiserver registers as the endpoint of the
# default/kubernetes Service, and it is what every other component reads to
# find it. Advertise 127.0.0.1 and each node hands out its own loopback: a
# peer that reads the endpoint talks to itself, and a leader election run
# against a loopback apiserver elects one leader per machine — so three
# masters are three leaders and none of them is wrong from where it stands.
# The apiserver says so itself if you leave it out, which is how this was
# caught: "no --advertise-address (and --bind-addr is a wildcard): this
# apiserver will not register itself".
#
# ${NODE_IP} is filled in by stormd at spawn (see its `nodevars`), because an
# image built once and run on every node cannot contain the address of any of
# them.
#
# TLS, from the certificate this node minted for itself at first boot.
#
# **Plain HTTP is not a smaller version of this; it is a different contract.**
# client-go builds https://$KUBERNETES_SERVICE_HOST from the ServiceAccount
# environment unconditionally, so every in-cluster workload failed with "server
# gave HTTP response to HTTPS client" and each one needed a bespoke override —
# Cilium's k8s-api-server, CoreDNS's endpoint. Two workarounds for one missing
# thing, and the next workload would have needed a third.
args = [
  # fastetcd over mutual TLS (#146): the node CA, and the apiserver's own
  # client pair (minted below).
  "--etcd-servers", "https://127.0.0.1:2379",
  "--etcd-cacert", "/data/stormcert/ca.crt",
  "--etcd-cert", "/data/stormcert/apiserver-etcd-client.crt",
  "--etcd-key", "/data/stormcert/apiserver-etcd-client.key",
  "--bind-addr", "0.0.0.0",
  "--advertise-address", "${NODE_IP}",
  "--tls-cert-file", "/data/stormcert/apiserver.crt",
  "--tls-private-key-file", "/data/stormcert/apiserver.key",
  # install-config's apiToken (#256, #82): stormpump writes it at first boot
  # as /state/config/token-auth.csv (`<token>,system:admin,system:admin,
  # "system:masters"`), the admin bearer storminstall hands to sc and the
  # console. The file may be absent; rustkube re-reads it every 5 s, so a
  # first-boot write, a rotation or a removal applies without a restart
  # (rustkube#188). /state is mounted read-only in this container.
  "--token-auth-file", "/state/config/token-auth.csv",
  "--service-account-signing-key-file", "/data/stormcert/sa-token.key",
  "--service-account-key-file", "/data/stormcert/sa-token.pub",
  # Ask for a client certificate and verify it against the node CA (#76),
  # plus forge's CA while forge-trust holds its current CRL (#572): both
  # files are stormcert-forge-trust's, above, and always exist. Optional at
  # the TLS layer, so token and anonymous callers are unchanged; without it
  # the server never asks, and every client certificate is ignored.
  "--client-ca-file", "/data/stormcert/client-ca.crt",
  # And the node CA's revocations (#481, stormcert#61): the server's CRL,
  # re-signed on each revocation and read again every 30 s. The apiserver
  # waits up to 120 s at start for each file; the server writes root.crl at
  # its own start, minutes ahead of that (stage check).
  "--client-crl-file", "/data/stormcert/client.crl,/data/stormcert/crl/root.crl",
  # API aggregation's front proxy (#1557, rustkube#83): the pair it presents
  # to an aggregated API server, and what it publishes for them in
  # kube-system/extension-apiserver-authentication: the CA that signed it and
  # the one CN a backend may believe X-Remote-User from. rustkube reads the
  # pair at start and follows it on disk, so the apiserver waits for it.
  "--proxy-client-cert-file", "/data/stormcert/front-proxy-client.crt",
  "--proxy-client-key-file", "/data/stormcert/front-proxy-client.key",
  "--requestheader-client-ca-file", "/data/stormcert/ca.crt",
  "--requestheader-allowed-names", "front-proxy-client",
  "--manifest-dir", "/etc/kubernetes/manifests.d"APISERVER_EXTRA
]
on_failure = "restart"
on_exit = "restart"
depends_on = ["stormcert-init", "stormcert-sa", "stormcert-client-front-proxy"]

# Waits for the datastore rather than crash-looping against it. The apiserver
# exits when etcd is unreachable, and a restart loop in the first seconds of a
# boot is indistinguishable in the log from one that will never succeed.
ready_probe = { type = "tcp", port = 2379, interval_secs = 1 }

# No liveness here (owner 2026-10-10, #523): "liveness should be done by
# kubernetes; liveness from stormd is obsolete". stormd has ignored the old
# liveness table since stormd#48, and this runs as a stormd process in one of
# PID 1's containers, not a kubelet pod, so nothing kills it for being slow to
# answer: a large store takes as long to open as it takes.

# API health (#458): /healthz answers while a read behind the store hangs.
# This is a real read, through authentication, authorization and fastetcd,
# as the node's admin (its token is in tier-0, which this container writes).
# Restarted after 10 minutes stalled, through stormd's restart policy.
[[process.api]]
name = "namespace-default"
url = "https://127.0.0.1:6443/api/v1/namespaces/default"
p99_ms = 200
timeout_secs = 10
token_file = "/data/stormcert/node-admin.token"
restart_after_stalled_secs = 600

# Renewal (#119, stormcert#14): every pair the one-shots above issued is in
# /data/stormcert/issued.json, and `renew` re-runs those records hourly,
# re-issuing what is past 80% of its life, no longer chains to the node CA, or
# no longer matches its key. The apiserver re-reads its serving pair every
# 30 s, and the controller-manager and scheduler their client pairs
# (rustkube#105); the kubelet picks up a renewed pair at its next restart
# (rustkube-node#77). The node CA itself is not renewed (ten years, stormcert#16);
# renew warns when it is past 80%.
#
# After every mint, waiting only on the two one-shots that `fail` the
# golden (only the Cilium Secret writers follow it, #582): a one-shot that failed under `ignore` never satisfies a dependency,
# and every later process would wait behind it (stormd README). renew running
# beside a one-shot that is still minting is safe (stormcert concurrent_boot).
[[process]]
name = "stormcert-renew"
command = "/usr/bin/stormcert-agent"
args = ["--tier0", "/data/stormcert", "renew"]
on_failure = "restart"
on_exit = "restart"
depends_on = ["stormcert-init", "stormcert-sa"]
# A helper (#1483, stormd#80): a long-running loop beside the service's work,
# so the mirror pod shows it as its own container with its own status
# (rustkube-node#378). The one-shots above stay unmarked: stormd refuses
# `helper` on a process that exits. An older stormd ignores the key.
helper = true

# Cilium's four TLS Secrets (#327), written by stormcert-agent k8s-secret as
# kube-system/cilium-certs. **No shell** (#579): they first used /bin/sh,
# which this golden does not have, and stormd's start failed there (os error
# 2), so every process after them never ran. Only where Cilium is the network:
# --only-if-exists /pallets/cilium/usr (stormcert 3a6fc7a; the gate its
# manifests use) exits 0 with nothing written where Cilium's golden is not
# mounted, and renew keeps that condition.
#
# **After renew, and after the apiserver listens** (#582): started at once,
# each failed three to six times on every boot ("Connection refused" on
# :6443, 12.27, up to 172 console lines on server1) before the apiserver was
# up. stormd starts this list in order and a process waiting on `depends_on`
# holds back every one after it, so they come last, where waiting holds back
# nothing, and wait on `apiserver-listening`: stormd's own `sleep` applet,
# whose ready_probe is the apiserver's port. Waiting there also keeps a
# writer whose pair failed to mint (an ignored one-shot never satisfies a
# dependency) from ever holding back renew.
#
# stormd's sleep applet stops at 60 s whatever it is asked (stormd#67), so
# this exits cleanly once a minute and is restarted. Counted against the
# default 10 restarts an hour, it was stopped after ten minutes ("max restarts
# exceeded … apiserver-listening"), which read as the apiserver failing when it
# had been up for ten minutes (#904). A 30 s window never holds two of its
# restarts, so it is never stopped; drop this once stormd#67 lifts the cap.
[[process]]
name = "apiserver-listening"
command = "/usr/bin/sleep"
args = ["2147483647"]
on_failure = "restart"
on_exit = "restart"
restart_window_secs = 30
ready_probe = { type = "tcp", port = 6443, interval_secs = 2 }

# The aggregated APIServices' spec.caBundle (#1637, #1557, stormcert#178), as
# OpenShift's service-ca operator keeps it: the node CA's whole bundle (old and
# new during a rotation, the cluster's on a joined member), which a manifest
# can't carry. Long-lived: every 30 s it reads ca.crt and the token afresh,
# waits for an APIService that isn't there yet, and merge-patches only
# spec.caBundle when it differs, so a re-apply that cleared it is put back.
[[process]]
name = "apiservice-cabundle"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "k8s-cabundle",
  "--apiservice", "v1alpha1.update.storm.io",
  "--apiservice", "v1.image.openshift.io",
  "--ca", "/data/stormcert/ca.crt",
  "--kube-api", "https://127.0.0.1:6443", "--kube-ca", "/data/stormcert/ca.crt",
  "--token-file", "/data/stormcert/stormcert-cabundle.token",
]
on_failure = "restart"
on_exit = "restart"
depends_on = ["stormcert-sa-stormcert-cabundle", "apiserver-listening"]

# stormgit/stormgit-tls (#1542, stormgit#80), as the Cilium Secrets below.
# stormgit is an option: its golden is on every node but its namespace and
# this identity's Role exist only once it is enabled, at any time after boot.
# So the writer waits for them (--wait-for-namespace, stormcert#179) and exits
# once the Secret is written; renew refreshes it with the pair and skips it
# where the namespace is absent. The kubelet writes a Secret volume at pod
# start only (rustkube-node#471): a renewed pair reaches stormgit at its next
# restart.
[[process]]
name = "stormgit-secret"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "k8s-secret", "--wait-for-namespace",
  "--name", "stormgit-tls", "--namespace", "stormgit",
  "--cert", "/data/stormcert/stormgit.crt", "--key", "/data/stormcert/stormgit.key",
  "--ca", "/data/stormcert/ca.crt",
  "--kube-api", "https://127.0.0.1:6443", "--kube-ca", "/data/stormcert/ca.crt",
  "--token-file", "/data/stormcert/stormgit-certs.token",
]
on_failure = "restart"
on_exit = "stop"
depends_on = ["stormcert-serving-stormgit", "stormcert-sa-stormgit-certs", "apiserver-listening"]

[[process]]
name = "cilium-secret-hubble-server"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "k8s-secret", "--only-if-exists", "/pallets/cilium/usr",
  "--name", "hubble-server-certs", "--namespace", "kube-system",
  "--cert", "/data/stormcert/hubble-server.crt", "--key", "/data/stormcert/hubble-server.key",
  "--ca", "/data/stormcert/ca.crt",
  "--kube-api", "https://127.0.0.1:6443", "--kube-ca", "/data/stormcert/ca.crt",
  "--token-file", "/data/stormcert/cilium-certs.token",
]
on_failure = "restart"
on_exit = "stop"
depends_on = ["stormcert-serving-hubble-server", "stormcert-sa-cilium-certs", "apiserver-listening"]

[[process]]
name = "cilium-secret-hubble-metrics"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "k8s-secret", "--only-if-exists", "/pallets/cilium/usr",
  "--name", "hubble-metrics-server-certs", "--namespace", "kube-system",
  "--cert", "/data/stormcert/hubble-metrics.crt", "--key", "/data/stormcert/hubble-metrics.key",
  "--ca", "/data/stormcert/ca.crt",
  "--kube-api", "https://127.0.0.1:6443", "--kube-ca", "/data/stormcert/ca.crt",
  "--token-file", "/data/stormcert/cilium-certs.token",
]
on_failure = "restart"
on_exit = "stop"
depends_on = ["stormcert-serving-hubble-metrics", "stormcert-sa-cilium-certs", "apiserver-listening"]

[[process]]
name = "cilium-secret-cilium-operator-metrics"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "k8s-secret", "--only-if-exists", "/pallets/cilium/usr",
  "--name", "cilium-operator-metrics-certs", "--namespace", "kube-system",
  "--cert", "/data/stormcert/cilium-operator-metrics.crt", "--key", "/data/stormcert/cilium-operator-metrics.key",
  "--ca", "/data/stormcert/ca.crt",
  "--kube-api", "https://127.0.0.1:6443", "--kube-ca", "/data/stormcert/ca.crt",
  "--token-file", "/data/stormcert/cilium-certs.token",
]
on_failure = "restart"
on_exit = "stop"
depends_on = ["stormcert-serving-cilium-operator-metrics", "stormcert-sa-cilium-certs", "apiserver-listening"]

[[process]]
name = "cilium-secret-hubble-relay-client"
command = "/usr/bin/stormcert-agent"
args = [
  "--tier0", "/data/stormcert",
  "k8s-secret", "--only-if-exists", "/pallets/cilium/usr",
  "--name", "hubble-relay-client-certs", "--namespace", "kube-system",
  "--cert", "/data/stormcert/hubble-relay-client.crt", "--key", "/data/stormcert/hubble-relay-client.key",
  "--ca", "/data/stormcert/ca.crt",
  "--kube-api", "https://127.0.0.1:6443", "--kube-ca", "/data/stormcert/ca.crt",
  "--token-file", "/data/stormcert/cilium-certs.token",
]
on_failure = "restart"
on_exit = "stop"
depends_on = ["stormcert-client-hubble-relay", "stormcert-sa-cilium-certs", "apiserver-listening"]
CONF
        # sno is a test rig, and a test rig nobody can point kubectl at is not
        # one. The flag says DEV ONLY in rustkube's own help and it means it:
        # it binds anonymous requests to cluster-admin. It goes in this image
        # and no other, which is why it is here rather than in the config
        # heredoc above.
        # stormipmi and the console have no identity of their own yet (#76
        # step 2); this is what lets them read a BareMetalHost meanwhile.
        if [ "$PROFILE" = sno ]; then
            sed -i 's|APISERVER_EXTRA|, "--dev-anonymous-admin", "true"|' \
                "$stage/etc/stormd/config.toml"
            echo "   sno: anonymous requests are cluster-admin (test images only)"
        else
            sed -i 's|APISERVER_EXTRA||' "$stage/etc/stormd/config.toml"
        fi
        cadvisor_tls_apiserver "$stage/etc/stormd/config.toml" || exit 1
        # The cluster manifests the apiserver applies at startup.
        #
        # **They ship inside the apiserver's own golden**, not beside it. The
        # applier runs before the HTTP server accepts a connection, so the
        # manifests have to be on the same filesystem the apiserver already
        # has — a separate volume would have to be attached and mounted before
        # PID 1 started it, and would let the two versions drift. In the golden
        # they are replaced by the same pallet activation that replaces the
        # binary, which is what makes a Cilium bump an A/B switch rather than
        # a second thing to remember.
        # Where the Cilium half of these comes from.
        #
        # `{10,20,30,40,50,55,60,70}-cilium-*.yaml` are **generated**, by
        # stormcos-cilium's `scripts/render-manifests.sh` from its pinned chart
        # and its `values.yaml`. Editing them here is editing output: the next
        # render puts it back, and `scripts/qe.sh` in that repo fails while
        # stormpump and the render disagree.
        #
        # They are generated because hand-editing them cost a whole release.
        # The set was rendered once from the 1.18.1 chart and then edited, the
        # values were never written down, and when the images moved to 1.20.1
        # the configuration could not be re-rendered and stayed on 1.18.1 —
        # including `k8s-service-host`, which 1.20.1 renamed and therefore did
        # not read. Nothing reports a key an agent does not know: the ConfigMap
        # is valid, the applier applies it, the agent starts, and the setting
        # is simply gone. That is #31, and it survived two minor releases.
        #
        # `75-hubble-relay.yaml` is **not** generated and must not be replaced
        # by the chart's relay: it is hostNetwork, peers over the agent's unix
        # socket rather than the hubble-peer Service, and carries the boot
        # tolerations. `hubble.relay.enabled` is false in those values
        # deliberately. Same for 80-coredns, 85-routes and 90-*.
        if [ -d "$MANIFESTS_DIR" ]; then
            mkdir -p "$stage/usr/bin"
            # The certificate plane, in the apiserver's own image.
            #
            # **The apiserver's serving certificate is minted on the node at
            # first boot, not baked into the image.** A baked certificate names
            # one node's addresses, so it is wrong on the second node and stale
            # after the first renewal — and it puts a private key in an artifact
            # that gets copied around. stormcert's tier-0 is exactly this case:
            # a node is its own CA until it joins, so it has working TLS having
            # contacted nothing.
            if [ -d "$STORMCERT_SRC" ]; then
                # The server too, not only the one-shot agent.
                #
                # `stormcert-agent` mints certificates and exits — `on_exit =
                # "stop"`, correctly, because it is a task. But that left a
                # node whose certificates are issued once at first boot with a
                # year's validity and **nothing that renews them**, on a
                # platform whose own README says the certificate plane
                # "renews them before they expire, drives the consumer to
                # actually pick up the new one, and tells you when it can't".
                # None of that ran, because the binary that does it was never
                # shipped. Shipping it was not the whole answer: the renewing
                # is `stormcert-agent renew`, which this golden runs as
                # stormcert-renew (#119).
                #
                # It is going to matter more, not less: every service added
                # here needs its own identity, and the count only goes up.
                #
                # A failed build stops here (#1711). It was `( cargo build ) &&
                # for … cp`, and an && list is exempt from `set -e`: stormcert
                # d148c6f did not compile for these three packages, and the
                # stage went on to seal an apiserver with no stormcert-agent,
                # no stormcert and no stormcertctl -- 11.24 again, caught only
                # by mint-guard.sh finding no agent to run.
                if ! ( cd "$STORMCERT_SRC" && cargo build $(profile_flag "$STORMCERT_SRC") --quiet --locked \
                        --target "$MUSL_TRIPLE" -p stormcert-agent -p stormcertctl -p stormcert ); then
                    echo "   ERROR: stormcert@$(git -C "$STORMCERT_SRC" rev-parse --short HEAD 2>/dev/null) did not build (-p stormcert-agent -p stormcertctl -p stormcert, $MUSL_TRIPLE): the apiserver would have no TLS and no certificate plane" >&2
                    exit 1
                fi
                for b in stormcert-agent stormcertctl stormcert; do
                    cp "$(musl_bin "$STORMCERT_SRC" "$b")" "$stage/usr/bin/$b" \
                      || { echo "   ERROR: no $b in stormcert's build" >&2; exit 1; }
                    record_asset binary "$b" "$stage/usr/bin/$b" \
                        "stormcert@$(git -C "$STORMCERT_SRC" rev-parse --short HEAD 2>/dev/null)"
                done
            elif [ -n "$STAGE_DIR" ]; then
                # Refused, not warned, when staging: a builder that forgot to
                # pass STORMCERT_SRC would otherwise get an apiserver golden
                # that never binds a port (11.24), and nothing downstream
                # reads a warning.
                echo "   ERROR: no stormcert at $STORMCERT_SRC — the apiserver would have no TLS" >&2
                exit 1
            else
                echo "   WARNING: no stormcert at $STORMCERT_SRC — the apiserver will have no TLS"
            fi
            # Its static pod mounts the stormpump root's manifests (#1665):
            # the first root that carries them.
            echo "@@SHIPS_WITH rustkube-apiserver stormpump@>=golden-stormpump-ca2ea2f50108"
            # 93-snapshot-controller.yaml runs image /pallets/snapshot-controller
            # (#357): this golden ships with that pinned golden (stormcentral#668).
            echo "@@SHIPS_WITH rustkube-apiserver snapshot-controller@>=fstemplate-img-d1ab1b095eb8-root-raw"
            # stormcert forge-trust reaches the engine over https (#374).
            echo "@@SHIPS_WITH rustkube-apiserver stormblock@>=golden-stormblock-9e36b0662d66"
            # coredns probes (#377): /health stays 200 across a reload only from stormcoredns 395e2a4 (#6).
            echo "@@SHIPS_WITH rustkube-apiserver coredns@>=golden-coredns-fce7aecdebe1"
            # The console route goes to https (#200, 85-routes.yaml): only a
            # stormconsole whose config serves TLS answers it. The first image
            # built after the registry turned [api] tls_cert_file on.
            echo "@@SHIPS_WITH rustkube-apiserver stormconsole@>=golden-stormconsole-6a826c80c4c0"
            # The image.openshift.io APIService (#1557, 96-registry-openshift-images.yaml)
            # reaches the registry through the EndpointSlice each node's registry keeps
            # (SBREGISTRY_PUBLISH_SERVICE, v0.92.0, stormblock-registry#255). An older
            # registry writes none, the APIService stays unavailable and every
            # client's discovery says so.
            echo "@@SHIPS_WITH rustkube-apiserver registry@>=golden-registry-374dc3b30b16"
            # cadvisor over TLS with review auth (#143, cadvisor#27): this apiserver
            # reads :9096 over https as cadvisor-scraper (CADVISOR_TLS=1). The image
            # whose registry entry serves that and probes its APIs with the scraper's
            # token (stats on /healthz/collecting, cadvisor#44). Without it
            # `kubectl top` is empty and stormd shows both cadvisor APIs down.
            echo "@@SHIPS_WITH rustkube-apiserver cadvisor@>=golden-cadvisor-eeeac97e921e"
            lay_cluster_manifests apiserver "$stage/etc/kubernetes/manifests.d" "$stage/etc/kubernetes/network" /etc/kubernetes/network || exit 1
        fi

        # Its static pod (#559): the apiserver, from the config above. The rest
        # of the config (every mint, the stormcert server, renew, the Cilium
        # writers) runs as boot.d's `stormcert` unit from stormcert.toml, the
        # same config less the apiserver. config.toml stays whole for a
        # stormpump from before the switch.
        cluster_vip_san "$stage/etc/stormd/config.toml" || exit 1
        stormd_api_tls "$stage/etc/stormd/config.toml" || exit 1
        python3 "$(cd "$(dirname "$0")" && pwd)/static-pods/gen-static-pod.py" "$stage" apiserver "$(cd "$(dirname "$0")" && pwd)/static-pods/kube-apiserver.yaml" || exit 1
        python3 "$(cd "$(dirname "$0")" && pwd)/static-pods/gen-stormcert-config.py" "$stage" || exit 1

        # 46.5 MB of content (with the stormcert binaries): 48M left no room
        # and the first write at attach hit ENOSPC (#75). 80M is stormcentral's
        # 1.3x + 8 MiB, in 16 MiB steps.
        golden_stormd rustkube-apiserver 80M "$stage" \
            "rustkube@$(src_commit rustkube) stormcert@$(git -C "$STORMCERT_SRC" rev-parse --short HEAD 2>/dev/null || echo none)"
    else
        echo "   MISSING: $bin"
    fi

    # Each serves /healthz and /metrics on its upstream port, 10257 and 10259,
    # HTTPS from a node-CA serving pair (#384), watched there as their API
    # (#458; no stormd liveness, #523). They also get a ready
    # probe against the apiserver: starting before it is up means a leader
    # election against nothing.
    for comp in controller-manager scheduler; do
        wanted "rustkube-$comp" || continue
        echo "== rustkube-$comp =="
        bin="$(musl_bin "$RUSTKUBE_SRC" "kube-$comp")"
        if [ ! -x "$bin" ]; then
            echo "   MISSING: $bin"
            continue
        fi
        extra=""
        case "$comp" in
            controller-manager) port=9083; health=10257
                # The signerNames stormcert's server signs (#286, rustkube#199):
                # the controller-manager neither approves nor signs them.
                extra='
  "--csr-external-signer-names", "kubernetes.io/kube-apiserver-client,kubernetes.io/kube-apiserver-client-kubelet,kubernetes.io/kubelet-serving",' ;;
            scheduler)          port=9084; health=10259 ;;
        esac
        stage=$(mktemp -d); stormdbase_stage "$stage"
        cp "$bin" "$stage/usr/bin/kube-$comp"; chmod 755 "$stage/usr/bin/kube-$comp"
        cat > "$stage/etc/stormd/config.toml" << CONF
[general]
name = "rustkube-$comp"
log_dir = "/var/log/stormd"

[api_health]
# This container's API health for PID 1's node summary (#458, stormd#52):
# stormd writes its probes' states here, and the unit binds health.d in.
state_file = "/run/stormpump/health.d/rustkube-$comp.json"

[api]
bind = "0.0.0.0:$port"

[[process]]
name = "$comp"
command = "/usr/bin/kube-$comp"
# The node's address, not loopback, because the lease this takes identifies
# the holder to every other candidate. Against a loopback apiserver each node
# would elect itself and mean it.
args = [
  "--apiserver", "https://\${NODE_IP}:6443",
  # The node's own CA, from tier-0. Every component verifies the same anchor,
  # so there is one answer to "is this the apiserver" on this node.
  "--certificate-authority", "/data/stormcert/ca.crt",
  # Who it is (#76): system:kube-$comp, minted by the apiserver golden.
  "--client-certificate", "/data/stormcert/kube-$comp.crt",
  "--client-key", "/data/stormcert/kube-$comp.key",
  # Its metrics/health port, HTTPS only (#384, rustkube#90), from the serving
  # pair the apiserver golden mints. rustkube waits for the pair if it is not
  # there yet and follows it on disk. /metrics needs a bearer the apiserver
  # authorises (ironprom's, 95-ironprom.yaml); /healthz stays open.
  "--tls-cert-file", "/data/stormcert/kube-$comp-serving.crt",
  "--tls-private-key-file", "/data/stormcert/kube-$comp-serving.key",$extra
]
on_failure = "restart"
on_exit = "restart"
# But it waits on loopback: what has to be up before this starts is the
# apiserver on this machine.
ready_probe = { type = "http", url = "https://127.0.0.1:6443/healthz", interval_secs = 2 }

# No liveness here (owner 2026-10-10, #523): "liveness should be done by
# kubernetes; liveness from stormd is obsolete". stormd has ignored the old
# liveness table since stormd#48, and this runs as a stormd process in one of
# PID 1's containers, not a kubelet pod, so nothing kills it for being slow to
# answer: a large store takes as long to open as it takes.

# API health (#458): /healthz is the only API it serves (with /metrics).
[[process.api]]
name = "healthz"
url = "https://127.0.0.1:$health/healthz"
p99_ms = 100
timeout_secs = 5
restart_after_stalled_secs = 600
CONF
        # Its static pod (#559), from the config above.
        python3 "$(cd "$(dirname "$0")" && pwd)/static-pods/gen-static-pod.py" "$stage" "$comp" "$(cd "$(dirname "$0")" && pwd)/static-pods/kube-$comp.yaml" || exit 1
        golden_stormd "rustkube-$comp" 64M "$stage" "rustkube@$(src_commit rustkube)"
    done
else
    echo "== rustkube — SKIPPED (no source at $RUSTKUBE_SRC) =="
fi

fi   # stormd present

# fips-base and irondirectory need no stormd, so they are outside the block
# above: inside it, named alone in ONLY (as the platform stages them), they
# were skipped, and the build ended in "named in ONLY and not staged" (#216).
# ------------------------------------------------------- fips-base, irondirectory
#
# Not in releases for now (#1724, owner 2026-12-04): image.toml carries neither
# irondirectory nor dirop until irondirectory#90 is fixed. These steps stay so
# `component stage irondirectory` (ONLY="fips-base irondirectory") can rebuild it
# then; fips-base's only user is irondirectory.
#
# irondirectory (optional, #128): LDAP and Kerberos, run by its operator as a
# pod per directory member. Its daemons link glibc and load the OS's OpenSSL
# FIPS provider (irondirectory D4), so the image is a Fedora root, not a static
# binary. Owner, 2026-09-28 (irondirectory#25): "use fips from fedora, you can
# make a golden bin, and update it when fedora version changes":
#
#   fips-base      Fedora's glibc, openssl-libs (ossl-modules/fips.so) and
#                  ca-certificates, by dnf --installroot, rebuilt when the
#                  Fedora release moves. Like fedora-base.
#   irondirectory  a copy-on-write clone of fips-base (made by the platform)
#                  plus irondirectory's four daemons (glibc, built here against
#                  the same release), /usr/bin/fastetcd copied from the
#                  fastetcd golden (never rebuilt), and fips.cnf from the
#                  irondirectory repo. A code change rebuilds only this step.
#
# Fedora's fips.so is not CMVP-certified (irondirectory#30). No -data/-logs:
# the operator gives each member its own drive.
FIPS_PACKAGES="glibc openssl-libs ca-certificates"
# Optional (#128): built only when named, never by a full build.
if case " $ONLY " in *" fips-base "*) true ;; *) false ;; esac; then
echo "== fips-base — Fedora $FEDORA_RELEASE glibc and OpenSSL with its FIPS provider =="
GOLDEN_KEY="fips-base fedora $FEDORA_RELEASE packages $(printf '%s' "$FIPS_PACKAGES" | sha256sum | cut -c1-16)@$(recipe_at $LINENO)"
if ! golden_unchanged fips-base "$GOLDEN_KEY"; then
MNT=$(mkfs_golden fips-base 160M ro)
FIPS_DNF="${TMPDIR:-/tmp}/fips-dnf"
mkdir -p "$FIPS_DNF/cache" "$FIPS_DNF/persist"
fedora_repo_args || exit 1
# shellcheck disable=SC2086
dnf5 -y -q --installroot="$MNT" --releasever="$FEDORA_RELEASE" --use-host-config \
     "${FEDORA_REPO_ARGS[@]}" \
     --setopt=install_weak_deps=False --setopt=tsflags=nodocs --setopt=countme=0 \
     --setopt=cachedir="$FIPS_DNF/cache" --setopt=persistdir="$FIPS_DNF/persist" \
     install $FIPS_PACKAGES > "$FIPS_DNF/dnf.log" 2>&1 || {
    tail -20 "$FIPS_DNF/dnf.log" >&2
    echo "   fips-base: dnf could not install $FIPS_PACKAGES" >&2; exit 1; }
rm -rf "$MNT/var/cache/dnf" "$MNT/var/cache/libdnf5" "$MNT/var/log/dnf5.log"* "$MNT/var/lib/dnf" "$FIPS_DNF" 2>/dev/null
fedora_release_only "$MNT" fips-base || exit 1
[ -f "$MNT/usr/lib64/ossl-modules/fips.so" ] || {
    echo "   fips-base: Fedora $FEDORA_RELEASE's openssl-libs has no ossl-modules/fips.so" >&2; exit 1; }
echo "   fips-base: $(rpm --root "$MNT" -q openssl-libs glibc 2>/dev/null | tr '\n' ' ')"
seal "$MNT"
golden_source fips-base "fedora $FEDORA_RELEASE: $FIPS_PACKAGES"
stamp_golden fips-base "$GOLDEN_KEY"
report fips-base
fi
fi   # wanted fips-base

IRON_BINS="iron-ldapd iron-kdcd iron-kdc-ctl iron-bootstrap"
if case " $ONLY " in *" irondirectory "*) true ;; *) false ;; esac; then
echo "== irondirectory — fips-base plus irondirectory's daemons, fastetcd and fips.cnf =="
[ -n "$STAGE_DIR" ] && [ -n "$STAGE_IN" ] || {
    echo "   irondirectory is a clone of fips-base plus the fastetcd golden's binary, which only the" >&2
    echo "   platform provides (stormcentral: stage irondirectory)" >&2; exit 1; }
FE_IN="$STAGE_IN/fastetcd/usr/bin/fastetcd"
[ -x "$FE_IN" ] || { echo "   irondirectory: no fastetcd at $FE_IN" >&2; exit 1; }
[ -f "$IRONDIRECTORY_SRC/deploy/golden/fips.cnf" ] || {
    echo "   irondirectory: no deploy/golden/fips.cnf in $IRONDIRECTORY_SRC" >&2; exit 1; }
# Built here against this box's Fedora: the same release fips-base installs.
. /etc/os-release
[ "${VERSION_ID:-}" = "$FEDORA_RELEASE" ] || {
    echo "   irondirectory: this box is Fedora ${VERSION_ID:-?}, fips-base is $FEDORA_RELEASE: the daemons must link the root's glibc/OpenSSL" >&2; exit 1; }
( cd "$IRONDIRECTORY_SRC" && cargo build $(profile_flag "$IRONDIRECTORY_SRC") --quiet --locked \
      -p iron-ldap --bin iron-ldapd -p iron-kdc --bin iron-kdcd --bin iron-kdc-ctl \
      -p iron-bootstrap --bin iron-bootstrap ) > "$TMPDIR/build-irondirectory.log" 2>&1 || {
    echo "   irondirectory: the daemons did not build:"; tail -n 15 "$TMPDIR/build-irondirectory.log" | sed 's/^/     /'; exit 1; }
IRON_R="$(target_dir "$IRONDIRECTORY_SRC")/$(cargo_profile "$IRONDIRECTORY_SRC")"
GOLDEN_KEY="irondirectory@$(git -C "$IRONDIRECTORY_SRC" rev-parse --short=12 HEAD) fastetcd $(sha256sum < "$FE_IN" | cut -c1-16) fedora $FEDORA_RELEASE@$(recipe_at $LINENO)"
if ! golden_unchanged irondirectory "$GOLDEN_KEY"; then
MNT=$(clone_golden irondirectory 192M fips-base) || exit 1
[ -f "$MNT/usr/lib64/ossl-modules/fips.so" ] || { echo "   irondirectory: the clone is not fips-base" >&2; exit 1; }
for b in $IRON_BINS; do install -m 755 "$IRON_R/$b" "$MNT/usr/bin/$b"; done
install -m 755 "$FE_IN" "$MNT/usr/bin/fastetcd"
mkdir -p "$MNT/etc/irondirectory" "$MNT/var/lib/irondirectory" "$MNT/run" "$MNT/tmp"
install -m 644 "$IRONDIRECTORY_SRC/deploy/golden/fips.cnf" "$MNT/etc/irondirectory/fips.cnf"
{
    echo "fedora $FEDORA_RELEASE"
    rpm --root "$MNT" -q openssl-libs glibc ca-certificates 2>/dev/null
    echo "irondirectory $(git -C "$IRONDIRECTORY_SRC" rev-parse HEAD)"
    for b in $IRON_BINS fastetcd; do echo "$b $(sha256sum < "$MNT/usr/bin/$b" | cut -d' ' -f1)"; done
} > "$MNT/etc/irondirectory/golden.txt"
echo "   irondirectory: $(echo $IRON_BINS) + fastetcd, on fips-base"
seal "$MNT"
golden_source irondirectory "irondirectory@$(git -C "$IRONDIRECTORY_SRC" rev-parse --short HEAD) on fips-base (fedora $FEDORA_RELEASE)"
stamp_golden irondirectory "$GOLDEN_KEY"
report irondirectory
fi
fi   # wanted irondirectory

# ------------------------------------------------------------- busybox
#
# A standard image on every node, because it is the one that is always wanted
# and never there. A shell, the ordinary tools, and 4 MB of them — enough to
# get inside a failing pod, test a mount, resolve a name or hold a sandbox
# open while something else is debugged.
#
# It is a golden like any other, so `image: busybox` on a pod needs no pull and
# no registry: the filesystem is already mounted on the node and the "pull" is
# a lookup. That is the property worth having — a node with no network can
# still start a container.
if wanted busybox; then
echo "== busybox — the image that is always wanted =="
golden_from_registry busybox 32M || exit 1
fi

# ------------------------------------------------------------- stormbox
#
# A node's own userland: every busybox applet, and `sc`.
#
# Distinct from the `busybox` golden above, which is the upstream image a pod
# gets from `image: busybox` and must stay exactly that. This one is ours, and
# it exists because of where the node is heading: a secure node has no business
# carrying half a gigabyte of Fedora it never runs. Fedora is 512 MB of the
# content set, and what a node actually uses out of it is a shell, coreutils, a
# getty and sshd.
#
# So this is the replacement being assembled in the open. Busybox brings the
# shell and the ordinary tools in about a megabyte — every applet linked, not
# the handful the upstream image ships — and `sc` brings the only commands that
# are actually about *this* system: the apiserver, the block engine, the
# registry, the drives, virtual machines.
#
# What it deliberately does not have yet, and what has to be answered before
# Fedora can go: sshd (busybox has no ssh server, and ssh is now the only
# authenticated way in), and the iptables/nft userland that kube-proxy and
# Cilium shell out to. Naming them here rather than discovering them on a node
# that will not come up.
wanted stormbox && echo "== stormbox — every busybox applet, and sc =="
BB_BIN=""
for cand in /usr/bin/busybox /bin/busybox /usr/sbin/busybox; do
    [ -x "$cand" ] && { BB_BIN="$cand"; break; }
done
if ! wanted stormbox; then
    :
elif [ -z "$BB_BIN" ]; then
    echo "   no busybox on the build host — skipping stormbox" >&2
else
    SC_BIN="$(musl_bin "$SC_SRC" sc)"
    BB_KEY="busybox $(sha256sum "$BB_BIN" | cut -c1-16)"
    [ -x "$SC_BIN" ] && BB_KEY="$BB_KEY sc $(sha256sum "$SC_BIN" | cut -c1-16)"
    GOLDEN_KEY="$BB_KEY@$(recipe_at $LINENO)"
    if ! golden_unchanged stormbox "$GOLDEN_KEY"; then
    MNT=$(mkfs_golden stormbox 48M ro)
    mkdir -p "$MNT"/{bin,sbin,usr/bin,usr/sbin,etc,dev,proc,sys,run,tmp,root,var/log}
    cp "$BB_BIN" "$MNT/bin/busybox"
    chmod 755 "$MNT/bin/busybox"
    # Every applet, by name.
    #
    # `busybox --install` writes into the *running* system's PATH, which is the
    # build host and not this golden, so the links are made by hand from the
    # list busybox itself reports. A name that busybox does not implement
    # cannot appear, because the list is busybox's own answer.
    applets=0
    for a in $("$BB_BIN" --list 2>/dev/null); do
        case "$a" in busybox) continue ;; esac
        ln -sf /bin/busybox "$MNT/bin/$a" 2>/dev/null && applets=$((applets + 1))
    done
    ln -sf /bin/busybox "$MNT/bin/sh"
    echo "  applets:     $applets linked"
    if [ -x "$SC_BIN" ]; then
        cp "$SC_BIN" "$MNT/usr/bin/sc"
        chmod 755 "$MNT/usr/bin/sc"
        echo "  sc:          $(du -h "$SC_BIN" | cut -f1)"
    else
        echo "  WARNING: no static sc at $SC_BIN — stormbox will not have it" >&2
    fi
    # The CA bundle, because `sc` speaks TLS to an apiserver and a client with
    # no roots cannot verify anything it is told.
    if [ -d /etc/pki/tls/certs ]; then
        mkdir -p "$MNT/etc/pki/tls/certs" "$MNT/etc/ssl/certs"
        cp -a /etc/pki/tls/certs/ca-bundle.crt "$MNT/etc/pki/tls/certs/" 2>/dev/null || true
        ln -sf /etc/pki/tls/certs/ca-bundle.crt "$MNT/etc/ssl/certs/ca-certificates.crt" 2>/dev/null || true
    fi
    printf 'root:x:0:0:root:/root:/bin/sh\n' > "$MNT/etc/passwd"
    printf 'root:x:0:\n' > "$MNT/etc/group"
    printf 'hosts: files dns\n' > "$MNT/etc/nsswitch.conf"
    seal "$MNT"
    stamp_golden stormbox "$GOLDEN_KEY" "$BB_KEY"
    report stormbox
    fi
fi

# -------------------------------------------------------------- cilium
#
# The pod network, as a standard component rather than an add-on.
#
# Cilium is what gives a pod an identity and a NetworkPolicy that is enforced
# rather than advisory, and it is the reason a microVM or a container is
# reachable at all when it is not on the host network. So it ships in the
# system pallet with the control plane, not as something installed afterwards:
# a node that cannot bring up its own pod network is not a node that is
# waiting for an operator, it is a node that does not work.
#
# The agent runs as a hostNetwork DaemonSet, which is what resolves the
# chicken-and-egg — it needs no CNI itself, so it can start and then provide
# CNI for everything that does. bpffs is already mounted by PID 1
# (`stormpump: mounted /sys/fs/cgroup, /sys/fs/bpf, /dev/shm`), which is the
# other thing it needs from the node.
#
# Sizes are measured, not guessed: the exported rootfs is 725 MB for the agent
# and 111 MB for the operator, and a golden needs room for the filesystem on
# top of its contents. These are distribution images rather than our static
# binaries, which is most of why they are the biggest things in the image.
# The version is not stated here. It is a digest in deploy/pinned-images.txt,
# because a version written next to the thing that uses it is a version that
# can disagree with the one written next to something else — which is exactly
# what happened: this line read v1.18.1 for days after 1.20.1 was believed
# shipped.
if [ "$EDITION" = flowsdn ] && wanted flowsdn; then
    # flowsdn — the pod network, built rather than pulled.
    #
    # The whole argument for the edition in one comparison: cilium is 944 MB
    # of agent image plus 192 MB of operator, pulled from quay as pinned
    # digests and converted; flowsdn is a 3.7 MB agent and a 3.0 MB CNI
    # plugin, static musl, from a tree beside every other component. Nothing
    # is pulled, so the "no remote pulls" rule stops being something the
    # build has to work around.
    #
    # Not boundary-compatible (#198): flowsdn.io objects, no Hubble, a
    # socket-only REST subset. See the EDITION comment at the top.
    #
    # No operator golden: flowsdn has no operator binary yet. Said here
    # rather than silently omitted, because "the operator is missing" and
    # "this edition does not have one" look identical on a node and are not
    # the same problem.
    echo "== flowsdn — the pod network, ours =="
    fsd_stage=$(mktemp -d "$TMPDIR/flowsdn-XXXXXX")
    mkdir -p "$fsd_stage/opt/cni/bin"
    cp "$(musl_bin "$FLOWSDN_SRC" flowsdn-agent)" "$fsd_stage/flowsdn-agent"
    # The CNI plugin is a file in the golden, at /opt/cni/bin/flowsdn *inside
    # it*. The golden mounts at /pallets/flowsdn, not where the kubelet looks
    # (/opt/cni/bin, its own `cni-bin` volume; rustkube-node invoker.rs), so
    # it does not get there by being in the golden (#198). flowsdn's agent
    # DaemonSet copies it: an `install-cni` init container runs
    # `/opt/cni/bin/flowsdn install` with HOST_PREFIX=/host into the node's
    # /opt/cni/bin (flowsdn deploy/stormcos/manifests/62-flowsdn-agent.yaml).
    # /opt/cni/bin is the cni-bin volume, not the root, so the copy cannot
    # fill the 64 MiB root the way cilium's once did (#231).
    cp "$(musl_bin "$FLOWSDN_SRC" flowsdn-cni)" "$fsd_stage/opt/cni/bin/flowsdn"
    chmod 755 "$fsd_stage/flowsdn-agent" "$fsd_stage/opt/cni/bin/flowsdn"
    # **The Kubernetes-connected agent and its Fedora runtime (#171 part B).**
    # flowsdn's `kubernetes` feature (Node/Pod watches, pod CIDRs from the
    # Node, direct node routes) links kube with Fedora's system OpenSSL
    # (flowsdn ADR-0016), so that agent is GNU/glibc, not static musl. The
    # golden then carries what it needs to run in its own root: the ELF
    # interpreter, glibc, libssl/libcrypto, zlib, libgcc_s, OpenSSL's config
    # (and the crypto-policies it includes), its provider modules and the CA
    # trust, all from this build box's own RPMs, each recorded with its RPM.
    # The CNI plugin stays static musl: it links no TLS.
    #
    # OpenSSL: the current openssl-devel and openssl-libs from Fedora, fetched
    # as a pair onto the build's drive (nothing is installed on the box), built
    # against and shipped together, so headers and libraries always match.
    FSD_KUBE=""
    if grep -q '^kubernetes *=' "$FLOWSDN_SRC/crates/flowsdn-agent/Cargo.toml" 2>/dev/null; then
        FSD_KUBE=yes
        ossl="$BUILD/flowsdn-openssl"; rm -rf "$ossl"; mkdir -p "$ossl/rpm" "$ossl/root" "$ossl/lib" "$BUILD/tmp/odnf/log"
        mkdir -p "$BUILD/tmp/odnf/cache" "$BUILD/tmp/odnf/persist"
        # The kernel fetch's options (#199): staged, dnf is uid 0 in a user
        # namespace and must keep its state on the build's drive.
        ( cd "$ossl/rpm" && dnf -q --setopt=cachedir="$BUILD/tmp/odnf/cache" --setopt=persistdir="$BUILD/tmp/odnf/persist" \
              --setopt=logdir="$BUILD/tmp/odnf/log" --setopt=countme=0 download --arch=x86_64 openssl-devel openssl-libs ) > "$ossl/dnf.out" 2>&1 \
            || { echo "   ERROR: cannot fetch openssl-devel and openssl-libs:"; tail -n 8 "$ossl/dnf.out" | sed 's/^/     /'; exit 1; }
        for r in "$ossl"/rpm/*.rpm; do ( cd "$ossl/root" && rpm2cpio "$r" | cpio -idm --quiet ); done
        osslv=$(rpm -qp --qf '%{VERSION}-%{RELEASE}' "$ossl"/rpm/openssl-libs-*.rpm 2>/dev/null | head -1)
        ln -s "$ossl/root/usr/lib64/libssl.so.3" "$ossl/lib/libssl.so"
        ln -s "$ossl/root/usr/lib64/libcrypto.so.3" "$ossl/lib/libcrypto.so"
        if ! ( cd "$FLOWSDN_SRC" \
               && OPENSSL_NO_VENDOR=1 OPENSSL_INCLUDE_DIR="$ossl/root/usr/include" OPENSSL_LIB_DIR="$ossl/lib" \
                  cargo build $(profile_flag "$FLOWSDN_SRC") --quiet --locked --target x86_64-unknown-linux-gnu \
                      -p flowsdn-agent --features kubernetes ) > "$ossl/build.log" 2>&1; then
            echo "   ERROR: the Kubernetes agent did not build:"; tail -n 15 "$ossl/build.log" | sed 's/^/     /'; exit 1
        fi
        kagent="$(target_dir "$FLOWSDN_SRC")/x86_64-unknown-linux-gnu/$(cargo_profile "$FLOWSDN_SRC")/flowsdn-agent"
        cp "$kagent" "$fsd_stage/flowsdn-agent"; chmod 755 "$fsd_stage/flowsdn-agent"
        # nft, for the edition's masquerade (the node provides it: flowsdn
        # docs/runtime.md; #261).
        nftbin=$(command -v nft)
        mkdir -p "$fsd_stage/usr/sbin"; cp "$nftbin" "$fsd_stage/usr/sbin/nft"
        # The runtime closure: every library the two binaries load, at its own
        # path, and the files OpenSSL reads.
        rt="$fsd_stage/usr/share/flowsdn/runtime-rpms.txt"; mkdir -p "$(dirname "$rt")"
        # One copy of each library (#825): /lib64 is a link to usr/lib64 from
        # the start (as on Fedora), every path is taken as its /usr one, and
        # the box's libssl/libcrypto are never copied, since the fetched pair
        # below replaces them. That left three real copies of each before:
        # lib64/, usr/lib64/*.so.3 and usr/lib64/*.so.3.x.y.
        mkdir -p "$fsd_stage/usr/lib64"; ln -sfn usr/lib64 "$fsd_stage/lib64"
        {
            for b in "$fsd_stage/flowsdn-agent" "$fsd_stage/usr/sbin/nft"; do
                ldd "$b" | awk '/=> \//{print $3} /^\t\/lib64\/ld-linux/{print $1}'
            done
            echo /etc/pki/tls/openssl.cnf
            find /etc/crypto-policies/back-ends /usr/share/crypto-policies/back-ends/DEFAULT -maxdepth 1 2>/dev/null
            find /usr/lib64/ossl-modules -maxdepth 1 -type f 2>/dev/null
            echo /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem
        } | sed 's#^/lib64/#/usr/lib64/#' | sort -u | while read -r f; do
            [ -e "$f" ] || continue
            case "${f##*/}" in libssl.so.3*|libcrypto.so.3*) continue ;; esac
            mkdir -p "$fsd_stage$(dirname "$f")"
            cp -aL "$f" "$fsd_stage$f" 2>/dev/null || cp -L "$f" "$fsd_stage$f"
            printf '%s\t%s\n' "$f" "$(rpm -qf "$f" 2>/dev/null | head -1)" >> "$rt"
        done
        # libssl/libcrypto and the providers are the fetched pair, not the box's.
        # As shipped: the versioned file, and .so.3 the RPM's own link to it.
        for f in "$ossl"/root/usr/lib64/libssl.so.3* "$ossl"/root/usr/lib64/libcrypto.so.3* ; do
            [ -e "$f" ] || continue
            rm -f "$fsd_stage/usr/lib64/$(basename "$f")"
            cp -a "$f" "$fsd_stage/usr/lib64/$(basename "$f")"
        done
        if [ -d "$ossl/root/usr/lib64/ossl-modules" ]; then
            mkdir -p "$fsd_stage/usr/lib64/ossl-modules"; cp -L "$ossl"/root/usr/lib64/ossl-modules/* "$fsd_stage/usr/lib64/ossl-modules/"
        fi
        sed -i '/libssl\.so\.3\|libcrypto\.so\.3\|ossl-modules/d' "$rt"
        for f in libssl.so.3 libcrypto.so.3; do printf '/usr/lib64/%s\t%s\n' "$f" "$(basename "$ossl"/rpm/openssl-libs-*.rpm .rpm)" >> "$rt"; done
        mkdir -p "$fsd_stage/etc/pki/tls/certs"
        ln -sfn /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem "$fsd_stage/etc/pki/tls/certs/ca-bundle.crt"
        echo "   flowsdn: Kubernetes agent (GNU, Fedora OpenSSL $osslv), runtime $(wc -l < "$rt") files from $(cut -f2 "$rt" | sort -u | grep -c .) RPMs; nft $(nft --version 2>/dev/null | awk '{print $2}')"
    fi
    # flowsdn's own manifests for this edition (#264): RBAC, its config
    # (egress: stack) and the agent DaemonSet, from deploy/stormcos/manifests
    # at the same commit as the binaries, so the two always match. The agent
    # embeds its BPF object, and its `install` writes the CNI plugin and
    # 00-flowsdn.conflist. One file, in order, so the apiserver's single link
    # to it never goes stale when flowsdn renames one.
    _fm="$FLOWSDN_SRC/deploy/stormcos/manifests"
    # With the Kubernetes agent, its own set: pools from the Node, direct
    # node routes (flowsdn deploy/stormcos/manifests-kubernetes, #291).
    [ -n "$FSD_KUBE" ] && [ -d "$FLOWSDN_SRC/deploy/stormcos/manifests-kubernetes" ] \
        && _fm="$FLOWSDN_SRC/deploy/stormcos/manifests-kubernetes"
    ls "$_fm"/*.yaml > /dev/null 2>&1 || { echo "   ERROR: no manifests at $_fm" >&2; exit 1; }
    mkdir -p "$fsd_stage/manifests"
    for _f in $(ls "$_fm"/*.yaml | LC_ALL=C sort); do
        printf -- '---\n# from flowsdn deploy/stormcos/manifests/%s\n' "$(basename "$_f")"
        cat "$_f"
        echo
    done > "$fsd_stage/manifests/flowsdn.yaml"
    echo "   flowsdn: manifests $(ls "$_fm"/*.yaml | xargs -n1 basename | tr '\n' ' ')"
    # Named for what it is.
    #
    # This was briefly named `cilium`, so that every mount path, manifest and
    # boot.d line would be identical across the two editions and none of them
    # would need changing. That was wrong twice over: `cilium` is another
    # project's name and not ours to put on a golden we built, and a node
    # running flowsdn would have reported a component called cilium to
    # everyone who looked — an operator, a support case, a bug report. Being
    # compatible with something is not being it.
    #
    # The cost of the honest name is that the mount path and the manifests
    # differ by edition, which is a real cost and the right one to pay.
    golden_from_dir flowsdn 64M "$fsd_stage" \
        "flowsdn@$(src_commit flowsdn)"
    rm -rf "$fsd_stage"
    # The other edition's network goldens are not in this image.
    #
    # The manifest is written from $GOLDEN_STATE, which survives between
    # builds, so a golden built by the *previous* run is reported by this one
    # unless its stamp is dropped. Building cilium and then flowsdn in the
    # same tree produced a flowsdn release that also claimed cilium, and the
    # row count climbed run over run — 83, then 105, then 147 — as one
    # edition's goldens accumulated in the other's manifest.
    #
    # Each edition therefore drops what it does not build, which is what
    # `drop_stale_golden` is for and what the SKIPPED branches already do.
    drop_stale_golden cilium
    drop_stale_golden cilium-operator
    drop_stale_golden hubble-relay
fi
if [ "$EDITION" = cilium ] \
   && wanted_any cilium cilium-operator hubble-relay; then
    echo "== cilium — the pod network =="
    golden_from_registry cilium 944M || exit 1
    echo "== cilium-operator =="
    golden_from_registry cilium-operator 192M || exit 1

    # Hubble relay — the flow API (#11).
    #
    # The agent already runs the Hubble server on :4244; the relay is the
    # aggregation front the tooling expects, and it is what the console reads
    # for "who talked to whom, allowed or denied". 75-hubble-relay.yaml is the
    # Deployment; this is the image it runs.
    #
    # It is baked rather than left to the registry's pull-through for the
    # reason everything else here is baked: a node with no route to quay.io
    # must still be able to start every component of itself. Pull-through is
    # what lets the relay land on a *running* node without a rebuild; it is
    # not a shipping story. Same recorded-asset path as the two above — a
    # digest in deploy/pinned-images.txt, converted by the registry, verified
    # by a clone reproducing its content digest, and written into the build
    # manifest.
    #
    # 73 MiB of rootfs measured from the pinned manifest's layers.
    echo "== hubble-relay — the flow API =="
    golden_from_registry hubble-relay 128M || exit 1
    # Symmetrically: a cilium image does not carry flowsdn's golden, and the
    # state directory would otherwise let the previous flowsdn build's stamp
    # be reported as part of this one.
    drop_stale_golden flowsdn
fi

# Cluster DNS — every edition, not just cilium's.
#
# This used to sit inside the block above, which was fine while that block
# was "if this is not a storage node". Gating the same block on the edition
# took cluster DNS out of the flowsdn image with it, and the failure landed
# three steps later as a compose looking for a coredns.img that was never
# built. Nothing in the edition's own output said anything was missing.
#
# DNS has nothing to do with which pod network is running.
if wanted coredns; then
    # Cluster DNS.
    #
    # stormcoredns rather than upstream CoreDNS: same Corefile, same plugin
    # names and directives, same flags, so the manifest is unchanged apart from
    # the image and the path to the binary. A static musl build is ~1/10th the
    # size of the distribution image and carries no userland to keep patched.
    #
    # Built from source like every other Storm component, so it is one golden
    # with one manifest entry naming the commit it came from — a pulled image
    # can only ever name a digest somebody else made.
    #
    # There is no upstream fallback (see below). `USE_UPSTREAM_COREDNS=1` only
    # skips stormcoredns and says so: it builds nothing in its place, so a
    # release without a `coredns` golden has no cluster DNS. It was the switch
    # for stormcoredns#1 (plugin/kubernetes answered NXDOMAIN for every
    # cluster.local name), fixed in stormcoredns v0.1.1 and closed.
    if [ -d "$STORMCOREDNS_SRC" ] && [ -z "${USE_UPSTREAM_COREDNS:-}" ]; then
        echo "== stormcoredns =="
        if ( cd "$STORMCOREDNS_SRC" && cargo build $(profile_flag "$STORMCOREDNS_SRC") --quiet --locked --target "$MUSL_TRIPLE" ); then
            scd_stage=$(mktemp -d "$TMPDIR/stormcoredns-XXXXXX")
            mkdir -p "$scd_stage/etc/coredns"
            cp "$(musl_bin "$STORMCOREDNS_SRC" stormcoredns)" "$scd_stage/stormcoredns"
            chmod 755 "$scd_stage/stormcoredns"
            # Under both names: the manifest invokes /coredns so it reads the
            # same whichever implementation is in the image, and /stormcoredns
            # is there so somebody looking at the node can tell which one it
            # got without going back to the build manifest.
            ln -sf stormcoredns "$scd_stage/coredns"
            record_asset binary stormcoredns "$scd_stage/stormcoredns" \
                "stormcoredns@$(git -C "$STORMCOREDNS_SRC" rev-parse --short HEAD 2>/dev/null)"
            # Named `coredns` so the manifest, the pallet mount and every
            # reference stay the same whichever implementation is in the image.
            golden_from_dir coredns 32M "$scd_stage" \
                "stormcoredns@$(git -C "$STORMCOREDNS_SRC" rev-parse --short HEAD 2>/dev/null)"
            rm -rf "$scd_stage"
        else
            echo "   SKIPPED: stormcoredns did not build"
        fi
    else
        echo "== coredns (upstream${USE_UPSTREAM_COREDNS:+: USE_UPSTREAM_COREDNS is set}) =="
    fi

    # No upstream CoreDNS fallback. The `coredns` golden is stormcoredns —
    # ours — and pulling registry.k8s.io when the build of ours fails does not
    # produce a working image, it produces a confusing one: a golden named
    # coredns holding something nobody here tests, shipped because a build
    # failed quietly.
    #
    # It has already cost a day. A stale `.coredns.src` stamp from this
    # fallback said registry.k8s.io while the golden held stormcoredns, and an
    # issue was filed against the wrong project on the strength of it (#19).
    #
    # If stormcoredns does not build, that is the thing to fix.
    if [ ! -f "$GOLDEN_STATE/coredns.done" ]; then
        echo "   no coredns golden — stormcoredns did not build, and there is"
        echo "   deliberately no upstream substitute"
    fi
fi

# ----------------------------------------------------------- node agent
#
# The kubelet and kube-proxy, on stormdbase like every other component.
#
# This one is different from the control-plane three in what it talks to: not
# just the apiserver, but *this node's engine*. It drives stormpump over the
# ring — `--runtime stormpump` — rather than through a CRI socket and a shim,
# because both sides are Rust and stormpump is driven by shared memory rather
# than by a socket protocol. See rustkube-node's `stormpump_runtime` for the
# argument.
if ! wanted rustkube-node; then
    :
elif [ -x "$STORMD_STATIC" ] && [ -d "$RUSTKUBE_NODE_SRC" ]; then
    echo "== rustkube-node — the kubelet and kube-proxy =="
    # The kubelet reaches the engine over https (#374).
    echo "@@SHIPS_WITH rustkube-node stormblock@>=golden-stormblock-9e36b0662d66"
    # The kubelet dials the node registry over https (#355), so it ships with
    # a registry that serves TLS, and starts before its pair exists
    # (stormblock-registry#253, v0.91.1).
    echo "@@SHIPS_WITH rustkube-node registry@>=golden-registry-8ba6d9542049"
    ( cd "$RUSTKUBE_NODE_SRC" && cargo build $(profile_flag "$RUSTKUBE_NODE_SRC") --quiet --locked --target x86_64-unknown-linux-musl )
    NB="$(target_dir "$RUSTKUBE_NODE_SRC")/x86_64-unknown-linux-musl/release"
    if [ -x "$NB/kubelet" ] && [ -x "$NB/kube-proxy" ]; then
        stage=$(mktemp -d); stormdbase_stage "$stage"
        cp "$NB/kubelet" "$NB/kube-proxy" "$stage/usr/bin/"
        chmod 755 "$stage/usr/bin/kubelet" "$stage/usr/bin/kube-proxy"
        # Where the host's /run is bound in, so the kubelet can reach the
        # engine's socket. Its own /run stays its own.
        # Mount targets. A bind mount whose target does not exist fails with
        # ENOENT at setup, and the container never starts — which reads as
        # "the node agent is broken" rather than "one directory is missing".
        mkdir -p "$stage/hostrun" "$stage/pallets" "$stage/var/log/pods" \
                 "$stage/var/lib/kubelet" \
                 "$stage/etc/cni/net.d" "$stage/opt/cni/bin" \
                 "$stage/run/cilium" "$stage/run/stormpump" "$stage/hostroot"
        # /var/run is /run here too, so that cilium-cni — which the kubelet
        # execs, in this mount namespace — resolves /var/run/cilium/cilium.sock
        # to the host's /run/cilium, where the agent actually created it.
        # Relative, so it still points inside whatever root it is read from.
        rm -rf "$stage/var/run"
        ln -sfn ../run "$stage/var/run"
        cat > "$stage/etc/stormd/config.toml" << 'CONF'
[general]
name = "rustkube-node"
log_dir = "/var/log/stormd"

[api_health]
# This container's API health for PID 1's node summary (#458, stormd#52):
# stormd writes its probes' states here, and the unit binds health.d in.
state_file = "/run/stormpump/health.d/rustkube-node.json"

[api]
bind = "0.0.0.0:9085"

# Last boot's Cilium CNI config goes before the kubelet starts (#646). Cilium
# writes /etc/cni/net.d/05-cilium.conflist only once its agent is ready
# (write-cni-conf-when-ready, 50-cilium-config.yaml), but /etc/cni/net.d is the
# cni-netd volume (#470) and keeps the file across a reboot or a power cut. So
# the kubelet found a network config at once and sent every pod to cilium-cni
# before there was an agent: the ADD made the host veth, failed, the DEL could
# not remove it (the agent never had the endpoint), and each retry on that
# sandbox met "unable to create veth pair: file exists" (×17 on pvetest1,
# coredns +18 s). Without the file the kubelet waits for the agent as upstream
# does. stormd's own rm applet (this golden has no shell, #579); -f, so a
# first boot or a flowsdn node with no such file is a clean exit.
[[process]]
name = "cni-stale-config"
command = "/usr/bin/rm"
args = ["-f", "/etc/cni/net.d/05-cilium.conflist"]
on_failure = "restart"
on_exit = "stop"

[[process]]
name = "kubelet"
command = "/usr/bin/kubelet"
# The node agent is the newest thing here and the one still being brought up.
env = { RUST_LOG = "info,kubelet=debug" }
args = [
  "--runtime", "stormpump",
  # The engine's socket, on the host's /run bound in at /hostrun. Not a CRI
  # socket — the flag is shared with the CRI runtime, and what is behind it
  # here is stormpump's ring.
  "--cri-socket", "/hostrun/stormpump.sock",
  "--apiserver", "https://${NODE_IP}:6443",
  # The CA this node minted for itself, so the kubelet can verify the
  # apiserver — and so that every pod's ca.crt is the same anchor rather than
  # a copy that can drift from it.
  "--apiserver-ca", "/data/stormcert/ca.crt",
  # Who it is (#76): system:node:<name> in system:nodes, minted by the
  # apiserver golden for this hostname.
  "--client-certificate", "/data/stormcert/kubelet.crt",
  "--client-key", "/data/stormcert/kubelet.key",
  # What it serves :10250 with (#81): from the node CA, minted by the
  # apiserver golden. Not waited for: stormd's `stat` and friends exit 0 on a
  # missing file (stormd#31), so there is no wait to write. A first
  # boot where the kubelet starts before the mint gets the self-signed
  # fallback until its next restart (rustkube-node#89), and
  # deploy/test/check-security.sh reports it.
  "--tls-cert-file", "/data/stormcert/kubelet-serving.crt",
  "--tls-private-key-file", "/data/stormcert/kubelet-serving.key",
  "--node-name", "${NODE_NAME}",
  # The node registry over TLS against the node CA (#355, rustkube-node#167);
  # it presents the engine token, which the registry takes as admin.
  "--registry", "https://127.0.0.1:5100",
  "--registry-ca", "/data/stormcert/ca.crt",
  # The engine over https, against the node CA (#374, rustkube-node#312); its
  # stormvm-block paths read the same file by default (stormvm#110).
  "--stormblock", "https://127.0.0.1:9090",
  "--stormblock-ca", "/data/stormcert/ca.crt",
  # Live migration's TLS (#682, rustkube-node#40, stormvm#30): qemu's memory
  # stream between two kubelets, each checking the other's certificate against
  # its node name. The kubelet-serving pair is that certificate: a join's
  # `stormcert-agent adopt --install` makes it the cluster-issued node
  # certificate (stormcluster ADOPTED_PAIRS; CN system:node:<node>, the
  # node's names, serverAuth and clientAuth) and ca.crt the cluster's anchors,
  # so two joined nodes trust each other. Read only when a migration starts and
  # copied into the machine's run directory then. An SNO never migrates; its
  # pair is the node CA's. The other half, --stormstorage, comes from env.d
  # (STORMSTORAGE_URL) once the cluster's stormstorage exists (#354).
  "--migration-tls-cert", "/data/stormcert/kubelet-serving.crt",
  "--migration-tls-key", "/data/stormcert/kubelet-serving.key",
  "--migration-tls-ca", "/data/stormcert/ca.crt",
  # Its credential for the cluster stormstorage's disk-migration verbs
  # (stormstorage#117): kube-system/vm-migration's token, read at each call.
  "--stormstorage-token-file", "/data/stormcert/vm-migration.token",
  # Pods per node: OpenShift's 250, not upstream's 110 (owner 2026-10-06,
  # rustkube#205, #329). A 100-Pod burst on pvetest1 waited ~60 s for slots at
  # 110. The kubelet writes it to the Node's capacity and allocatable pods
  # (rustkube-node#165); the pod range per node follows (stormcos-cilium, /23).
  "--max-pods", "250",
  # The most one service's log directory takes (rustkube-node#493). Never more
  # than 75 % of its volume whatever this says, so a 64 MiB volume is still held
  # at ~45 MiB, and a 1 GiB one (#1842) is used past the default 40Mi.
  "--node-log-max-size", "768Mi",
  # Static pods (#559, owner #556 (C)): the control plane runs here, so its
  # probes are the kubelet's. boot.d 30-kube's tasks place each pod's manifest
  # on the host's /run (bound in at /run), only on sno and master nodes; the
  # kubelet watches the directory, before it exists too.
  "--pod-manifest-path", "/run/kubernetes/manifests",
]
on_failure = "restart"
on_exit = "restart"
depends_on = ["cni-stale-config"]
# Ready when the apiserver answers. A ready_probe gates only this stormd's
# dependents (stormd README): the kubelet itself starts at once, as it must to
# run static pods before there is an apiserver (#559).
ready_probe = { type = "http", url = "https://127.0.0.1:6443/healthz", interval_secs = 2 }

# API health (#458): the pods it runs, a real read of its own state. The
# kubelet authenticates the bearer and authorises it through the apiserver
# (TokenReview, SubjectAccessReview), so an apiserver stall shows here too;
# the apiserver's own probe says which. node-admin's token, from tier-0.
[[process.api]]
name = "pods"
url = "https://127.0.0.1:10250/pods"
p99_ms = 300
timeout_secs = 10
token_file = "/data/stormcert/node-admin.token"
restart_after_stalled_secs = 600

# kube-proxy is not run: Cilium replaces it.
#
# `kube-proxy-replacement: "true"` puts service load balancing in eBPF, which
# removes the whole iptables service dataplane — and with it the module hunt
# that cost several boots, since every xt_ extension kube-proxy reached for had
# to exist on a node that could not load one. Two implementations of the same
# thing, one of them programming rules the other would fight over, is worse
# than either.
CONF
        # The apiserver URL from env: a worker's kubelet, or a demoted master's,
        # points at the cluster's endpoint, which stormcluster writes into
        # env.d/rustkube-node (#282, stormcluster#21).
        env_default_flag "$stage/etc/stormd/config.toml" kubelet --apiserver APISERVER_URL || exit 1
        stormd_api_tls "$stage/etc/stormd/config.toml" || exit 1
        # Each node service's project (#1020): the kubelet shows a PID 1 asset's
        # mirror pod in the namespace this map names (rustkube-node reads
        # /etc/kubernetes/mirror-namespaces.json when it is there; before that,
        # kube-system for all). From deploy/node/projects.toml, as 08-projects.yaml.
        mkdir -p "$stage/etc/kubernetes"
        python3 "$(cd "$(dirname "$0")" && pwd)/node/projects.py" map > "$stage/etc/kubernetes/mirror-namespaces.json" \
            || { echo "   ERROR: deploy/node/projects.py could not make the mirror-pod namespace map (#1020)" >&2; exit 1; }
        golden_stormd rustkube-node 64M "$stage" "rustkube-node@$(src_commit rustkube-node)"
    else
        echo "   MISSING: kubelet or kube-proxy in $NB"
    fi
else
    if [ ! -d "$RUSTKUBE_NODE_SRC" ]; then
        echo "== rustkube-node — SKIPPED: no source at $RUSTKUBE_NODE_SRC =="
    else
        echo "== rustkube-node — SKIPPED: no stormd at $STORMD_STATIC =="
    fi
    drop_stale_golden rustkube-node
fi

# ------------------------------------------------------- node web services
#
# stormdrive, stormstorage and stormconsole: three axum daemons, each a
# stormdbase golden like every other component here. None of them has ever been
# built as a container — they ship a systemd unit and nothing else — so this is
# the whole of the packaging, and it replaces the unit rather than wrapping it.
#
# Built from a checkout, statically against musl, for the reason the control
# plane gives at length: a dynamically linked binary boots if and only if its
# loader and libraries are exactly where it expects them, and a static binary in
# a golden has one file to be wrong about.
#
# Each keeps a single JSON file written tmp-and-rename. That is one writer and
# no database engine, which is the easiest thing there is to put on a volume —
# and it is why `data_dir` is set here at all: unset, both daemons keep their
# state in memory and forget it on restart, which for a drive inventory means
# forgetting every disk it has ever seen.
service_golden() {
    # $6 is the health path — **not** assumed.
    #
    # stormdrive and stormstorage serve /api/v1/health; stormconsole serves
    # /healthz. A probe against a path a service does not have fails for ever
    # and restarts a process that is working, which is the failure the control
    # plane's comment above already warns about — and the one where the
    # symptom, a service that will not stay up, points at the service.
    local name="$1" size="$2" src="$3" port="$4" conf_body="$5" health="${6:-/api/v1/health}"
    # $7 is the argv, for a service that is not configured by a TOML file.
    # cadvisor takes flags and no config; assuming --config gave it an argument
    # it does not understand, and a service that exits on its own command line
    # looks like a service that is broken.
    local argv="${7:-\"--config\", \"/etc/$name/$name.toml\"}"
    wanted "$name" || return 0
    echo "== $name — a node web service =="
    # A stage build fetches only the special components' trees: a service
    # golden is stormcentral's (`component build <name>`), from its registry
    # entry. Named in ONLY here, it had no source, and the build died on a
    # bare `cd: …/no-source/<name>` that said nothing of why (#502).
    if [ ! -d "$src" ]; then
        echo "   $name: a service golden, built by stormcentral (component build $name), not by this build: no source at $src"
        echo "   (its -data/-logs blanks are this build's: ONLY=\"$name-data $name-logs\")"
        return 1
    fi
    ( cd "$src" && cargo build $(profile_flag "$src") --quiet --locked --target x86_64-unknown-linux-musl )
    local bin; bin="$(musl_bin "$src" "$name")"
    if [ ! -x "$bin" ]; then
        echo "   MISSING: $name in $(dirname "$bin")"
        return 1
    fi
    local stage; stage=$(mktemp -d)
    stormdbase_stage "$stage"
    cp "$bin" "$stage/usr/sbin/$name"
    chmod 755 "$stage/usr/sbin/$name"
    # Its own config and state directories. A daemon told to write a data dir
    # that does not exist fails at start, and a mount target that does not exist
    # fails earlier and less clearly — the bind returns ENOENT and the container
    # never starts, which reads as "the service is broken".
    mkdir -p "$stage/etc/$name" "$stage/var/lib/$name"
    printf '%s\n' "$conf_body" > "$stage/etc/$name/$name.toml"
    cat > "$stage/etc/stormd/config.toml" << CONF
[general]
name = "$name"
log_dir = "/var/log/stormd"

[api_health]
# This container's API health for PID 1's node summary (#458, stormd#52):
# stormd writes its probes' states here, and the unit binds health.d in.
state_file = "/run/stormpump/health.d/$name.json"

[api]
# stormd's own API, on the node's address rather than loopback: a service
# nothing off the node can reach cannot be asked what is wrong with it, and
# that is the moment someone wants to ask.
bind = "0.0.0.0:$((port + 100))"

[[process]]
name = "$name"
command = "/usr/sbin/$name"
args = [$argv]
on_failure = "restart"
on_exit = "restart"
# A config it cannot run on is not a restart's problem (stormpump#7).
# stormconsole exits 78 (EX_CONFIG) with one fatal line on stderr for exactly
# that; restarting it loops for ever and buries the reason under the next
# attempt. stormd >= 0.7.0 marks the process failed once and leaves the
# container up for somebody to read it. Harmless on a service that never
# exits 78.
no_restart_exit_codes = [78]

# No liveness (#523): Kubernetes' job, not stormd's (ignored since stormd#48).
# stormcentral's own service goldens follow (stormcentral#607).
CONF
    golden_stormd "$name" "$size" "$stage" "$name@$(src_commit "$name")"
}

# Under ONLY, the services region is entered only for a service it names. Its
# SKIPPED branches read "not built" as "not carried", which under ONLY is not
# what *_BUILT means.
if wanted_any stormdrive stormstorage stormconsole cadvisor stormlb vmimages stormvm stormimds stormipmi; then
if [ -n "${STORMDRIVE_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    service_golden stormdrive 32M "$STORMDRIVE_SRC" 9092 \
'# stormdrive under stormd, in a golden.
#
# listen_addr is every address, not loopback: this container uses the host
# network and the console reaches it across the fleet.
listen_addr = "0.0.0.0:9092"
# Without this the inventory is in memory only, and a restart forgets every
# drive it has ever seen — including the wear and thermal history, which is the
# part that cannot be re-derived by looking again.
data_dir = "/var/lib/stormdrive"
# The node'"'"'s apiserver (#296): stormdrive presents its storage-admin token
# (kube-system/stormdrive, from tier-0) on the engine'"'"'s destructive verbs (slab
# format, drive close; stormdrive#46), and reviews bearers on its own writes.
# controller = false until the release ships stormdrive'"'"'s Drive and
# DriveOperation CRDs and its controller role.
[kubernetes]
api_url = "https://127.0.0.1:6443"
ca_file = "/data/stormcert/ca.crt"
token_file = "/data/stormcert/stormdrive.token"
controller = false
'
else
    # Say which precondition failed. "no source" when the source is
    # present and stormd is not sent you looking in the wrong place.
    if [ -z "${STORMDRIVE_BUILT:-}" ]; then
        echo "== stormdrive — SKIPPED: no source at $STORMDRIVE_SRC =="
    else
        echo "== stormdrive — SKIPPED: no stormd at $STORMD_STATIC =="
        echo "   build it: cd $STORMD_SRC && cargo build $(profile_flag "$STORMD_SRC") --target x86_64-unknown-linux-musl"
    fi
    drop_stale_golden stormdrive
    drop_stale_golden stormdrive-data
    drop_stale_golden stormdrive-logs
fi

if [ -n "${STORMSTORAGE_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # cadvisor — per-container and per-VM resource metrics.
    #
    # The measurement half of stormpump#8: limits without measurement are
    # guesses, and "which workload is hammering the disk" has no answer here
    # today. cgroup v2 native, so it reads the same hierarchy stormpump writes,
    # and API-compatible with google/cadvisor so anything that already scrapes
    # cadvisor works unchanged.
    #
    # 9096, not 9095: stormvm has 9095 by its own conventions and predates
    # this. Two services on one port is a boot that half works.
    #
    # Flags, not a config file — hence the argv override.
    if [ -n "${CADVISOR_BUILT:-}" ]; then
        service_golden cadvisor 32M "$CADVISOR_SRC" 9096 \
'# cadvisor takes flags; this file exists so the mount target does.' \
            /healthz \
            '"--port", "9096", "--listen-ip", "0.0.0.0"'
    fi

    service_golden stormstorage 32M "$STORMSTORAGE_SRC" 9093 \
'# stormstorage under stormd, in a golden.
listen_addr = "0.0.0.0:9093"
data_dir    = "/var/lib/stormstorage"

# The engine'"'"'s minted token (stormblock 19, #104). stormstorage reads it from
# [local], not the top level, and not from STORMBLOCK_TOKEN_FILE; unset, it
# looks in /etc/stormblock/api_token, which a node does not have.
[local]
token_file = "/run/stormblock/engine/api_token"
# The node'"'"'s apiserver (#296): stormstorage'"'"'s storage-admin token
# (kube-system/stormstorage, from tier-0), presented on the engine'"'"'s array
# verbs (stormstorage#47) and for its PV/PVC reads.
[kubernetes]
token_file = "/data/stormcert/stormstorage.token"
ca_file = "/data/stormcert/ca.crt"
'
else
    # Say which precondition failed. "no source" when the source is
    # present and stormd is not sent you looking in the wrong place.
    if [ -z "${STORMSTORAGE_BUILT:-}" ]; then
        echo "== stormstorage — SKIPPED: no source at $STORMSTORAGE_SRC =="
    else
        echo "== stormstorage — SKIPPED: no stormd at $STORMD_STATIC =="
        echo "   build it: cd $STORMD_SRC && cargo build $(profile_flag "$STORMD_SRC") --target x86_64-unknown-linux-musl"
    fi
    drop_stale_golden stormstorage
    drop_stale_golden stormstorage-data
    drop_stale_golden stormstorage-logs
fi

if [ -n "${STORMCONSOLE_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # /healthz, not /api/v1/health — stormconsole's own, confirmed by the
    # session that built it. The SPA is embedded in the binary, so the golden
    # is one file plus its config, and it runs on defaults if the config is
    # absent.
    service_golden stormconsole 32M "$STORMCONSOLE_SRC" 9094 \
'# stormconsole under stormd, in a golden.
listen_addr = "0.0.0.0:9094"
data_dir    = "/var/lib/stormconsole"

# The engine refuses reads without its minted token (stormblock 19, #94,
# #104). The unit mounts the host'"'"'s /run/stormblock read-only; the console
# reads this file once at startup and sends it as a bearer. It does not read
# STORMBLOCK_TOKEN_FILE, so the env in its unit is not enough on its own.
[stormblock]
token_file = "/run/stormblock/engine/api_token"' /healthz
else
    # Say which precondition failed. "no source" when the source is
    # present and stormd is not sent you looking in the wrong place.
    if [ -z "${STORMCONSOLE_BUILT:-}" ]; then
        echo "== stormconsole — SKIPPED: no source at $STORMCONSOLE_SRC =="
    else
        echo "== stormconsole — SKIPPED: no stormd at $STORMD_STATIC =="
        echo "   build it: cd $STORMD_SRC && cargo build $(profile_flag "$STORMD_SRC") --target x86_64-unknown-linux-musl"
    fi
    drop_stale_golden stormconsole
    drop_stale_golden stormconsole-data
    drop_stale_golden stormconsole-logs
fi

if [ -n "${STORMLB_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # The L7 half of inbound: the Host-header router over HTTPRoutes that
    # docs/routing.md calls "the one remaining piece". [router] alone is a
    # complete config — on a single node the VIP is the node's own address —
    # and the apiserver, poll interval and TLS posture are its defaults.
    # /healthz is the router's own, answered for any host no route claims;
    # 127.0.0.1 is never a route's hostname, so the probe is stable.
    service_golden stormlb 32M "$STORMLB_SRC" 80 \
'# stormlb under stormd, in a golden. Router only: the wildcard
# *.storm1.<zone> resolves to this node, and this demuxes the Host header
# onto whatever HTTPRoutes declare.
# `auto`, not the wildcard: 0.0.0.0:80 includes 169.254.169.254, which the
# metadata service binds, and whichever started second crash-looped on
# EADDRINUSE with neither log saying they were fighting over a port.
[router]
listen = "auto:80"
# Routes to an https backend (storm.io/backend-protocol: https; stormdrive,
# #352) are verified against the node CA, from tier-0 (read-only).
backend_ca_file = "/data/stormcert/ca.crt"' /healthz
else
    if [ -z "${STORMLB_BUILT:-}" ]; then
        echo "== stormlb — SKIPPED: no source at $STORMLB_SRC =="
    else
        echo "== stormlb — SKIPPED: no stormd at $STORMD_STATIC =="
    fi
    drop_stale_golden stormlb
    drop_stale_golden stormlb-data
    drop_stale_golden stormlb-logs
fi

if [ -n "${VMIMAGES_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # /healthz, not /api/v1/health: this daemon answers the first and not
    # the second, and a probe on a path it does not serve restarts a
    # working process for ever. /readyz is the other door — it reports
    # whether sbregistry answers — and is deliberately not the liveness
    # probe: an operator whose registry is down is not a process to kill.
    #
    # The registry endpoint is the one thing here that is a site's fact and
    # not the image's. It is written per cluster; an image cannot know it.
    service_golden vmimages 32M "$VMIMAGES_SRC" 9099 \
'# vmimages — the cloud-image catalogue and golden lifecycle, under stormd.
listen = "0.0.0.0:9099"
resyncSeconds = 30

[registry]
# The sbregistry on this node, which is where an imported image belongs.
#
# It pointed at forge, the build appliance. That is where goldens are built
# for the *image*, and it is the wrong place for one imported on a running
# cluster: this node already runs sbregistry on :5100, the VM that clones the
# golden runs here, and sending the bytes to another machine means they cross
# the network twice — out to forge and back as a clone — to land on the disk
# they started beside. It also makes importing depend on a build box being
# reachable, which is not a dependency a running cluster should carry.
#
# Override per site if goldens really are meant to land centrally.
endpoint = "https://127.0.0.1:5100"

# No ServiceAccount here — this is a stormd service, not a Pod — so the
# apiserver is named, and verified against the same CA every other
# component on this node verifies.
[kube]
apiserver = "https://127.0.0.1:6443"
ca = "/data/stormcert/ca.crt"

[defaults]
arch = "x86_64"
# A node that is not this one is found from its Node object
# (storm.io/stormblock-endpoint) or reached on its address at this port.
stormblockPort = 9090' /healthz
else
    echo "== vmimages — SKIPPED: no source at $VMIMAGES_SRC =="
    drop_stale_golden vmimages
    drop_stale_golden vmimages-data
    drop_stale_golden vmimages-logs
fi

if [ -n "${STORMVM_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # The console doors: serial, VNC, and the verbs that act on a machine.
    #
    # `/healthz` is real — `stormvm-console`'s router serves it beside
    # `/api/v1/vms` — which matters because a probe on a path a service does
    # not have restarts a working process for ever.
    #
    # Flags, not a config file: `serve` is a subcommand with arguments and
    # would exit on `--config`, which reads as a service that is broken. The
    # address is stormvm's own default, spelled out here so changing it is an
    # edit to this line rather than a surprise from a default moving.
    #
    # The run directory is the coupling to the kubelet, which registers every
    # machine it starts there. Both mount the host's /run, so this restarts
    # without disturbing a guest and without a cluster to ask.
    service_golden stormvm 32M "$STORMVM_SRC" 9095 \
'# stormvm serve takes flags, not this file. Kept so the golden has the
# same shape as every other service golden.' /healthz \
'"serve", "--addr", "127.0.0.1:9095", "--run-dir", "/run/stormvm"'
else
    echo "== stormvm — SKIPPED: no source at $STORMVM_SRC =="
    drop_stale_golden stormvm
    drop_stale_golden stormvm-data
    drop_stale_golden stormvm-logs
fi

if [ -n "${STORMIMDS_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # `/admin/health` on 8169, not `/health`.
    #
    # stormimds serves two listeners: the metadata API on
    # 169.254.169.254:80, which has `/health` beside `/latest/meta-data/`,
    # and the admin API on 127.0.0.1:8169, which has `/admin/health`. The
    # probe goes to the port this golden declares — 8169 — where `/health`
    # does not exist, so a working service failed liveness every fifteen
    # seconds and was restarted with a doubling backoff for ever.
    #
    # Which is exactly the failure `service_golden`'s own comment warns
    # about, on a service that had two health paths and I picked the one on
    # the other port.
    # The config stormimds actually reads: two listeners, named.
    #
    # The generated `[server] listen` is not a key it has. Its own defaults
    # are `metadata_bind = 169.254.169.254:80` and `admin_bind =
    # 127.0.0.1:8169`, and both are stated here rather than left to a default
    # so the golden says what it binds.
    service_golden stormimds 32M "$STORMIMDS_SRC" 8169 \
'# stormimds under stormd, in a golden.
#
# Two listeners. The metadata API answers guests on the link-local address
# every cloud image asks; the admin API is loopback-only, because it is how
# this node is told things and no guest may reach it.
[server]
metadata_bind = "169.254.169.254:80"
admin_bind = "127.0.0.1:8169"
# Guests are answered from the kubelet'"'"'s GET /vmInstance/{address} (#330,
# stormimds#12): this is stormimds'"'"'s own token (kube-system/stormimds, minted
# into tier-0 by the apiserver golden), which the kubelet accepts through
# TokenReview. Re-read on every request.
[kubelet]
token_file = "/data/stormcert/stormimds.token"
' /admin/health
else
    echo "== stormimds — SKIPPED: no source at $STORMIMDS_SRC =="
    drop_stale_golden stormimds
    drop_stale_golden stormimds-data
    drop_stale_golden stormimds-logs
fi

if [ -n "${STORMIPMI_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # The REST API (host power, the stormview feed, the SOL console) on
    # :9097. /healthz, not /readyz: /readyz says whether its CRDs are in yet,
    # and an operator waiting on the apiserver is not a process to restart.
    # 64M: the static binary is ~16 MB and ext4 wants ~2.2x.
    service_golden stormipmi 64M "$STORMIPMI_SRC" 9097 \
'# stormipmi — bare-metal host management, under stormd.
# Top-level keys are its config file (camelCase), not a [server] table: the
# binary refuses unknown fields and exits 78 on a config it cannot run.
listen = "0.0.0.0:9097"
dataDir = "/var/lib/stormipmi"

# No ServiceAccount — a stormd service, not a Pod — so the apiserver is
# named and verified against the node CA, as vmimages does.
[kube]
apiserver = "https://127.0.0.1:6443"
ca = "/data/stormcert/ca.crt"

[power]
softOffTimeoutSeconds = 180
pollSeconds = 30

# The forge it repoints boothost on and lists releases from: the engine on
# the same node, which is a forge on every SNO (stormblock#287, #269). Its
# token is the one the engine mints for itself.
[stormblock]
endpoint = "http://127.0.0.1:9090"
tokenFile = "/run/stormblock/engine/api_token"' /healthz
else
    echo "== stormipmi — SKIPPED: no source at $STORMIPMI_SRC =="
    drop_stale_golden stormipmi
    drop_stale_golden stormipmi-data
    drop_stale_golden stormipmi-logs
fi
fi   # wanted: a node web service

if [ -n "${STORMRDP_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # The admin listener answers /healthz on loopback, the port stormd probes.
    # The config matches stormcentral's components/stormcos.toml, which is what
    # a staged build ships; keep the two the same.
    service_golden stormrdp 32M "$STORMRDP_SRC" 9101 \
'# stormrdp under stormd: RDP to the VMs this node runs (#69).
listen = "0.0.0.0:3389"
admin_listen = "127.0.0.1:9101"
rdg_listen = "0.0.0.0:8443"
state_dir = "/var/lib/stormrdp"

[vms]
run_dir = "/run/stormvm"

# The node CA and the gateway'"'"'s token, from tier-0 (read-only mount).
[cluster]
apiserver = "https://127.0.0.1:6443"
ca_file = "/data/stormcert/ca.crt"
token_file = "/data/stormcert/stormrdp.token"' /healthz
else
    echo "== stormrdp — SKIPPED: no source at $STORMRDP_SRC =="
    drop_stale_golden stormrdp
    drop_stale_golden stormrdp-data
    drop_stale_golden stormrdp-logs
fi

if [ -n "${MINISMBD_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # Its config is stormcentral's registry entry; the staged harness's stand-in.
    service_golden minismbd 16M "$MINISMBD_SRC" 8445 \
'# minismbd under stormd, in a golden.
listen = "0.0.0.0:445"
[api]
listen = "127.0.0.1:8445"' /api/v1/status
else
    echo "== minismbd — SKIPPED: no source at $MINISMBD_SRC =="
    drop_stale_golden minismbd
    drop_stale_golden minismbd-data
    drop_stale_golden minismbd-logs
fi

if [ -n "${SECTIONSYSTEMS_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # Its config is stormcentral's registry entry; the staged harness's stand-in.
    service_golden sectionsystems 32M "$SECTIONSYSTEMS_SRC" 9103 \
'# sectionsystems under stormd, in a golden.
listen = "0.0.0.0:9103"
data_dir = "/var/lib/sectionsystems"' /healthz
else
    echo "== sectionsystems — SKIPPED: no source at $SECTIONSYSTEMS_SRC =="
    drop_stale_golden sectionsystems
    drop_stale_golden sectionsystems-data
    drop_stale_golden sectionsystems-logs
fi

if [ -n "${STORMOPTIONS_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # Its config is stormcentral's registry entry; the staged harness's stand-in.
    service_golden stormoptions 32M "$STORMOPTIONS_SRC" 9106 \
'# stormoptions under stormd, in a golden.
listen = "0.0.0.0:9106"' /healthz
else
    echo "== stormoptions — SKIPPED: no source at $STORMOPTIONS_SRC =="
    drop_stale_golden stormoptions
    drop_stale_golden stormoptions-data
    drop_stale_golden stormoptions-logs
fi

if [ -n "${STORMUPDATE_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # Its config is stormcentral's registry entry (component edit stormupdate);
    # this is the staged harness's stand-in. /healthz answers while it serves.
    service_golden stormupdate 32M "$STORMUPDATE_SRC" 9088 \
'# stormupdate under stormd, in a golden.
listen = "0.0.0.0:9088"' /healthz
else
    echo "== stormupdate — SKIPPED: no source at $STORMUPDATE_SRC =="
    drop_stale_golden stormupdate
    drop_stale_golden stormupdate-data
    drop_stale_golden stormupdate-logs
fi

if [ -n "${STORMCLUSTER_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    # Its API on :9102, and /healthz is its own liveness path (stormcluster
    # README). node_api.port and endpoint.mode stay unset until #38 and #47's
    # endpoint decision; until then it refuses those operations with the reason.
    # No [node] table: stormd fills ${NODE_NAME}/${NODE_IP} only in argv and
    # env, never in a config file, and stormcluster ignores a value that still
    # holds `${` (its identity.rs), so the table did nothing. stormcluster finds
    # its name and address itself (#214; the registry copy is stormcluster#32).
    service_golden stormcluster 32M "$STORMCLUSTER_SRC" 9102 \
'# stormcluster under stormd, in a golden.' /healthz
else
    echo "== stormcluster — SKIPPED: no source at $STORMCLUSTER_SRC =="
    drop_stale_golden stormcluster
    drop_stale_golden stormcluster-data
    drop_stale_golden stormcluster-logs
fi

# ------------------------------------------------------- data containers
#
# A data container is a CoW of an empty golden. That is the whole difference
# between it and a scratch one: the same mechanism, kept rather than thrown
# away. An empty golden costs almost nothing in the pallet — the builder skips
# runs of zeros — and every clone of it costs nothing until written.
#
# One per service that keeps state, because a container's data is its own.
#
# `-data` is what the service writes; `-logs` is what stormd writes about it.
# Separate volumes rather than a directory inside the data one, because the log
# volume is meant to be handled on its own: rotated per boot, and scraped into
# a must-gather before it is reused.
#
# One writer each, always. A single shared log volume would be several
# containers writing one ext4 filesystem at once, which corrupts it — the same
# rule that governs every other volume on this node.
wanted stormblock-data && echo "== stormblock data — an empty filesystem to be kept =="
blank_golden stormblock-data 64M
# The node registry's blob store and its upload staging (#122, owner chose A):
# every image pushed to the node lands here, so 64 MiB refused anything over
# ~60 MB with ENOSPC (507). 4 GiB, as kubelet-data: thin, so it costs only what
# is written, and it lives on the data slab, which grows to the disk at install.
wanted registry-data && echo "== registry data — the node registry's blob store =="
blank_golden registry-data 4G

# Blank goldens for PersistentVolumeClaims, one per size class.
#
# A PVC is a CoW clone of one of these — the same mechanism as a data
# container, kept rather than thrown away. That is what makes a claim cost
# nothing: the filesystem was made once here, at build time, and every claim
# after that is a clone that occupies no space until it is written.
#
# The alternative is mkfs per claim, which is the slowest thing in a pod start
# and pointless when the result is byte-identical every time.
#
# Sizes are classes, not exact sizes: a claim takes the smallest golden that
# holds it. Round numbers because a claim for 100 MiB should not mint a new
# golden — that would put an mkfs back on the pod-start path by the back door.
# The ladder starts small on purpose.
#
# A 1 MiB claim is not a rounding error: a volume holding one config file or
# one small state file is a real and common shape, and giving it 64 MiB wastes
# nothing in space — a blank is sparse — but it does waste the *class*. The
# classes are also the **quota**: a claim rounds up to one and that class is
# its ceiling, so the ladder is how a claim's size is limited without anyone
# writing a quota system.
#
# Cheap at the bottom, expensive at the top: a blank is carried twice, as the
# golden and as the slab's clone of it, so 1M+16M+64M+256M+1G costs about
# 2.6 GB while adding 5G and 10G costs 32 GB — which is what overflowed a
# 32 GB image. The large classes belong on a node whose data drive is sized
# for them, not in a test image.
# Named the way the registry looks them up.
#
# sbregistry finds a blank by *name*, derived from its size:
# `pvc-ext4j-<mib>m`. The image called them `pvc-1M`, so a node with five
# sealed blanks in front of it reported "0 of 5 blank size(s) sealed — BUILD
# DEFECT" and formatted every claim on demand. Nothing was missing; the two
# sides had different names for the same thing and neither could see the
# other's.
#
# The `j` is for the journal these keep, which they do because a blank is
# cloned and then written.
for spec in 1M:1 16M:16 64M:64 256M:256 1G:1024; do
    size=${spec%%:*}; mib=${spec##*:}
    wanted "pvc-ext4j-${mib}m" && echo "== blank PVC golden $size =="
    blank_golden "pvc-ext4j-${mib}m" "$size"
done

# The engine's own state.
#
# An ordinary ext4 filesystem, and the engine reads it *itself* — the same
# library that builds these goldens, in-process, with no mount, no loop device
# and no ublk export. So it is the one volume on the node that is never served,
# which is exactly the point: a data directory on a volume the engine exports
# is a cycle, and it wedged this node four seconds into every boot.
#
# Not in rd.stormblock.mount= for the same reason. Nothing mounts this.
wanted_any cni-bin stormcert-data stormcert-escrow stormblock-state && echo "== stormblock state — what the engine remembers =="
# The CNI plugin directory, on its own volume.
#
# **A hostPath write lands on the node's root filesystem, and that root is a
# golden sized for the engine, not for payloads.** Cilium's install-cni-binaries
# copies ~40 MB of plugins into /opt/cni/bin; on a 64 MiB root with 49 MB free
# it wrote until the filesystem was full, and a full root is a node-down
# condition — the kubelet could no longer create pod log directories, so every
# subsequent pod failed to spawn with an error that named neither space nor
# this path.
#
# 256 MiB because the plugins are tens of megabytes and a second CNI alongside
# Cilium is an ordinary thing to want.
#
# **Not blank since #495:** it carries the standard CNI plugins (bridge,
# macvlan, ipvlan, vlan, host-local, static, dhcp, tuning and the rest) for a
# pod's NetworkAttachmentDefinitions (#249, rustkube-node#233): upstream
# containernetworking/plugins' static release as pinned
# (deploy/upstream-pins.txt; members/cni-plugins.sh refuses any other sha256 and
# any dynamically linked plugin, #447). One traced volume for every CNI binary:
# each install clones it from the release (it is in the system slab), so a
# release's plugins reach the node with nothing copied at boot, and Cilium's or
# flowsdn's install-cni add their own to the clone.
if wanted cni-bin; then
CNIB_OUT=$(mktemp -d)
if "$(dirname "$0")/members/cni-plugins.sh" "$CNIB_OUT" "$ASSET_CACHE"; then
CNIB_PROV=$(cat "$CNIB_OUT/.provenance")
GOLDEN_KEY="cnib 256M $(cd "$CNIB_OUT" && sha256sum bin/* | sha256sum | cut -c1-16)@$(recipe_at $LINENO)"
if ! golden_unchanged cni-bin "$GOLDEN_KEY"; then
    CNIB_MNT=$(mkfs_golden cni-bin 256M)
    cp "$CNIB_OUT"/bin/* "$CNIB_MNT/"
    chmod 755 "$CNIB_MNT"/*
    cp "$CNIB_OUT/LICENSE" "$CNIB_MNT/.LICENSE.cni-plugins"
    cp "$CNIB_OUT/.provenance" "$CNIB_MNT/.PROVENANCE"
    for p in "$CNIB_OUT"/bin/*; do
        record_asset binary "cni-${p##*/}" "$CNIB_MNT/${p##*/}" "$CNIB_PROV"
    done
    seal "$CNIB_MNT"
    golden_source cni-bin "$CNIB_PROV"
    read -r _ _cnibtag _cnibcommit _cniburl _cnibsha _ <<< "$(awk '!/^#/ && $1 == "cni-plugins"' "$(dirname "$0")/upstream-pins.txt")"
    golden_origin cni-bin upstream "project=containernetworking/plugins;tag=$_cnibtag;commit=$_cnibcommit;url=$_cniburl;sha256=$_cnibsha"
stamp_golden cni-bin "$GOLDEN_KEY" "$CNIB_PROV"
report cni-bin
fi
else
    echo "   MISSING: cni-plugins as pinned — cni-bin not built; NetworkAttachmentDefinitions would fail"
    exit 1
fi
rm -rf "$CNIB_OUT"
fi   # wanted cni-bin

# The kubelet's directory and the pods' log directory, on volumes of their own
# (#231). The same failure as cni-bin's, one directory over: both lived on the
# host root, a clone of the stormpump golden (tens of MiB, ro-kind, no
# journal), so every pod's volumes and logs filled it, and on a node that
# boots from its own disk they stay there from one boot to the next. server3
# on 11.65 came back from a power cut with DiskPressure and ENOSPC for every
# new pod ("could not create container log dir … No space left on device"),
# cilium among them, so the pod network never came back.
#
#   kubelet-data → /var/lib/kubelet   pod volumes (emptyDir, projected,
#                                      configmaps), the kubelet's state; data
#                                      slab, as everything a node writes
#   pod-logs     → /var/log/pods      container logs; system slab, per boot
#                                      like every service's -logs
#
# Journaled ext4 (blank kind). Sparse, so the size costs nothing until it is
# written; how a node grows one past it is #122's question.
wanted kubelet-data && echo "== kubelet data =="
blank_golden kubelet-data 4G
wanted pod-logs && echo "== pod logs =="
blank_golden pod-logs 2G

# Every service's logs in one volume at /l (#647, owner B), staged ahead of
# the switch (wip/647-node-logs), which needs this golden first: a directory per
# service whose unit binds `/logs/<svc>`, read from the units' own `volume`
# lines in this script, so a new service's directory follows its unit. A bind
# whose source is missing stops the container, so they are made here, in the
# golden. Replaced by an install, like pod-logs (the system half).
NODE_LOGS_DIRS=$(grep -oE '^volume +[a-z0-9]+ +/logs/[a-z0-9-]+$' "$0" | awk '{print $3}' | sed 's|^/logs/||' | sort -u | tr '\n' ' ')
if wanted node-logs; then
    echo "== node logs: ${NODE_LOGS_DIRS% } =="
    _key="node-logs 2G dirs $(printf '%s' "$NODE_LOGS_DIRS" | sha256sum | cut -c1-16)@$(recipe_at $LINENO)"
    if ! golden_unchanged node-logs "$_key"; then
        [ -n "$NODE_LOGS_DIRS" ] || { echo "   node-logs: no /logs/<svc> volume found in the units" >&2; exit 1; }
        MNT=$(mkfs_golden node-logs 2G) || exit 1
        for _d in $NODE_LOGS_DIRS; do mkdir -p "$MNT/$_d"; done
        seal "$MNT"
        stamp_golden node-logs "$_key" "blank ext4 2G, a directory per service: $NODE_LOGS_DIRS"
        report node-logs
    fi
fi

# The network agents' host directories, off the root (#470). The root is
# mounted read-only, and 12.08 showed what still wrote to it (#500): the CNI
# config (Cilium's agent and flowsdn's install-cni write the host's
# /etc/cni/net.d) and flowsdn's state (/var/lib/flowsdn, a DirectoryOrCreate
# hostPath). The plugins' /opt/cni/bin is the cni-bin volume already.
#
#   cni-netd      → /etc/cni/net.d     every edition; system slab, so an
#                                      install replaces it and a conflist from
#                                      another network never outlives a
#                                      flavor change (00-flowsdn would sort
#                                      before 05-cilium)
#   flowsdn-state → /var/lib/flowsdn   the flowsdn edition only (`?` mount)
wanted cni-netd && echo "== CNI config =="
blank_golden cni-netd 16M
wanted flowsdn-state && echo "== flowsdn state =="
blank_golden flowsdn-state 64M

# Tier-0: this node's own certificate authority and the certificates it issues.
#
# **A local volume, mounted before the network, and never in the image.** The
# private key is generated on the node at first boot and never leaves it, so it
# cannot be baked into an artifact that gets copied to other nodes. Small: a CA
# and a handful of leaves.
blank_golden stormcert-data 64M

# Tier-0's escrow (#1726, stormcert#205): one sealed escrow.json and its
# status.json, a few KiB. Its own volume, so an erase of stormcert-data
# (stormblock#788) leaves it. 16M, the smallest blank the build makes.
blank_golden stormcert-escrow 16M

blank_golden stormblock-state 64M

# The control container's kept /root and /maint (#968): scripts, firmware
# images and vendor installers that must outlive an update. 1G: the data
# slab reserves a blank's full size (deploy/test/slab-fits.sh), and 1.5G was
# all it had left. A firmware image is tens of MB; a Dell DUP or a Mellanox
# bundle a few hundred at most. root/ is 0700, as root's home is.
wanted control-data && echo "== control data — the control container's /root and /maint =="
GOLDEN_KEY="blank ext4 1G with /root (0700) and /maint@$(recipe_at $LINENO)"
if wanted control-data && ! golden_unchanged control-data "$GOLDEN_KEY"; then
MNT=$(mkfs_golden control-data 1G)
mkdir -p "$MNT/root" "$MNT/maint"
chmod 700 "$MNT/root"
seal "$MNT"
golden_source control-data "blank ext4 1G with /root and /maint"
stamp_golden control-data "$GOLDEN_KEY"
report control-data
fi

# What the node is *declared* to be: /state/config/stormcos.toml.
#
# `stormcos-manifest` has defined this file since it was written — hostname,
# pool, labels, [boot], [network] — and no image ever carried a volume for it,
# so a node's name came from whatever DHCP said and its addressing from the
# kernel command line. Neither could be *stated*, and the hostname is the node
# CA's subject CN, so a node that took a different lease came back with an
# identity that no longer matched its certificate.
#
# **Empty, and that is deliberate.** The manifest is per node. Baking one into
# a golden every node clones would give a fleet one hostname, which is the
# failure this is meant to end rather than a shortcut to it. `config/` is made
# here so that whatever writes the manifest — the installer, cloud-init, an
# operator with an editor — has somewhere to put it on a volume that survives
# the image.
#
# Ships on every profile.
wanted stormcos-state && echo "== stormcos state — the node's own declaration =="
GOLDEN_KEY="blank ext4 64M with /config@$(recipe_at $LINENO)"
if wanted stormcos-state && ! golden_unchanged stormcos-state "$GOLDEN_KEY"; then
MNT=$(mkfs_golden stormcos-state 64M)
mkdir -p "$MNT/config"
seal "$MNT"
golden_source stormcos-state "blank ext4 64M with /config"
stamp_golden stormcos-state "$GOLDEN_KEY"
report stormcos-state
fi

if true; then   # every profile (the storage profile was retired, #77)
# fastetcd keeps a real datastore; the rest keep nothing but their logs.
#
# 2 GiB (#523, owner's A, 2026-11-20): the 1 GiB volume stopped the store at
# its reclaim mark with ~240 MiB in use (fastetcd#182, stormcentral#1169), under
# the 320 MiB #523's reboot proof needs, and a product ceiling for any cluster;
# 2 GiB is upstream etcd's default quota. Before: 1 GiB. Sizing is not "how big is the data" — a fastetcd volume has to hold
# the database *and*, transiently, a raft snapshot, which is a full copy of it,
# plus the raft log between snapshots. So the floor is roughly
# 2 x (live data + retained history) + log headroom. For a 100-node cluster
# the live data is order 100-200 MiB, which puts the working set near 500 MiB
# before any headroom at all; 512 MiB left nothing for the peaks and a smaller
# volume filled outright (fastetcd#14). The image is sparse, so an oversized
# blank costs nothing until it is written.
wanted fastetcd-data && echo "== fastetcd data =="
blank_golden fastetcd-data 2G
# fastetcd's periodic backups (#132), sized against their retention (#648):
# each backup is a full copy of the store, which can grow to its data volume
# (2G above, #523). The etcd pod keeps 2 (FASTETCD_BACKUP_RETAIN, etcd.yaml), and a
# new one is written before the oldest goes, so 3 copies at the peak: 6G (#523;
# 3G with the 1 GiB store, 2G before that with fastetcd's default of 4).
# Thin, so unused room costs nothing until written. A node that keeps its data
# half keeps its old 2G clone: 2 retained fit there up to a ~650 MiB store.
wanted fastetcd-backup && echo "== fastetcd backups =="
blank_golden fastetcd-backup 6G

for who in fastetcd rustkube-controller-manager rustkube-scheduler; do
    wanted "$who-logs" && echo "== $who logs =="
    blank_golden "$who-logs" 64M
done
# The two log volumes that have filled on forge1 (#1842, owner: "make it
# bigger"): stormcert's, with ~60 processes in one directory, and the kubelet's.
# 1 GiB, thin. The others stay at 64 MiB because compose counts a log blank at
# its full size in the 10 GiB system slab: 22 of 1 GiB would not fit the pve
# VMs' disk. Those grow to 1 GiB in place when they fill (`grow`, image.toml).
wanted_any rustkube-apiserver-logs rustkube-node-logs && echo "== stormcert/apiserver and kubelet logs =="
blank_golden rustkube-apiserver-logs 1G
blank_golden rustkube-node-logs 1G
fi

# The web services keep state as well as logs, and both on every profile — a
# storage node is precisely the machine whose drive history matters.
#
# One writer each. A single shared volume would be several containers writing
# one ext4 filesystem at once, which corrupts it: the rule that governs every
# other volume on this node.
for who in stormdrive stormstorage stormconsole cadvisor stormlb vmimages stormvm stormimds stormipmi stormrdp stormcluster stormupdate stormoptions minismbd sectionsystems; do
    var="$(echo "$who" | tr "[:lower:]" "[:upper:]")_BUILT"
    [ -n "${!var:-}" ] || continue
    wanted_any "$who-data" "$who-logs" && echo "== $who data and logs =="
    blank_golden "$who-data" 64M
    blank_golden "$who-logs" 64M
done
# ironprom's series (#1019): 512M, what the data slab has room for (16G, 559
# MiB left before it). 90 days of a node's series would be several GB, which
# needs a bigger slab or a volume of its own (asked separately); its retention
# is the registry's argv.
if [ -n "${IRONPROM_BUILT:-}" ]; then
    wanted_any ironprom-data ironprom-logs && echo "== ironprom data and logs =="
    blank_golden ironprom-data 512M
    blank_golden ironprom-logs 64M
fi

echo
echo "goldens in $GOLDENS:"
ls -la "$GOLDENS"

# Everything this build produced, with a digest each.
#
# Printed rather than merely written, because the question it answers — "is the
# artefact I am testing the one this source produces" — is asked while looking
# at a build log, not afterwards.
echo
echo "== build manifest ($(grep -c . "$MANIFEST") assets) =="
printf '   %-8s %-28s %-18s %12s  %s\n' KIND NAME DIGEST BYTES FROM
while IFS=$'\t' read -r kind name sum bytes prov; do
    [ -n "$kind" ] || continue
    printf '   %-8s %-28s %-18s %12s  %s\n' "$kind" "$name" "$sum" "$bytes" "$prov"
done < "$MANIFEST"
echo "   full manifest: $MANIFEST"

# Keep it. This is the copy that survives the next build.
#
# Named by the build it describes and never overwritten: a ledger entry that
# can be rewritten is not a record, and the entire point is to be able to ask
# later what a release actually contained rather than what its commits suggest
# it should have.
cp "$MANIFEST" "$LEDGER/$BUILD_ID.tsv"
printf '%s\t%s\t%s\t%s\t%s\n' "$BUILD_ID" "$BUILD_COMMIT" "$BUILD_STARTED" \
    "$(awk -F'\t' '$1 == "golden"' "$MANIFEST" | wc -l | tr -d ' ')" \
    "$(awk -F'\t' '$1 == "binary"' "$MANIFEST" | wc -l | tr -d ' ')" \
    >> "$LEDGER/index.tsv"
echo "   kept as:        $LEDGER/$BUILD_ID.tsv"
echo "   ledger holds:   $(grep -c . "$LEDGER/index.tsv" 2>/dev/null || echo 0) build(s)"

# The audit, last, so it sees everything the build produced.
#
# **Every build, not on request.** The two failures that made this necessary
# were both visible in output nobody read: a component at a stale commit
# printed in the preflight table, and a golden retained by a skip whose key
# did not cover how it was built. A check that has to be remembered is a check
# that will be skipped on the run that needed it.
echo
if ! audit_goldens; then
    echo
    echo "ERROR: the goldens do not match the manifest that describes them."
    echo "       An image assembled from these would ship something other than"
    echo "       what this build recorded, which is the failure the manifest exists"
    echo "       to prevent."
    exit 1
fi

# Every golden ONLY named is staged, or the build failed.
#
# A name this script does not build — a typo, or a golden the registry makes
# in forge — would otherwise be skipped by every section and come back as a
# clean run with nothing in it.
if [ -n "$STAGE_DIR" ]; then
    echo
    echo "== staged in $STAGE_DIR =="
    _missing=""
    for _g in $ONLY; do
        if [ -f "$GOLDEN_STATE/$_g.done" ] && [ -f "$STAGE_DIR/$_g.size" ]; then
            printf '   %-28s %6s %-5s %s\n' "$_g" "$(cat "$STAGE_DIR/$_g.size")" \
                "$(cat "$STAGE_DIR/$_g.kind")" "$(grep -P "^golden\t$_g\t" "$MANIFEST" | cut -f5 | head -1)"
        else
            _missing="$_missing $_g"
        fi
    done
    if [ -n "$_missing" ]; then
        echo "ERROR: named in ONLY and not staged:$_missing" >&2
        exit 1
    fi
fi
