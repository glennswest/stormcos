#!/bin/bash
# Build goldens the way stormcentral's builder does (stormcos#58), and check
# what comes out.
#
#   deploy/test/stage-build.sh                      # ONLY below, each at main
#   ONLY="stormpump" deploy/test/stage-build.sh
#   PIN="rustkube=eea726b sc=e269386" deploy/test/stage-build.sh
#   WORK=<dir> INPUTS=sc ONLY="fedora-base fedora" …   # sc/bin/sc placed in <dir>/out first (#823)
#   ONLY="modules gpu misc" KERNEL=7.2.8-200.fc44 deploy/test/stage-build.sh   # kernel goldens (#199)
#   ONLY=kernel-rpms KERNEL=<nvr> KRPMS_KEEP=<dir> …; STAGE_IN=<dir holding kernel-rpms/> ONLY=modules …   # (#578)
#   ONLY=stormpump STORMPUMP_KEEP=<dir> …; STAGE_IN=<dir holding stormpump-bin/> ONLY=stormpump …   # (#1667, stormpump-bin.sh)
#
# Every component is fetched at one commit into a scratch tree (never /root),
# built as the calling user, and written into goldens under $WORK/out; the
# whole of $WORK is deleted at the end, pass or fail.
#
# This script stands in for the platform (stormcentral#128, stormcos#184):
# build-goldens.sh asks for each golden with `@@NEED {name,size,kind}` on
# stderr and waits for it to be mounted at $STAGE_OUT/<name>. Here that is a
# directory bind-mounted onto itself, in a user and mount namespace of our own:
# root in it is the calling user and 1..65536 its subuid range, as on the
# platform, so no root is needed and nothing outside changes. A `clone` (fedora,
# from fedora-base) needs its source in $STAGE_IN/<from>, which only the
# platform has, so fedora is not in the default ONLY.
set -euo pipefail
if [ -z "${STAGE_BUILD_NS:-}" ]; then
    STAGE_BUILD_NS=1 exec unshare --map-root-user --map-auto --mount -- bash "$(readlink -f "$0")" "$@"
fi
cd "$(dirname "$0")/../.."
ONLY="${ONLY:-stormpump rustkube-apiserver rustkube-controller-manager rustkube-scheduler}"
# sno is what stormcentral stages. There is no bastion profile (#269: every
# SNO starts stormipmi) and no storage profile (#77).
PROFILE="${PROFILE:-sno}"
# Outside the checkout: stormcos is a Cargo workspace, and a single-package
# repo fetched inside it is taken for an unlisted member and refused.
WORK="${WORK:-$HOME/work/stage-build.$$}"
OUT="$WORK/out"
# Inside the namespace, so files owned by subuids go too; the goldens'
# mounts first, or their directories are busy.
cleanup() {
    local d
    for d in "$OUT"/*; do umount "$d" 2>/dev/null || umount -l "$d" 2>/dev/null || true; done
    rm -rf "$WORK"
}
trap cleanup EXIT
mkdir -p "$WORK/src"
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$HOME/target/stormcos-stage}"

# component  repo  env var
REPOS="stormpump stormpump STORMPUMP_SRC
stormd stormd STORMD_SRC
stormblock stormblock STORMBLOCK_SRC
registry stormblock-registry REGISTRY_SRC
stormdrive stormdrive STORMDRIVE_SRC
sc sc SC_SRC
rustkube rustkube RUSTKUBE_SRC
rustkube-node rustkube-node RUSTKUBE_NODE_SRC
stormcert stormcert STORMCERT_SRC
fastetcd fastetcd FASTETCD_SRC
flowsdn flowsdn FLOWSDN_SRC
irondirectory irondirectory IRONDIRECTORY_SRC
stormcoredns stormcoredns STORMCOREDNS_SRC"
while read -r name repo var; do
    rev=main
    for p in ${PIN:-}; do [ "${p%%=*}" = "$name" ] && rev="${p#*=}"; done
    d="$WORK/src/$repo"
    mkdir -p "$d"
    git -C "$d" init -q
    git -C "$d" fetch -q --depth 1 "https://github.com/glennswest/$repo.git" "$rev"
    git -C "$d" checkout -q FETCH_HEAD
    echo "   $name at $(git -C "$d" log --format=%h -1)"
    # A repo that does not commit its lockfile cannot be built --locked from a
    # fetch (stormpump, stormblock, sc and stormlb, as of 2026-09-24). The
    # test makes one so the rest of the path can be checked, and says so;
    # the builder itself does not, and fails.
    if [ ! -f "$d/Cargo.lock" ] && [ -z "${NO_LOCK_WORKAROUND:-}" ]; then
        ( cd "$d" && cargo generate-lockfile -q )
        echo "   WORKAROUND: $repo commits no Cargo.lock; generated one for this test only"
    fi
    export "$var=$d"
done <<< "$REPOS"

# The keys the fedora golden bakes in: a throwaway one here.
printf 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIStageBuildTestKeyNotARealOne0000000000 stage-test\n' > "$WORK/keys"  # allow-secret: a made-up test key, not a real one
STAGE="$WORK/stage"
mkdir -p "$OUT"
# The platform's half of `@@NEED`: every line of the build's stderr is passed
# on, and each golden asked for is made and mounted where the build waits.
platform() {
    local line name kind from d
    while IFS= read -r line; do
        printf '%s\n' "$line" >&2
        case "$line" in '@@NEED '*) ;; *) continue ;; esac
        read -r name kind from < <(python3 -c 'import json, sys
j = json.loads(sys.argv[1]); print(j["name"], j["kind"], j.get("from", "-"))' "${line#@@NEED }")
        d="$OUT/$name"
        mkdir -p "$d"
        if [ "$kind" = clone ]; then
            # The platform clones a sealed golden; here, one staged earlier in
            # this run (ONLY="fips-base irondirectory") stands in for it.
            if [ ! -d "$STAGE_IN/$from" ]; then
                echo "platform: $name is a clone of $from, and STAGE_IN has no $from" >&2
                continue
            fi
            cp -a "$STAGE_IN/$from/." "$d/"
        fi
        mount --bind "$d" "$d"
        echo "platform: $name ($kind) at $d" >&2
    done
}
# The platform's input goldens: those staged earlier in this run, unless the
# caller names a directory of them.
export STAGE_IN="${STAGE_IN:-$OUT}"
# A mounted stormpump-bin (#1667): the root is made with no stormpump source.
if [ -x "$STAGE_IN/stormpump-bin/sbin/init" ]; then export STORMPUMP_SRC="$WORK/no-stormpump-source"; fi
mkfifo "$WORK/stderr"
platform < "$WORK/stderr" &
PLATFORM=$!
ONLY="$ONLY" STAGE_DIR="$STAGE" STAGE_OUT="$OUT" SSH_PUBKEY_FILE="$WORK/keys" \
    KERNEL="${KERNEL:-keep}" EDITION="${EDITION:-cilium}" PROFILE="$PROFILE" GOLDEN_ARCH="${GOLDEN_ARCH:-}" deploy/build-goldens.sh 2> "$WORK/stderr"
wait "$PLATFORM"

fail() { echo "FAIL: $*"; exit 1; }
# A golden's tree, one line per path: mode, owner/group, ./path — the shape
# `tar -tv` gave when goldens were tars, less the size and date.
listing() { (cd "$OUT/$1" && find . -mindepth 1 -printf '%M %U/%G ./%P\n'); }
# A file in a golden.
golden_cat() { cat "$OUT/$1/${2#./}"; }
# build-goldens.sh's tree_digest, the content digest the platform records.
tree_digest() {
    ( cd "$1" && {
        find . -mindepth 1 -printf '%P\t%y\t%m\t%U\t%G\t%l\n' | LC_ALL=C sort
        find . -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum
      } ) | sha256sum | cut -d' ' -f1
}
echo "== checks =="
for g in $ONLY; do
    mountpoint -q "$OUT/$g" || fail "$g was never asked for"
    # A blank golden is empty by design: the platform makes its filesystem.
    [ "$(cat "$STAGE/$g.kind" 2>/dev/null)" = blank ] || [ -n "$(ls -A "$OUT/$g")" ] || fail "$g is empty"
    if [ -f "$STAGE/$g.size" ]; then
        size=$(cat "$STAGE/$g.size")
        grep -qE '^[0-9]+[KMG]$' <<< "$size" || fail "$g.size is '$size'"
        # The platform makes a filesystem of this size: the tree must fit it.
        used=$(du -sk "$OUT/$g" | cut -f1)
        [ "$((used * 1024))" -lt "$(numfmt --from=iec "$size")" ] || fail "$g: ${used}K does not fit $size"
    fi
    prov=$(awk -F'\t' -v g="$g" '$1=="golden" && $2==g {print $5}' "$STAGE/manifest.tsv")
    [ -n "$prov" ] || fail "no manifest row for $g"
    # Whose binary is in it, not only which bytes: a component and a commit.
    # The shape compose-release.py reads components from. fedora is an image
    # plus CLIs, and says so in its own form.
    # The kernel goldens say which kernel they hold (`kernel <uname -r>`, #199).
    # A Fedora package root (fedora-base, fips-base, #172) names its release.
    # The registry golden names its repo and the full commit (#1474).
    if [ "$g" = registry ] && ! grep -qE '^stormblock-registry@[0-9a-f]{40}:' <<< "$prov"; then
        fail "registry: provenance is not stormblock-registry@<40-hex commit>: '$prov' (#1474)"
    fi
    if [ "$g" != fedora ] && ! grep -qE '^[A-Za-z0-9_.-]+@[0-9a-f]{7,40}\b|^kernel [0-9]|^blank |^(fips-base )?fedora [0-9]+ ' <<< "$prov"; then
        fail "$g: provenance is not <component>@<commit>: '$prov'"
    fi
    sum=$(awk -F'\t' -v g="$g" '$1=="golden" && $2==g {print $3}' "$STAGE/manifest.tsv")
    want=$(tree_digest "$OUT/$g")
    # A blank's digest carries its size too (#1842).
    [ "$(cat "$STAGE/$g.kind" 2>/dev/null)" != blank ] \
        || want=$(printf '%s blank %s\n' "$want" "$(cat "$STAGE/$g.size")" | sha256sum | cut -d' ' -f1)
    [ "$sum" = "$want" ] || fail "$g: manifest digest is not the golden's content"
    echo "   $g: $(cat "$STAGE/$g.size" 2>/dev/null || echo clone) $(cat "$STAGE/$g.kind" 2>/dev/null)  $prov"
    # A stormdbase golden links exactly its stormd's applets, in /bin and
    # /usr/bin, and nothing else to stormd (#66): any other name starts a
    # second init. Asked of the golden's own stormd.
    if [ -x "$OUT/$g/stormd" ]; then
        want=$("$OUT/$g/stormd" --list-commands | sort)
        for d in bin usr/bin; do
            got=$(cd "$OUT/$g/$d" && find . -maxdepth 1 -type l -lname '*stormd' -printf '%P\n' | sort)
            [ "$got" = "$want" ] || fail "$g: /$d links to stormd differ from its applets: $(diff <(echo "$want") <(echo "$got") | grep '^[<>]' | tr '\n' ' ')"
        done
        [ ! -e "$OUT/$g/bin/ps" ] && [ ! -L "$OUT/$g/bin/ps" ] || fail "$g: /bin/ps exists (#66)"
        [ -d "$OUT/$g/.stormd" ] || fail "$g: no /.stormd mount point for the release's stormd (#822, phase 1)"
        echo "   $g: $(wc -l <<< "$want") applet links in /bin and /usr/bin, no ps"
    fi
done
# Nothing asked for but the named goldens, and nothing left in the stage.
# INPUTS names platform input goldens the caller placed in $WORK/out
# beforehand (a service golden fedora copies from, e.g. sc/bin/sc): inputs,
# not goldens this run made.
extra=$(cd "$OUT" && ls | grep -vxF -f <(tr ' ' '\n' <<< "$ONLY ${INPUTS:-}") || true)
[ -z "$extra" ] || fail "asked for goldens not in ONLY: $extra"
extra=$(cd "$STAGE" && ls | grep -vE '\.(size|kind)$|^manifest\.tsv$|^tmp$' || true)
[ -z "$extra" ] || fail "left in the stage: $extra"
# No ssh host key in any staged golden (#1485, #1739): a node's roots come
# from these (stormpump's, fedora's, each container's), and one baked in is
# every node's identity. build-goldens.sh's seal refuses them too.
# `|| true`: no match is the passing case, and ls exits 2 on it (pipefail).
_hk=$(cd "$OUT" && { ls -d */etc/ssh/ssh_host_* 2>/dev/null || true; } | tr '\n' ' ')
[ -z "$_hk" ] || fail "a golden carries ssh host keys: $_hk(#1739)"
echo "   ssh host keys: none in any of the $(ls -d "$OUT"/*/ | wc -l) staged golden(s) (#1739)"
case " $ONLY " in *" stormpump "*)
    grep -q <<< "$(listing stormpump)" ' ./sbin/init$' || fail "stormpump: no /sbin/init"
    # What the build is, on rows of their own (#272): the network type and the
    # form factor stormcluster reads to refuse a laptop (stormcluster#19).
    bm=$(golden_cat stormpump ./etc/stormcos/build-manifest.tsv)
    grep -qx "network	${EDITION:-cilium}" <<< "$bm" && grep -qx "edition	${EDITION:-cilium}" <<< "$bm" \
        || fail "stormpump: build-manifest.tsv has no network/edition row for ${EDITION:-cilium} (#272)"
    grep -qx "formfactor	${FORMFACTOR:-server}" <<< "$bm" \
        || fail "stormpump: build-manifest.tsv has no formfactor ${FORMFACTOR:-server} row (#272)"
    echo "   build-manifest: network ${EDITION:-cilium}, formfactor ${FORMFACTOR:-server}"
    # rd.stormblock.mount= mounts at /p, /d and /l; every manifest says
    # /pallets, /data and /logs (#236).
    for l in pallets:p data:d logs:l; do
        [ "$(readlink "$OUT/stormpump/${l%%:*}")" = "${l#*:}" ] && [ -d "$OUT/stormpump/${l#*:}" ] \
            || fail "stormpump: /${l%%:*} is not a link to ${l#*:} (#236)"
    done
    # The node status panel on tty8, a host task from its golden (#229).
    sp=$(golden_cat stormpump ./etc/stormpump/boot.d/50-stormpanel)
    grep -q '^  domain    task$' <<< "$sp" && grep -q '^  tty       tty8$' <<< "$sp" \
        && grep -q '^  argv      /pallets/stormpanel/bin/stormpanel$' <<< "$sp" && grep -q '^start   stormpanel runs-from=/p/stormpanel$' <<< "$sp" \
        || fail "stormpump: no stormpanel task on tty8 (#229)"
    # The control plane starts by role on every profile (#38, #282, stormpump#88):
    # stormcert's mints, then the four tasks placing the static pods (#559).
    for s in stormcert fastetcd rustkube-apiserver rustkube-controller-manager rustkube-scheduler; do
        golden_cat stormpump ./etc/stormpump/boot.d/30-kube | grep -qE "^start +$s +(runs-from=/p/$s +)?roles=sno,master$" \
            || fail "stormpump: $s does not start by role (#282)"
    done
    golden_cat stormpump ./etc/stormpump/boot.d/30-kube | grep -qE '^start +rustkube-node$' \
        || fail "stormpump: the kubelet does not start on every role (#282)"
    golden_cat stormpump ./etc/stormpump/boot.d/15-stormcert | grep -q '^volume  stormcertdata' \
        || fail "stormpump: no 15-stormcert unit"
    # install-config's applied files reach the login container and the
    # apiserver, read-only, through /state (#256).
    golden_cat stormpump ./etc/stormpump/boot.d/15-stormcert | grep -q '^volume  nodestate /state$' \
        || fail "stormpump: no nodestate volume (#256)"
    golden_cat stormpump ./etc/stormpump/boot.d/20-fedora | grep -q '^  mount     nodestate /state ro$' \
        || fail "stormpump: fedora does not mount /state read-only (#256)"
    # The control container (#968): the ssh landing has the hardware.
    _ctl=$(golden_cat stormpump ./etc/stormpump/boot.d/20-fedora | awk '/^spec    sshd$/{f=1} f&&/^start/{exit} f')
    for _want in '  share     pid' '  mount     ctldev /dev' '  mount     ctlmods /usr/lib/modules ro' \
                 '  mount     stormcertdata /data/stormcert ro' '  mount     splogs /var/log/stormpump ro' \
                 '  mount     ctldata /srv optional'; do
        grep -qxF -- "$_want" <<< "$_ctl" || fail "stormpump: the sshd unit lacks '$_want' (#968)"
    done
    golden_cat stormpump ./etc/stormpump/boot.d/20-fedora | grep -qx 'volume  ctlmods   /usr/lib/kernel/lib/modules' \
        || fail "stormpump: the control container's module tree is not the modules golden's (#968)"
    golden_cat stormpump ./etc/stormpump/boot.d/20-fedora | grep -qx 'volume  ctldata   /data/control' \
        || fail "stormpump: control-data is not the kept volume (#968)"
    # #995: the spec never binds over /root; sshd-unit does, and only for a
    # golden whose sshd reads keys from /etc/ssh.
    grep -qE '^  mount +[a-z]+ /root( |$)' <<< "$_ctl" && fail "stormpump: the sshd unit binds over /root, hiding an older golden's keys (#995)"
    grep -q '\[ ! -e /etc/ssh/stormcos_authorized_keys \]' "$OUT/stormpump/usr/libexec/stormcos/sshd-unit" \
        || fail "sshd-unit: binds the kept /root without checking the golden reads keys from /etc/ssh (#995)"
    golden_cat stormpump ./etc/stormblock/mounts | grep -qx '?control-data:/d/control' \
        || fail "stormpump: control-data is not an optional mount (#968)"
    [ -d "$OUT/stormpump/d/control" ] || fail "stormpump: no /d/control mount point on the ro root (#968)"
    # The release's one stormd (#1551, #822 phase 2): an optional mount at
    # /p/stormd, and every unit that runs /stormd binds it read-only and
    # optionally at /.stormd, so a release without the member still starts.
    _sm=$(golden_cat stormpump ./etc/stormblock/mounts)
    grep -qx '?stormd:/p/stormd' <<< "$_sm" || fail "stormpump: stormd is not an optional mount at /p/stormd (#1551)"
    [ -d "$OUT/stormpump/p/stormd" ] || fail "stormpump: no /p/stormd mount point on the ro root (#1551)"
    _units=$(cat "$OUT"/stormpump/etc/stormpump/boot.d/*)
    grep -qx 'volume  stormdbin /pallets/stormd' <<< "$_units" || fail "stormpump: no stormdbin volume at /pallets/stormd (#1551)"
    _sd=$(awk '/^spec    /{s=$2; b[s]=0} /^  mount     stormdbin \/\.stormd ro optional$/{b[s]=1}
        /^  argv +\/stormd( |$)/{n++; if (!b[s]) bad = bad " " s} END {print n+0 ":" bad}' <<< "$_units")
    [ "${_sd%%:*}" -ge 18 ] || fail "stormpump: only ${_sd%%:*} units run /stormd, expected at least 18 (#1551)"
    [ -z "${_sd#*:}" ] || fail "stormpump: units run /stormd without the shared stormd at /.stormd:${_sd#*:} (#1551)"
    echo "   stormd: optional /p/stormd; ${_sd%%:*} stormd units bind it ro at /.stormd (#1551)"
    grep -q 'mount -t devpts -o newinstance' "$OUT/stormpump/usr/libexec/stormcos/sshd-unit" \
        || fail "sshd-unit: no devpts of its own over the host's /dev: logins get no terminal (#968)"
    echo "   control container: sshd lands with /dev, the module tree, pid, tier-0 ro, kept /root and /maint"
    golden_cat stormpump ./etc/stormpump/boot.d/30-kube | grep -q '^  mount     apipallets /pallets ro rslave$' \
        || fail "stormpump: stormcert does not see /pallets, so the Cilium Secret writers never run (#327)"
    awk '/^spec    stormcert$/{f=1} f&&/^  argv/{exit} f' <<< "$(golden_cat stormpump ./etc/stormpump/boot.d/30-kube)" \
        | grep -qx '  mount     sbrun /run/stormblock ro' \
        || fail "stormpump: stormcert does not see /run/stormblock/forge, so forge-trust never seeds forge's CA (#572, #486)"
    echo "   stormcert: /run/stormblock read-only (forge's trust from the claim, #486)"
    awk '/^spec    stormcert$/{f=1} f&&/^  argv/{exit} f' <<< "$(golden_cat stormpump ./etc/stormpump/boot.d/30-kube)" \
        | grep -qx '  env       STORMCERT_MINT_GUARD=/run/stormblock/handover.json' \
        || fail "stormpump: stormcert has no STORMCERT_MINT_GUARD, so an empty tier-0 on a local boot mints a new CA (#1711)"
    echo "   stormcert: mints only on an install or a claimed boot (STORMCERT_MINT_GUARD, #1711)"
    # The CA escrow (#1726, stormcert#205): its own data-half volume, optional
    # in the mount list (a release from before it boots), bound by the
    # stormcert container alone, with the variables its agent and server read.
    _kube=$(golden_cat stormpump ./etc/stormpump/boot.d/30-kube)
    _scu=$(awk '/^spec    stormcert$/{f=1} f&&/^  argv/{exit} f' <<< "$_kube")
    golden_cat stormpump ./etc/stormblock/mounts | grep -qx '?stormcert-escrow:/d/stormcert-escrow' \
        || fail "stormpump: stormcert-escrow is not an optional mount at /d/stormcert-escrow (#1726)"
    golden_cat stormpump ./etc/stormpump/boot.d/15-stormcert | grep -qx 'volume  stormcertesc /data/stormcert-escrow' \
        || fail "stormpump: no stormcertesc volume in 15-stormcert (#1726)"
    for _want in '  mount     stormcertesc /data/stormcert-escrow optional' \
                 '  env       STORMCERT_ESCROW=/data/stormcert-escrow' \
                 '  env       STORMCERT_ESCROW_KEY=/system-data/stormcert/escrow.key' \
                 '  mount     stormcertsys /system-data optional'; do
        grep -qxF -- "$_want" <<< "$_scu" || fail "stormpump: the stormcert unit lacks '$_want' (#1726)"
    done
    # The key file is off both volumes: not under tier-0 and not in the escrow.
    case "$(sed -n 's/^  env       STORMCERT_ESCROW_KEY=//p' <<< "$_scu")" in
        /data/stormcert/*|/data/stormcert-escrow/*) fail "stormpump: the escrow key sits on tier-0 or the escrow (#1726)" ;;
    esac
    # Never erased (#1726 item 4): the erase word lays stormcert-data only
    # (stormblock#788), and nothing in the image that resets a volume may name
    # the escrow. stormpump's golden names it in exactly three places: the
    # mount list, 15-stormcert's volume line and 30-kube's stormcert unit.
    _escn=$(grep -rlaE 'stormcert-escrow|stormcertesc' "$OUT/stormpump" | sed "s|^$OUT/stormpump/||" | LC_ALL=C sort | tr '\n' ' ')
    [ "$_escn" = "etc/stormblock/mounts etc/stormpump/boot.d/15-stormcert etc/stormpump/boot.d/30-kube " ] \
        || fail "stormpump: the escrow is named outside the mount list and the stormcert unit: $_escn(#1726)"
    _bind=$(grep -hE '^  mount +stormcertesc ' "$OUT"/stormpump/etc/stormpump/boot.d/* | wc -l)
    [ "$_bind" = 1 ] || fail "stormpump: $_bind units bind the escrow; only stormcert may (#1726)"
    ! grep -hE 'stormcert-escrow|stormcertesc' "$OUT"/stormpump/etc/stormpump/boot.d/* | grep -vE '^ *#' \
        | grep -qiE 'erase|wipe|reset|rm |mkfs|format|discard|truncate' \
        || fail "stormpump: a boot.d line that names the escrow erases, wipes or formats (#1726)"
    echo "   stormcert: CA escrow at /data/stormcert-escrow (optional), key in system-data; named by nothing that resets (#1726)"
    # In-place updates (#803, stormupdate#38): the switch, the mount list, readers
    # that follow it, and what each rootless task runs from.
    _bd=$(for f in 10-registry 30-kube 40-services 50-stormpanel 60-stormraid 65-stormbootx-stick; do golden_cat stormpump ./etc/stormpump/boot.d/$f 2>/dev/null; done)
    for want in 'mount     sturel /etc/stormcos/release rshared' 'mount     stublk /etc/stormblock ro' 'mount     stup /p rshared' \
                'mount     stormcosrel /etc/stormcos/release ro rslave' 'mount     soptrel /etc/stormcos/release ro rslave' \
                'mount     stipmirel /etc/stormcos/release ro rslave' \
                'mount     hostpallets /pallets ro rslave' 'mount     hostroot /hostroot rslave' 'mount     apipallets /pallets ro rslave'; do
        grep -qxF "  $want" <<< "$_bd" || fail "stormpump: no '$want' (#803)"
    done
    _spec=$(golden_cat stormpump ./etc/stormpump/boot.d/30-kube)
    for p in fastetcd rustkube-apiserver rustkube-controller-manager rustkube-scheduler; do
        grep -qE "^start +$p +runs-from=/p/$p +roles=sno,master$" <<< "$_spec" || fail "stormpump: $p has no runs-from: a restart would not find it (#803)"
    done
    # Every /etc/stormcos/release bind but the switch itself follows it.
    ! grep -E '^  mount +[a-z]+ /etc/stormcos/release( |$)' <<< "$_bd" | grep -vE ' rshared$| rslave$' \
        || fail "stormpump: a unit binds the release and would keep reading N after a switch (#803)"
    echo "   in-place: release rshared, mount list ro, readers rslave, rootless tasks say runs-from (#803)"
    "$(dirname "$0")/propagation-sources.py" "$OUT/stormpump" || fail "a propagating mount's source is a link: that unit never starts (#814)"
    # The static pods (#559): each control-plane spec is a busybox task placing
    # its golden's manifest; stormcert runs the golden's stormcert-only config;
    # the kubelet reads the placed manifests and binds no manifest dir.
    kube=$(golden_cat stormpump ./etc/stormpump/boot.d/30-kube)
    for sp in fastetcd:fastetcd:etcd rustkube-apiserver:rustkube-apiserver:kube-apiserver \
              rustkube-controller-manager:rustkube-controller-manager:kube-controller-manager \
              rustkube-scheduler:rustkube-scheduler:kube-scheduler; do
        IFS=: read -r spn pal pod <<< "$sp"
        u=$(awk -v s="$spn" '$1 == "spec" && $2 == s {f=1; next} f && ($1 == "start" || $1 == "spec" || $1 == "volume") {exit} f' <<< "$kube")
        grep -qx '  domain    task' <<< "$u" && grep -qx "  argv      /usr/bin/busybox sh /usr/libexec/stormcos/static-pod $pal $pod" <<< "$u" \
            || fail "stormpump: $spn is not the task placing $pal's $pod static pod (#559)"
    done
    grep -qx '  argv      /stormd --config /etc/stormd/stormcert.toml' <<< "$kube" || fail "stormpump: stormcert does not run stormcert.toml (#559)"
    python3 -I deploy/test/stormd-units.py "$OUT/stormpump/etc/stormpump/boot.d" || fail "stormpump: a stormd unit can't see its [api] files (#371)"
    sh -n "$OUT/stormpump/usr/libexec/stormcos/static-pod" || fail "stormpump: static-pod does not parse (#559)"
    ! grep -q 'staticpods\|/etc/kubernetes/manifests' <<< "$kube" || fail "stormpump: the kubelet still binds a manifest dir (#559)"
    [ ! -e "$OUT/stormpump/etc/kubernetes/manifests" ] || fail "stormpump: /etc/kubernetes/manifests is still in the golden (#559)"
    echo "   static pods (#559): 4 tasks place etcd (fastetcd), kube-apiserver, kube-controller-manager, kube-scheduler; stormcert runs stormcert.toml"
    # The scripts PID 1 runs with `busybox sh` (#587: 12.28's static-pod
    # called a bare mkdir, "not found" on the node), run by the golden's own
    # busybox with a PATH of only what the golden carries in its bin dirs. A
    # link is followed inside the golden, never into this host. The tests
    # fail on any "not found"; the scripts tested are the golden's copies.
    GBB="$OUT/stormpump/usr/bin/busybox"
    [ -x "$GBB" ] || fail "stormpump: no /usr/bin/busybox in the golden"
    RP=$(mktemp -d "${TMPDIR:-/tmp}/gpath.XXXXXX")
    for d in usr/bin bin usr/sbin sbin; do
        [ -d "$OUT/stormpump/$d" ] && [ ! -L "$OUT/stormpump/$d" ] || continue
        for f in "$OUT/stormpump/$d"/*; do
            [ -e "$f" ] || [ -L "$f" ] || continue
            t=$f
            if [ -L "$f" ]; then
                l=$(readlink "$f")
                case "$l" in /*) t="$OUT/stormpump$l" ;; *) t="$(dirname "$f")/$l" ;; esac
            fi
            [ -e "$t" ] && [ ! -e "$RP/$(basename "$f")" ] && ln -s "$t" "$RP/$(basename "$f")"
        done
    done
    echo "   PID 1's PATH (#587): $(ls "$RP" | wc -l) program(s): $(ls "$RP" | head -12 | tr '\n' ' ')"
    for sc in static-pod:static-pod.sh boot-ok:boot-ok.sh kernel-optional:kernel-optional.sh; do
        cmp -s "$OUT/stormpump/usr/libexec/stormcos/${sc%%:*}" "deploy/node/${sc#*:}" \
            || fail "stormpump: usr/libexec/stormcos/${sc%%:*} is not deploy/node/${sc#*:}"
    done
    BB="$GBB" SCRIPT_PATH="$RP" deploy/test/static-pod-placer.sh || fail "static-pod under the golden's own busybox and PATH (#587)"
    python3 -I deploy/test/leader-replicas.py "$OUT/stormpump/usr/share/stormcos/kubernetes/manifests.d" || fail "stormpump: a leader-electing Deployment (#1687)"
    # The certificate plane's config in this root (#1665), bound over the
    # apiserver image's /etc/stormd by the stormcert unit.
    [ -f "$OUT/stormpump/usr/share/stormcos/stormcert/stormcert.toml" ] || fail "stormpump: no certificate plane in the root (#1665)"
    grep -qx '  mount     stormcertcfg /etc/stormd ro' <<< "$_scu" || fail "stormpump: the stormcert unit does not run the root's config (#1665)"
    if [ -d "$OUT/rustkube-apiserver" ]; then
        bash deploy/test/cert-plane.sh "$OUT" || fail "the certificate plane or the static pods for the root (#1665)"
    fi
    # Every project that map names is a Namespace this release ships (cni-dhcp's
    # was not, #913): run here, so a new service cannot miss it.
    bash deploy/test/projects.sh || fail "stormpump: a service with no project (#1020)"
    # The kubelet's mirror-namespace map (#1020), this root's (#1666), and the
    # unit binds it, read-only, where the kubelet reads it.
    python3 -I - "$OUT/stormpump" << 'PY' || fail "stormpump: the kubelet's mirror-namespace map (#1666)"
import json, os, re, subprocess, sys
root = sys.argv[1]
d = root + "/usr/share/stormcos/kubelet"
assert os.listdir(d) == ["mirror-namespaces.json"], os.listdir(d)
f = d + "/mirror-namespaces.json"
assert os.stat(f).st_mode & 0o777 == 0o644 and os.stat(d).st_mode & 0o555 == 0o555, "not readable by all"
m = json.load(open(f))
assert m == json.loads(subprocess.check_output([sys.executable, "-I", "deploy/node/projects.py", "map"])), "not projects.toml's map"
assert m["stormblock"] == "storm-block" and m["rustkube-apiserver"] == "kube-system" and len(m) > 20, m
text = open(root + "/etc/stormpump/boot.d/30-kube").read()
assert re.search(r"(?m)^volume +kubeletcfg +/usr/share/stormcos/kubelet$", text), "no kubeletcfg volume"
unit = re.search(r"(?ms)^spec +rustkube-node\n(.*?)^  argv ", text).group(1)
at = [l.split()[1:] for l in unit.splitlines() if l.split()[:1] == ["mount"] and l.split()[2] == "/etc/kubernetes"]
assert at == [["kubeletcfg", "/etc/kubernetes", "ro"]], at
# Every service this root runs has its project: a new spec cannot be left out.
specs = set()
for n in os.listdir(root + "/etc/stormpump/boot.d"):
    specs |= set(re.findall(r"(?m)^spec +(\S+)", open(f"{root}/etc/stormpump/boot.d/{n}").read()))
assert specs <= set(m), f"no project for {sorted(specs - set(m))}"
print(f"   stormpump: the kubelet's mirror-namespace map ({len(m)} services, all {len(specs)} this root runs), read-only at /etc/kubernetes (#1666)")
PY
    # The cluster manifests in this root (#1665): every manifest, or a link
    # into the root's own network/ for the pod networks (a directory, which
    # the applier never reads as a manifest).
    RM="$OUT/stormpump/usr/share/stormcos/kubernetes/manifests.d"
    [ -f "$RM/08-projects.yaml" ] || fail "stormpump: no cluster manifests in the root (#1665)"
    for m in deploy/manifests/*.yaml; do
        b=$(basename "$m")
        case "$b" in
            *-cilium-*.yaml|75-hubble-relay.yaml)
                [ "$(readlink "$RM/$b")" = "/pallets/cilium/usr/../../../etc/kubernetes/manifests.d/network/cilium/$b" ] \
                    || fail "stormpump: $b is not linked through /pallets/cilium into the root's network/ (#1665)"
                cmp -s "$m" "$RM/network/cilium/$b" || fail "stormpump: network/cilium/$b is not deploy/manifests' (#1665)" ;;
            *)  cmp -s "$m" "$RM/$b" || fail "stormpump: $b in the root is not deploy/manifests' (#1665)" ;;
        esac
    done
    [ "$(readlink "$RM/60-flowsdn.yaml")" = /pallets/flowsdn/manifests/flowsdn.yaml ] || fail "stormpump: no 60-flowsdn link (#1665)"
    [ "$(readlink "$RM/05-bootstrap-tokens.yaml")" = /state/config/bootstrap-tokens.yaml ] \
        || fail "stormpump: 05-bootstrap-tokens.yaml does not link PID 1's bootstrap-token Secrets (#1555, stormpump#320)"
    echo "   stormpump: 05-bootstrap-tokens.yaml -> /state/config/bootstrap-tokens.yaml (#1555)"
    echo "   stormpump: the cluster manifests in its root, the pod networks' behind /pallets links into network/ (#1665)"
    # fastetcd's static pod in this root (#1659, option A): made from the
    # fastetcd golden at $STAGE_IN/fastetcd when the platform mounts it, and
    # not made without it (the fastetcd golden's own copy is used then).
    if [ -f "${STAGE_IN:-}/fastetcd/etc/stormd/config.toml" ]; then
        [ -s "$OUT/stormpump/etc/kubernetes/static/etcd.json" ] || fail "stormpump: no etc/kubernetes/static/etcd.json from \$STAGE_IN/fastetcd (#1659)"
        grep -qx 'FASTETCD_DATA_DIR=.*' "$OUT/stormpump/etc/kubernetes/static/etcd.env" 2>/dev/null \
            || fail "stormpump: no etc/kubernetes/static/etcd.env with its defaults from \$STAGE_IN/fastetcd (#1659)"
        python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); c=p["spec"]["containers"][0]; assert p["metadata"]["name"]=="etcd" and c["command"]==["/usr/bin/fastetcd"], c' \
            "$OUT/stormpump/etc/kubernetes/static/etcd.json" || fail "stormpump: etcd.json is not fastetcd's pod (#1659)"
        echo "   stormpump: etcd.json and etcd.env generated into the root from \$STAGE_IN/fastetcd (#1659)"
    else
        [ ! -e "$OUT/stormpump/etc/kubernetes/static/etcd.json" ] || fail "stormpump: an etcd.json in the root with no \$STAGE_IN/fastetcd (#1659)"
        echo "   stormpump: no \$STAGE_IN/fastetcd, so no etcd.json in the root; the fastetcd golden's copy is used (#1659)"
    fi
    # And over TLS with the golden's own stormpump --request (#1546): those cases must run here.
    bo=$(BB="$GBB" SCRIPT_PATH="$RP" REQUEST_BIN="$OUT/stormpump/sbin/init" deploy/test/boot-ok.sh 2>&1) || { echo "$bo"; fail "boot-ok under the golden's own busybox and PATH (#587)"; }
    echo "$bo"
    grep -q 'over TLS: marked with the node CA' <<< "$bo" || fail "stormpump: boot-ok's TLS cases did not run: the golden's sbin/init has no --request (stormpump#318, #1546)"
    BB="$GBB" SCRIPT_PATH="$RP" deploy/test/kernel-optional.sh || fail "kernel-optional under the golden's own busybox and PATH (#571)"
    golden_cat stormpump ./etc/stormpump/boot.d/66-kernel-optional | grep -q '^start   kernel-optional$' || fail "stormpump: no 66-kernel-optional unit (#571)"
    # SCTP loads on first use (#1512, the master's B): nothing blacklists it.
    ! golden_cat stormpump ./etc/modprobe.d/stormcos.conf | grep -Eq '^(blacklist sctp|install sctp )' || fail "stormpump: sctp is blacklisted, so an SCTP socket cannot load it (#1512)"
    echo "   stormpump: sctp not blacklisted, so an SCTP socket loads it (#1512)"
    # install-config's pull secret reaches the registry, and nothing else of
    # /state/config does (#256): its own directory, read-only, and the env.
    allu=$(cat "$OUT"/stormpump/etc/stormpump/boot.d/*)
    ru=$(awk '$1 == "spec" && $2 == "registry" {f=1; next} f && ($1 == "start" || $1 == "spec") {exit} f' <<< "$allu")
    grep -qx 'volume  regauth /state/config/registry' <<< "$allu" \
        && grep -qx '  mount     regauth /etc/registry ro' <<< "$ru" \
        && grep -qx '  env       SBREGISTRY_UPSTREAM_AUTH_FILE=/etc/registry/pull-secret.json' <<< "$ru" \
        || fail "registry: install-config's pull secret is not bound read-only from /state/config/registry (#256)"
    ! grep -qE '^  mount     nodestate' <<< "$ru" || fail "registry: binds all of /state, the apiserver's admin token with it (#256)"
    # The forge peer (#271): sbregistry reads install-config's forge.url at
    # /etc/registry/forge-url (the regauth bind above), else the booted-from
    # forge at /run/stormblock/forge/url; nothing may override or turn it off.
    grep -qx '  mount     sbrun /run/stormblock ro' <<< "$ru" \
        || fail "registry: /run/stormblock not bound, so no booted-from forge peer (#271)"
    ! grep -qE 'SBREGISTRY_(FORGE|FORGE_URL_FILE|FORGE_TRUST_DIR|REPLICATION_FILE)=' <<< "$ru" \
        || fail "registry: sets a forge/replication variable, overriding the forge peer's sources (#271)"
    echo "   registry: forge peer from /etc/registry/forge-url, else /run/stormblock/forge/url (#271)"
    # The node keeps its boot stick current (#589): the task, the script as the
    # golden carries it, run the same way, and the modules a stick needs.
    cmp -s "$OUT/stormpump/usr/libexec/stormcos/stormbootx-stick" deploy/node/stormbootx-stick.sh \
        || fail "stormpump: usr/libexec/stormcos/stormbootx-stick is not deploy/node/stormbootx-stick.sh (#589)"
    su=$(golden_cat stormpump ./etc/stormpump/boot.d/65-stormbootx-stick)
    for want in "spec    stormbootx-stick" "  domain    task" "  argv      /usr/bin/busybox sh /usr/libexec/stormcos/stormbootx-stick" "start   stormbootx-stick runs-from=/p/stormbootx-stick"; do
        grep -qxF "$want" <<< "$su" || fail "stormpump: 65-stormbootx-stick lacks '$want' (#589)"
    done
    for m in usb_storage uas vfat nls_cp437; do
        golden_cat stormpump ./etc/modules-load.d/stormcos.conf | grep -qx "$m" || fail "stormpump: $m not loaded at boot (#589)"
    done
    # What Cilium and flowsdn ask the kernel for, by name at every boot (#828).
    for m in veth vxlan cls_bpf sch_ingress nf_tables nft_compat nft_chain_nat nft_masq nf_conntrack nf_nat \
             ip_tables iptable_nat iptable_filter iptable_mangle iptable_raw \
             xt_socket xt_TPROXY xt_CT xt_mark xt_nat xt_comment xt_conntrack xt_MASQUERADE; do
        golden_cat stormpump ./etc/modules-load.d/stormcos.conf | grep -qx "$m" || fail "stormpump: $m not loaded at boot (#828)"
    done
    BB="$GBB" SCRIPT_PATH="$RP" deploy/test/stormbootx-stick.sh || fail "stormbootx-stick under the golden's own busybox and PATH (#589)"
    # :5100 over TLS with auth on (#355): the auth file's task, as the golden
    # carries it, under its own busybox; the registry's pair, client CA and
    # https probe.
    cmp -s "$OUT/stormpump/usr/libexec/stormcos/registry-auth" deploy/node/registry-auth.sh \
        || fail "stormpump: usr/libexec/stormcos/registry-auth is not deploy/node/registry-auth.sh (#355)"
    ra=$(golden_cat stormpump ./etc/stormpump/boot.d/05-registry-auth)
    for want in "spec    registry-auth" "  domain    task" "  argv      /usr/bin/busybox sh /usr/libexec/stormcos/registry-auth" "start   registry-auth"; do
        grep -qxF "$want" <<< "$ra" || fail "stormpump: 05-registry-auth lacks '$want' (#355)"
    done
    BB="$GBB" SCRIPT_PATH="$RP" deploy/test/registry-auth.sh || fail "registry-auth under the golden's own busybox and PATH (#355)"
    # The other network's objects off a node whose flavour changed (#1652).
    cmp -s "$OUT/stormpump/usr/libexec/stormcos/flavour-cleanup" deploy/node/flavour-cleanup.sh \
        || fail "stormpump: usr/libexec/stormcos/flavour-cleanup is not deploy/node/flavour-cleanup.sh (#1652)"
    cmp -s "$OUT/stormpump/usr/libexec/stormcos/flavour-cleanup.cilium" <(python3 deploy/node/flavour-cleanup-list.py deploy/manifests) \
        || fail "stormpump: flavour-cleanup.cilium is not the Cilium manifests' paths (#1652)"
    grep -q '^/apis/apps/v1/namespaces/kube-system/daemonsets/cilium$' "$OUT/stormpump/usr/libexec/stormcos/flavour-cleanup.cilium" \
        || fail "stormpump: flavour-cleanup.cilium has no Cilium DaemonSet (#1652)"
    fc=$(golden_cat stormpump ./etc/stormpump/boot.d/45-flavour-cleanup)
    for want in "volume  flccil  /pallets/cilium" "volume  flcfsd  /pallets/flowsdn" \
                "spec    flavour-cleanup" "  domain    container" "  root      fed" "  mount     sclibexec /mnt ro" \
                "  mount     stormcertdata /data/stormcert ro" "  mount     flccil /media ro optional" \
                "  mount     flcfsd /srv ro optional" "  argv      /bin/bash /mnt/flavour-cleanup" \
                "start   flavour-cleanup after=rustkube-apiserver roles=sno,master" \
                "spec    stale-nodes" "  share     uts" "  argv      /bin/bash /mnt/flavour-cleanup nodes" \
                "start   stale-nodes after=rustkube-apiserver roles=sno"; do
        grep -qxF "$want" <<< "$fc" || fail "stormpump: 45-flavour-cleanup lacks '$want' (#1652)"
    done
    # A task gets none of its mount lines (#1662: 14.08's /mnt was empty).
    grep -qxF "  domain    task" <<< "$fc" && fail "stormpump: 45-flavour-cleanup has a task; its /mnt would be empty (#1662)"
    echo "   flavour-cleanup (#1652, #1662): containers on the fedora root after the apiserver, masters only; script as shipped"
    for want in "  env       SBREGISTRY_TLS_CERT=/etc/stormcert/registry.crt" "  env       SBREGISTRY_TLS_KEY=/etc/stormcert/registry.key" \
                "  env       SBREGISTRY_TLS_CLIENT_CA=/etc/stormcert/ca.crt" \
                "  env       SBREGISTRY_REQUESTHEADER_ALLOWED_NAMES=front-proxy-client" \
                "  env       SBREGISTRY_PUBLISH_SERVICE=storm-registry/registry" \
                "  api       catalog https://127.0.0.1:5100/v2/_catalog?n=1 200 10 token=/run/stormblock/engine/api_token ca=/data/stormcert/ca.crt"; do
        grep -qxF "$want" <<< "$ru" || fail "registry: unit lacks '$want' (#355)"
    done
    ! grep -q 'http://127.0.0.1:5100' <<< "$allu" || fail "a boot.d unit still reaches :5100 in plain (#355)"
    _bg="$(cd "$(dirname "$0")/.." && pwd)/build-goldens.sh"
    grep -q '^echo "@@SHIPS_WITH stormpump .*registry@>=golden-registry-8ba6d9542049' "$_bg" \
        || fail "stormpump does not ship with a registry that serves TLS before its pair exists (#355, stormblock-registry#253)"
    grep -q '^    echo "@@SHIPS_WITH rustkube-node registry@>=golden-registry-8ba6d9542049"' "$_bg" \
        || fail "rustkube-node does not ship with a TLS registry, and its kubelet dials https (#355)"
    echo "   registry (#355): :5100 over TLS with the stormcert pair, node-CA client certificates, https probe; auth file made once (05-registry-auth)"
    rm -rf "$RP"
    # Carried, not started and not mounted (#140, #390, #826, #820): in carried, not
    # in mounts, and nothing in boot.d. No mount point on the root either.
    for n in nextnfs nfsop rocketsmbd smbop stormgit stormblock-csi stormblock-operator csi-provisioner csi-attacher csi-resizer csi-node-driver-registrar csi-snapshotter rtbench network-operator; do
        golden_cat stormpump ./etc/stormblock/carried | grep -qx "$n:/p/$n" \
            || fail "stormpump: /etc/stormblock/carried lacks $n:/p/$n (#826)"
        ! golden_cat stormpump ./etc/stormblock/mounts | grep -qE "^[?]?$n:" \
            || fail "stormpump: $n is in mounts, so /init attaches it at every boot (#826)"
        [ ! -e "$OUT/stormpump/p/$n" ] || fail "stormpump: /p/$n exists though nothing mounts there (#826)"
        ! grep -qE "^(spec|start) +$n( |\$)" "$OUT"/stormpump/etc/stormpump/boot.d/* \
            || fail "stormpump: boot.d starts $n, which only stormoptions may (#140, #128)"
    done
    # Left out until irondirectory#90 is fixed (#1724): no member, no carried line.
    for n in irondirectory dirop; do
        ! golden_cat stormpump ./etc/stormblock/carried | grep -q "^$n:" \
            || fail "stormpump: /etc/stormblock/carried still lists $n, left out of releases (#1724)"
    done
    python3 -c 'import sys, tomllib; s = tomllib.load(open(sys.argv[1], "rb")); n = {m["name"] for p in s["pallet"] for m in p["members"]} | {g["name"] for g in s["slab"]["golden"]} | {c.split(":")[0] for c in s["mounts"].get("carried", [])}; sys.exit(bool({"irondirectory", "dirop"} & n))' "$(cd "$(dirname "$0")/.." && pwd)/image.toml" \
        || fail "image.toml still has an irondirectory or dirop member (#1724)"
    golden_cat stormpump ./etc/stormblock/mounts | grep -qx "snapshot-controller:/p/snapshot-controller" \
        || fail "stormpump: /etc/stormblock/mounts lacks snapshot-controller:/p/snapshot-controller (#357)"
    echo "   14 optional images carried (rtbench #1477, network-operator #1475; irondirectory and dirop left out, #1724), not mounted, no boot.d spec or start (#826, #820)"
    # The mount list in the root volume (#259): per edition, what /init would
    # mount from the file (required entries, and optional ones the edition
    # has) is exactly image.toml's [mounts] for that edition (#259 phase 2).
    MOUNTS="$(golden_cat stormpump ./etc/stormblock/mounts)" python3 - "$(cd "$(dirname "$0")/../.." && pwd)" << 'PY' || fail "stormpump: /etc/stormblock/mounts does not match image.toml [mounts] per edition, or the line carries a list (#259)"
import importlib.util, os, re, sys, tomllib
root = sys.argv[1]
s = importlib.util.spec_from_file_location("cr", f"{root}/deploy/compose-release.py")
cr = importlib.util.module_from_spec(s); s.loader.exec_module(cr)
spec = tomllib.load(open(f"{root}/deploy/image.toml", "rb"))
raw = re.search(r'text = "(console[^"]*)"', open(f"{root}/deploy/image.toml").read()).group(1)
entries = [l for l in os.environ["MOUNTS"].splitlines() if l and not l.startswith("#")]
goldens = [g for s in ("slab", "data_slab") for g in spec.get(s, {}).get("golden", [])]
for ed in ("cilium", "flowsdn"):
    have = {g["name"] for g in goldens if g.get("edition", ed) == ed}
    # Phase 2: the line has no list, so the file is the only one /init reads.
    assert "rd.stormblock.mount=" not in cr.cmdline_for(raw, spec, ed), (ed, "the line carries a list")
    known = {g["name"] for g in goldens}
    want = [p for p in spec["mounts"]["list"] if p.split(":")[0] not in known or p.split(":")[0] in have]
    if not any(p.startswith("release:") for p in want):
        want.append("release:/etc/stormcos/release")
    got = [e.lstrip("?") for e in entries if not e.startswith("?") or e[1:].split(":")[0] in have]
    assert got == want, (ed, sorted(set(got) ^ set(want)))
    print(f"   {ed}: /etc/stormblock/mounts gives {len(want)} mounts, the line none")
PY
    # The root (#470): mounted ro, so every mount point the initramfs mounts
    # over is in the golden, optional ones too (/init cannot make one on a ro
    # root); the network agents' host directories are volumes of their own
    # (cni-netd, flowsdn-state), and deploy/test/root-writes.sh finds any other
    # writer. The two files the boot writes about the machine are links into
    # /run.
    grep -q ' ro"' <(grep 'role = "cmdline"' "$(cd "$(dirname "$0")/../.." && pwd)/deploy/image.toml") \
        || fail "image.toml: the command line does not mount the root ro (#470)"
    nmp=0; nopt=0
    while read -r line; do
        mp=${line#*:}
        [ -d "$OUT/stormpump$mp" ] && [ ! -L "$OUT/stormpump$mp" ] || fail "stormpump: no mount point $mp in the golden (#470)"
        nmp=$((nmp + 1)); case "$line" in \?*) nopt=$((nopt + 1)) ;; esac
    done < <(golden_cat stormpump ./etc/stormblock/mounts | grep -v '^#')
    for mp in /etc/cni/net.d /var/lib/flowsdn; do
        golden_cat stormpump ./etc/stormblock/mounts | grep -q ":$mp\$" || fail "stormpump: $mp is not a volume of its own (#470)"
    done
    deploy_root=$(cd "$(dirname "$0")/../.." && pwd)
    "$deploy_root/deploy/test/root-writes.sh" "$OUT/stormpump/etc/stormpump/boot.d" ${FLOWSDN_SRC:+"$FLOWSDN_SRC/deploy/stormcos/manifests"} \
        || fail "something writes the read-only root (#470)"
    [ "$(readlink "$OUT/stormpump/etc/resolv.conf")" = /run/resolv.conf ] || fail "stormpump: /etc/resolv.conf is not a link to /run/resolv.conf (#470)"
    [ "$(readlink "$OUT/stormpump/etc/hostname")" = /run/hostname ] || fail "stormpump: /etc/hostname is not a link to /run/hostname (#470)"
    echo "   root: cmdline ro, $nmp mount points made ($nopt optional), CNI config + flowsdn state on volumes, resolv.conf + hostname -> /run (pair: initramfs >= stormblock 9765d1e)"
    # Paired with an initramfs from before stormblock#380, /init still copies
    # its resolver to /sysroot/etc/resolv.conf: the link's absolute target is
    # then the initramfs's own /run, which becomes the root's. That holds only
    # if busybox's cp writes through a dangling link; the initramfs's busybox is
    # Fedora's, as is this golden's, so ask this one.
    bbt=$(mktemp -d "${TMPDIR:-$OUT}/bb470.XXXXXX"); mkdir -p "$bbt/run" "$bbt/etc"
    echo 'nameserver 192.0.2.53' > "$bbt/src"; ln -s "$bbt/run/resolv.conf" "$bbt/etc/resolv.conf"
    bb=$(command -v busybox || echo "$OUT/stormpump/usr/bin/busybox")
    "$bb" cp "$bbt/src" "$bbt/etc/resolv.conf" 2>/dev/null && grep -q 192.0.2.53 "$bbt/run/resolv.conf" \
        && echo "   busybox cp writes through the dangling link: safe with an initramfs before stormblock#380" \
        || echo "   NOTE: busybox cp does not write through the link: pair this stormpump with stormblock#380's initramfs (#470)"
    rm -rf "$bbt"
    # fastetcd's backups (#132) are in its static pod now (#559): checked on
    # the fastetcd golden's generated manifest.
    # The engine's destructive-verb gate is audit, not enforce, until the
    # node's storage services hold an admin identity (#250, #296).
    golden_cat stormpump ./etc/stormpump/boot.d/00-stormblock | grep -q '^  env       STORMBLOCK_ADMIN_GATE=audit$' \
        || fail "stormpump: the stormblock unit enforces the admin gate before its callers can pass it (#296)"
    # boot-ok (#130): the unit, and the script it runs, in PID 1's root.
    golden_cat stormpump ./etc/stormpump/boot.d/90-boot-ok | grep -q '^start   boot-ok$' \
        || fail "stormpump: no 90-boot-ok unit"
    grep -q <<< "$(listing stormpump)" '^-rwxr-xr-x .* ./usr/libexec/stormcos/boot-ok$' \
        || fail "stormpump: /usr/libexec/stormcos/boot-ok missing or not executable"
    # stormcluster on every node (#47, #210): the unit, its read-only tier-0 and
    # release mounts, and a start line outside the sno-only block.
    svc40=$(golden_cat stormpump ./etc/stormpump/boot.d/40-services)
    case " ${ABSENT-} " in
    *" stormcluster "*)
        ! grep -qE '^start   stormcluster( |$)' <<< "$svc40" || fail "stormcluster: started though ABSENT names it (#217)" ;;
    *)
        sc=$(awk '/^spec    stormcluster/{f=1} f&&/^  argv/{exit} f' <<< "$svc40")
        # The lifecycle's node side (#38, #282): tier-0 and /state writable,
        # stormcert-agent in reach.
        grep -q '^  mount     stormcertdata /data/stormcert$' <<< "$sc" || fail "stormcluster: /data/stormcert is not read-write (#282)"
        grep -q '^  mount     nodestate /state$' <<< "$sc" || fail "stormcluster: /state is not read-write (#282)"
        grep -q '^  mount     sbrun /run/stormblock ro$' <<< "$sc" || fail "stormcluster: no engine token (#283)"
        grep -q '^  mount     stcreq /run/stormpump/requests$' <<< "$sc" \
            || fail "stormcluster: no PID 1 request dir, so a release cannot reboot into its ticket (#659)"
        grep -q '^  mount     kapi /opt/rustkube-apiserver ro$' <<< "$sc" || fail "stormcluster: no stormcert-agent in reach (#282)"
        grep -q '^  mount     stormcosrel /etc/stormcos/release ro rslave$' <<< "$sc" || fail "stormcluster: no release manifest (#210)"
        grep -q '^  profile   host$' <<< "$sc" || fail "stormcluster: not on the host network (#210)"
        grep -qE '^start   stormcluster( |$)' <<< "$svc40" || fail "stormcluster: not started (#210)" ;;
    esac
    # The clock (#213): the unit runs the script, and the build filled in its floor.
    golden_cat stormpump ./etc/stormpump/boot.d/00-timesync | grep -q '^  argv      /usr/bin/busybox sh /usr/libexec/stormcos/timesync$' \
        || fail "stormpump: 00-timesync does not run the timesync script (#213)"
    grep -qE '^FLOOR="\$\{TIMESYNC_FLOOR:-[0-9]{10}\}"$' "$OUT/stormpump/usr/libexec/stormcos/timesync" \
        || fail "stormpump: timesync's build-date floor was not filled in (#213)"
    # The ConnectX-3 Ethernet driver is asked for by name (#211): no modalias loads it.
    golden_cat stormpump ./etc/modprobe.d/stormcos.conf | grep -qx 'softdep mlx4_core post: mlx4_en mlx4_ib ib_uverbs rdma_ucm' \
        || fail "stormpump: no mlx4_core -> mlx4_en + RoCE verbs softdep (#280, #914)"
    # DIX on the tri-mode HBA (#1016): host-generated T10 CRC tags.
    golden_cat stormpump ./etc/modprobe.d/stormcos.conf | grep -qx 'options mpi3mr prot_mask=0x77 prot_guard_mask=1' \
        || fail "stormpump: mpi3mr is not set for DIX with the CRC guard (#1016)"
    golden_cat stormpump ./etc/modules-load.d/stormcos.conf | grep -qx 'mlx4_en' \
        || fail "stormpump: mlx4_en not in modules-load.d (#211)"
    for m in nvme-fabrics nvme-tcp; do
        golden_cat stormpump ./etc/modules-load.d/stormcos.conf | grep -qx "$m" || fail "stormpump: $m not in modules-load.d (#538)"
    done
    # The port FEC setting (#958): 25G -> RS, parsed as stormpump will read it.
    golden_cat stormpump ./etc/stormcos/port-fec.toml > "${TMPDIR:-/tmp}/port-fec.toml" \
        || fail "stormpump: no /etc/stormcos/port-fec.toml (#958)"
    python3 -c 'import sys,tomllib; t=tomllib.load(open(sys.argv[1],"rb")); assert t["fec_by_speed"]=={"25000":"rs"}, t; assert t.get("port",{})=={}, t' "${TMPDIR:-/tmp}/port-fec.toml" \
        || fail "stormpump: port-fec.toml is not fec_by_speed = { 25000 = \"rs\" } with no port keys (#958)"
    echo "   stormpump: port-fec.toml: 25000 -> rs, no exceptions (#958)"
    golden_cat stormpump ./etc/modules-load.d/stormcos.conf | grep -qx 'efi_pstore' \
        || fail "stormpump: efi_pstore not in modules-load.d (#461)"
    for m in nfs nfsv4 tls; do
        golden_cat stormpump ./etc/modules-load.d/stormcos.conf | grep -qx "$m" \
            || fail "stormpump: $m not loaded at boot (#519)"
    done
    tl_u=$(golden_cat stormpump ./etc/stormpump/boot.d/20-fedora | awk '/^spec    tlshd$/{f=1} f&&/^start/{print; exit} f')
    for want in "  profile   host" "  mount     stormcertdata /data/stormcert ro" "  argv      /usr/bin/tlshd -s" "start   tlshd"; do
        grep -qxF "$want" <<< "$tl_u" || fail "stormpump: tlshd unit lacks '$want' (#519)"
    done
    echo "   NFS client (#519): nfs, nfsv4, tls loaded at boot; tlshd on the host network, trusting the node CA"
    # API health (#458): every container that runs stormd binds health.d
    # read-write, so its stormd's state file (stormd#52) reaches PID 1's summary.
    units=$(cat "$OUT"/stormpump/etc/stormpump/boot.d/*)
    grep -qx 'volume  sphealth /run/stormpump/health.d' <<< "$units" || fail "stormpump: no sphealth volume (#458)"
    nh=0
    for sp in stormcert rustkube-node \
              cadvisor ironprom minismbd sectionsystems stormcluster stormconsole stormdrive stormimds stormipmi stormlb \
              stormoptions stormrdp stormstorage stormupdate stormvm vmimages; do
        u=$(awk -v s="$sp" '$1 == "spec" && $2 == s {f=1; next} f && ($1 == "start" || $1 == "spec") {exit} f' <<< "$units")
        [ -n "$u" ] || continue   # a service this profile does not carry
        grep -qx '  mount     sphealth /run/stormpump/health.d' <<< "$u" || fail "stormpump: $sp does not bind health.d read-write (#458)"
        nh=$((nh + 1))
    done
    echo "   API health (#458): $nh stormd containers bind /run/stormpump/health.d for PID 1's summary"
    # ironprom on every node (#1019): its unit, started, with its data on the data
    # slab and the credentials its scrape config reads, read-only.
    ipu=$(awk '$1 == "spec" && $2 == "ironprom" {f=1; next} f && ($1 == "start" || $1 == "spec") {exit} f' <<< "$units")
    [ -n "$ipu" ] || fail "ironprom: no unit (#1019)"
    grep -qE '^start   ironprom( |$)' <<< "$units" || fail "ironprom: not started (#1019)"
    for want in 'volume  iprom     /pallets/ironprom' 'volume  ipromdata /data/ironprom' 'volume  ipromlogs /logs/ironprom'; do
        grep -qx "$want" <<< "$units" || fail "ironprom: no '$want' (#1019)"
    done
    for want in '  root      iprom' '  profile   host' '  mount     ipromdata /var/lib/ironprom' '  mount     ipromlogs /var/log/stormd' \
                '  mount     stormcertdata /data/stormcert ro' '  mount     sbrun /run/stormblock ro' '  argv      /stormd'; do
        grep -qx "$want" <<< "$ipu" || fail "ironprom: its unit lacks '$want' (#1019)"
    done
    python3 - << 'PY' || fail "ironprom: image.toml does not carry it as cadvisor is carried (#1019)"
import tomllib
t = tomllib.load(open("deploy/image.toml", "rb"))
pal = {m["name"]: p["name"] for p in t["pallet"] for m in p.get("members", [])}
assert pal.get("ironprom") == pal.get("cadvisor") and pal.get("ironprom-logs") == pal.get("cadvisor-logs"), pal
assert pal.get("ironprom-data") == pal.get("cadvisor-data") != pal.get("ironprom"), "ironprom-data must be in the data pallet"
assert "ironprom-data" in {g["name"] for g in t["data_slab"]["golden"]}, "ironprom-data not on the data slab"
assert {"ironprom", "ironprom-logs"} <= {g["name"] for g in t["slab"]["golden"]}, "ironprom not on the system slab"
m = t["mounts"]["list"]
assert {"ironprom:/p/ironprom", "ironprom-data:/d/ironprom", "ironprom-logs:/l/ironprom"} <= set(m), "ironprom mounts"
PY
    echo "   ironprom: unit started (host network, data on the data slab, tier-0 and the engine token ro); image.toml carries it as cadvisor"
    # Every unit's program exists in the image it runs in (#554).
    python3 "$(cd "$(dirname "$0")" && pwd)/bootd-exec.py" "$OUT" || fail "a boot.d unit execs a path its image does not have (#554)"
    # The kubelet sees the placed manifests on the host's /run (#559).
    knu=$(awk '$1 == "spec" && $2 == "rustkube-node" {f=1; next} f && ($1 == "start" || $1 == "spec") {exit} f' <<< "$units")
    grep -qx '  mount     hostrun /run' <<< "$knu" || fail "kubelet: the host's /run is not bound in, so it never sees the static pods (#559)"
    # Start tiers (#810, stormpump#212): stormblock first, the control plane and
    # what a node needs without an apiserver (ssh, console, the NIC pin, RAID,
    # stormupdate's rollback) untiered, everything else after the apiserver
    # answers (an api line on its task, not the task running).
    python3 -I - "$units" << 'TIERS' || fail "boot.d start tiers are not as #810 sets them"
import re, sys
u = sys.argv[1]
starts = {m.group(1): m.group(0) for m in re.finditer(r"(?m)^start +(\S+).*$", u)}
assert "first=/run/stormblock/handover-state.json" in starts["stormblock"], starts["stormblock"]
api = re.search(r"(?ms)^spec +rustkube-apiserver\n(.*?)(?=^spec |\Z)", u).group(1)
assert re.search(r"(?m)^  api +healthz https://127\.0\.0\.1:6443/healthz .*ca=/data/stormcert/ca\.crt", api), api
late = "stormimds stormdrive stormcluster stormstorage stormconsole cadvisor ironprom stormlb vmimages stormvm stormrdp stormoptions stormipmi minismbd".split()
for n in late:
    assert n in starts and "after=rustkube-apiserver" in starts[n], (n, starts.get(n))
early = "stormcert fastetcd rustkube-apiserver rustkube-controller-manager rustkube-scheduler rustkube-node registry timesync sshd fedora ssh-keys tlshd stormport stormraid cni-dhcp stormupdate kernel-optional boot-ok".split()
for n in early:
    assert n in starts and "after=" not in starts[n], (n, starts.get(n))
print(f"   start tiers: stormblock first; {len(early)} early; {len(late)} after the apiserver answers (#810)")
TIERS
    # VM backup stores (#1027): install-config's backupStores, read-only.
    grep -qx 'volume  kbackup    /state/config/backup' <<< "$units" && grep -qx '  mount     kbackup /etc/stormcos/backup ro optional' <<< "$knu" \
        || fail "kubelet: no read-only, optional bind of /state/config/backup at /etc/stormcos/backup (#1027)"
    # stormcluster reads the kernel's module tables to offer optional images (#529).
    scu=$(awk '$1 == "spec" && $2 == "stormcluster" {f=1; next} f && ($1 == "start" || $1 == "spec") {exit} f' <<< "$units")
    if [ -n "$scu" ]; then
        grep -qx 'volume  hostmods    /usr/lib/kernel/lib/modules' <<< "$units" && grep -qx '  mount     hostmods /usr/lib/modules ro' <<< "$scu" \
            || fail "stormcluster: no read-only /usr/lib/modules (#529)"
    fi
    # cadvisor reads the host's cgroup2 tree (#520, #543): a container's own
    # sysfs has an empty /sys/fs/cgroup, and cadvisor >= c2e3c26 refuses that.
    cu=$(awk '$1 == "spec" && $2 == "cadvisor" {f=1; next} f && ($1 == "start" || $1 == "spec") {exit} f' <<< "$units")
    if [ -n "$cu" ]; then
        grep -qx 'volume  hostcg    /sys/fs/cgroup' <<< "$units" && grep -qx '  mount     hostcg /sys/fs/cgroup ro' <<< "$cu" \
            || fail "cadvisor: no read-only bind of the host's /sys/fs/cgroup (#520, #543)"
        echo "   cadvisor: the host's cgroup2 tree bound read-only"
        grep -qx 'volume  hostrun    /run' <<< "$units" && grep -qx '  mount     hostrun /hostrun ro' <<< "$cu" \
            || fail "cadvisor: no read-only bind of the host's /run at /hostrun (#391, cadvisor#3)"
        ! grep -Eq '^  mount +hostrun /hostrun( rw)?$' <<< "$cu" || fail "cadvisor: /hostrun must be read-only (#391)"
        echo "   cadvisor: the host's /run bound read-only at /hostrun (workload identities, #391)"
    fi
    # Forge reads boot overrides from this node's stormipmi (#493, stormblock#354).
    golden_cat stormpump ./etc/stormpump/boot.d/00-stormblock | grep -qx '  env       STORMBLOCK_BOOT_OVERRIDE_URL=http://127.0.0.1:9097' \
        || fail "stormblock: no boot override URL for forge (#493)"
    # The engine reviews Kubernetes bearers with its own token from tier-0, and
    # stormdrive and stormstorage read theirs from it (#296).
    sbu=$(golden_cat stormpump ./etc/stormpump/boot.d/00-stormblock)
    for l in '  mount     sbcert /etc/stormcert ro' '  env       STORMBLOCK_KUBE_API=https://127.0.0.1:6443' \
             '  env       STORMBLOCK_KUBE_CA=/etc/stormcert/ca.crt' '  env       STORMBLOCK_KUBE_TOKEN_FILE=/etc/stormcert/stormblock.token'; do
        grep -qxF "$l" <<< "$sbu" || fail "00-stormblock: missing '$l' (#296)"
    done
    # The engine reads the node registry's blobs by path (#373): its unit binds
    # the registry's data read-only, and the registry says where.
    grep -qxF '  mount     sbreg /srv/registry ro' <<< "$sbu" && grep -q '^volume  sbreg   /data/registry$' <<< "$sbu" \
        || fail "00-stormblock: no read-only bind of the registry's data at /srv/registry (#373)"
    golden_cat stormpump ./etc/stormpump/boot.d/10-registry | grep -qx '  env       SBREGISTRY_ENGINE_BLOB_DIR=/srv/registry/sbregistry/registry/blobs' \
        || fail "10-registry: no SBREGISTRY_ENGINE_BLOB_DIR for the engine (#373)"
    # API health (#458, stormpump#127): the engine and the registry declare a
    # real read each, and this stormpump parses the boot manifest with them (an
    # `api` line refuses the unit on a stormpump that predates #127).
    golden_cat stormpump ./etc/stormpump/boot.d/00-stormblock | grep -qx '  api       volumes https://127.0.0.1:9090/api/v1/volumes?limit=1 200 10 token=/run/stormblock/engine/api_token ca=/data/stormcert/ca.crt' \
        || fail "00-stormblock: no https API health probe on the engine's volumes, verified against the node CA (#458, #374)"
    _reg=$(golden_cat stormpump ./etc/stormpump/boot.d/10-registry)
    grep -qx '  env       SBREGISTRY_STORMBLOCK_URL=https://127.0.0.1:9090' <<< "$_reg" && grep -qx '  env       SBREGISTRY_STORMBLOCK_CA_FILE=/etc/stormcert/ca.crt' <<< "$_reg" \
        && grep -qx '  mount     stormcertdata /etc/stormcert ro' <<< "$_reg" || fail "10-registry: the engine is not https against the node CA with tier-0 bound (#374)"
    ! grep -rq 'http://127.0.0.1:9090' "$OUT/stormpump/etc/stormpump/boot.d" || fail "stormpump: a boot.d unit still reaches the engine in plain (#374)"
    awk '$1 == "spec" && $2 == "stormvm" {f=1; next} f && ($1 == "start" || $1 == "spec") {exit} f' "$OUT"/stormpump/etc/stormpump/boot.d/* | grep -qx '  env       STORMBLOCK_URL=https://127.0.0.1:9090' \
        || fail "stormvm: the engine is not https (#374, stormvm#110)"
    echo "   engine callers in boot.d (#374): PID 1's api line, the registry and stormvm over https against the node CA"
    # The registry is the Image controller (#1043): the node's apiserver, its own
    # token from tier-0, the node CA, and the node's hostname.
    for l in '  env       SBREGISTRY_APISERVER=https://127.0.0.1:6443' '  env       SBREGISTRY_APISERVER_TOKEN_FILE=/etc/stormcert/registry.token' '  env       SBREGISTRY_STORMBLOCK_ADMIN_TOKEN_FILE=/etc/stormcert/registry.token' '  mount     regcluster /etc/cluster ro optional' '  env       SBREGISTRY_CLUSTER_PEERS_FILE=/etc/cluster/cluster-peers.json' \
             '  env       SBREGISTRY_APISERVER_CA_FILE=/etc/stormcert/ca.crt' '  share     uts'; do
        grep -qxF "$l" <<< "$_reg" || fail "10-registry: no '${l#  }' (#1043)"
    done
    echo "   registry: the Image controller on the node's apiserver as storm-registry/registry, node CA, host UTS (#1043)"
    golden_cat stormpump ./etc/stormpump/boot.d/10-registry | grep -qx '  api       catalog https://127.0.0.1:5100/v2/_catalog?n=1 200 10 token=/run/stormblock/engine/api_token ca=/data/stormcert/ca.crt' \
        || fail "10-registry: no API health probe on the registry's catalog (#458)"
    roles=$("$OUT/stormpump/sbin/init" --roles --boot "$OUT/stormpump/etc/stormpump/boot.d" \
        --node-manifest "$OUT/stormpump/nonexistent" --env-dir "$OUT/stormpump/nonexistent" 2>&1) \
        || { echo "$roles" | tail -5; fail "stormpump: the boot manifest does not parse with its api lines (#458)"; }
    echo "   API health: engine volumes + registry catalog probed by PID 1; boot manifest parses"
    for u in stormdrive stormstorage stormimds stormlb; do
        awk -v u="$u" '$0=="spec    "u{f=1} f&&/^  argv/{exit} f' <<< "$(golden_cat stormpump ./etc/stormpump/boot.d/40-services)" \
            | grep -qx '  mount     stormcertdata /data/stormcert ro' || fail "$u: no read-only tier-0 for its token (#296)"
    done
    # VMs' default SSH keys (#256, stormimds#14): stormimds binds only
    # /state/config/ssh, read-only, at its default_authorized_keys path, and
    # never all of /state (the admin token) or the registry's pull secret.
    s40=$(golden_cat stormpump ./etc/stormpump/boot.d/40-services)
    su=$(awk '$0=="spec    stormimds"{f=1} f&&/^  argv/{exit} f' <<< "$s40")
    grep -qx 'volume  imdsssh   /state/config/ssh' <<< "$s40" \
        && grep -qx '  mount     imdsssh   /state/config/ssh ro' <<< "$su" \
        || fail "stormimds: install-config's authorized_keys is not bound read-only from /state/config/ssh (#256)"
    ! grep -qE '^  mount     (nodestate|regauth) ' <<< "$su" || fail "stormimds: binds /state or the pull secret (#256)"
    echo "   stormimds: /state/config/ssh bound read-only, nothing else of /state (#256)"
    # stormdrive writes sysfs: locate LEDs, rescans after a format or firmware
    # update (#166). The host's /sys is mounted writable in its unit.
    awk '/^spec    stormdrive/{f=1} f&&/^  argv/{exit} f' <<< "$(golden_cat stormpump ./etc/stormpump/boot.d/40-services)" \
        | grep -qx '  mount     hostsys  /sys' || fail "stormdrive: the host's /sys is not mounted writable (#166)"
    # stormdrive writes drive history and assets into system-data (#456), bound
    # optionally: a diskless boot has none (stormpump#172). An older stormpump
    # refuses an optional mount (spec v13), so the golden's own PID 1 must know it.
    golden_cat stormpump ./etc/stormpump/boot.d/40-services | grep -qx 'volume  sysdata   /run/stormblock/system-data' \
        || fail "stormdrive: no system-data volume (#456)"
    awk '/^spec    stormdrive/{f=1} f&&/^  argv/{exit} f' <<< "$(golden_cat stormpump ./etc/stormpump/boot.d/40-services)" \
        | grep -qx '  mount     sysdata /system-data optional' || fail "stormdrive: system-data not bound optionally at /system-data (#456)"
    grep -aq ' absent, skipped' "$OUT/stormpump/sbin/init" \
        || fail "stormpump: the golden's PID 1 predates optional mounts (stormpump#172) but its boot.d uses one"
    echo "   stormdrive: system-data at /system-data, optional; the golden's stormpump knows optional mounts"
    # The console's node health page (#525, stormconsole#123/#121): PID 1's
    # summary under /run/stormpump read-only, bound *before* health.d (binds go
    # on in order: after it, it would hide the console's own read-write
    # health.d), and system-data read-only, optional.
    con=$(awk '/^spec    stormconsole/{f=1} f&&/^  argv/{exit} f' <<< "$(golden_cat stormpump ./etc/stormpump/boot.d/40-services)")
    [ -n "$con" ] || fail "stormconsole: no unit"
    golden_cat stormpump ./etc/stormpump/boot.d/40-services | grep -qx 'volume  sconrun   /run/stormpump' || fail "stormconsole: no /run/stormpump volume (#525)"
    golden_cat stormpump ./etc/stormpump/boot.d/40-services | grep -qx 'volume  sconsys   /run/stormblock/system-data' || fail "stormconsole: no system-data volume (#525)"
    grep -qx '  mount     sconsys /system-data ro optional' <<< "$con" || fail "stormconsole: system-data not bound read-only, optional (#525)"
    r=$(grep -nx '  mount     sconrun /run/stormpump ro' <<< "$con" | cut -d: -f1)
    h=$(grep -nx '  mount     sphealth /run/stormpump/health.d' <<< "$con" | cut -d: -f1)
    [ -n "$r" ] || fail "stormconsole: /run/stormpump not bound read-only (#525)"
    [ -n "$h" ] && [ "$r" -lt "$h" ] || fail "stormconsole: health.d must be bound after /run/stormpump ro (#525), lines $r/$h"
    grep -qx '  mount     sconinst /etc/stormconsole/install ro optional' <<< "$con" || fail "stormconsole: the install's directory not bound read-only, optional (#802)"
    echo "   stormconsole: /run/stormpump ro then health.d rw; system-data ro, optional; install dir ro, optional (#802)"
    golden_cat stormpump ./etc/stormpump/boot.d/40-services | grep -q '^start   stormdrive' \
        || fail "stormpump: services not started — *_BUILT read as 'built this run'"
    grep -qP '^binary\tstormpump\t' "$STAGE/manifest.tsv" || fail "no stormpump binary row"
    # Every caller of the engine can read its token (#104).
    reg=$(golden_cat stormpump ./etc/stormpump/boot.d/10-registry)
    grep -q '^  mount     sbrun /run/stormblock ro$' <<< "$reg" || fail "registry: no read-only /run/stormblock"
    grep -q '^  env       SBREGISTRY_STORMBLOCK_TOKEN_PATH=/run/stormblock/engine/api_token$' <<< "$reg" \
        || fail "registry: not told where the engine token is"
    n=$(cat "$OUT"/stormpump/etc/stormpump/boot.d/* \
        | grep -c '^  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token$' || true)
    [ "$n" -ge 8 ] || fail "only $n unit(s) set STORMBLOCK_TOKEN_FILE; want registry, kubelet, stormdrive, stormstorage, stormconsole, stormvm, vmimages, stormipmi"
    # vmimages places cloud images through the engine (#147): the bind and the token.
    svc=$(golden_cat stormpump ./etc/stormpump/boot.d/40-services)
    awk '/^spec    vmimages/{f=1} f&&/^  argv/{exit} f' <<< "$svc" | grep -q '^  mount     sbrun /run/stormblock ro$' \
        || fail "vmimages: no read-only /run/stormblock (#147)"
    awk '/^spec    vmimages/{f=1} f&&/^  argv/{exit} f' <<< "$svc" | grep -q '^  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token$' \
        || fail "vmimages: no STORMBLOCK_TOKEN_FILE (#147)"
    # stormrdp (#69): the host's /run (for /run/stormvm) and tier-0, read-only.
    # What the release carries (#217): stormrdp and stormcluster are left out by
    # default until stormcentral#86, and `ABSENT=` (empty) stages them.
    absent="${ABSENT-}"
    case " $absent " in
        *" stormrdp "*) ! grep -qE '^start   stormrdp( |$)' <<< "$svc" || fail "stormrdp: started though ABSENT names it (#217)" ;;
        *) grep -q '^spec    stormrdp$' <<< "$svc" || fail "stormrdp: no unit — not in the ONLY carried list? (#69)" ;;
    esac
    if ! case " $absent " in *" stormrdp "*) true ;; *) false ;; esac; then
        rdp=$(awk '/^spec    stormrdp/{f=1} f&&/^  argv/{exit} f' <<< "$svc")
        grep -q '^  mount     hostrun /run$' <<< "$rdp" || fail "stormrdp: no host /run (#69)"
        grep -q '^  mount     stormcertdata /data/stormcert ro$' <<< "$rdp" || fail "stormrdp: no tier-0 (#69)"
        [ "$PROFILE" != sno ] || grep -qE '^start   stormrdp( |$)' <<< "$svc" || fail "stormrdp: not started on sno (#69)"
    fi
    # Every SNO manages servers (#269): stormipmi starts with roles=sno and can
    # read the engine's token (it drives boothost on this node's forge).
    if ! case " $absent " in *" stormipmi "*) true ;; *) false ;; esac && [ "$PROFILE" = sno ]; then
        grep -qE '^start +stormipmi +roles=sno( after=rustkube-apiserver)?$' <<< "$svc" || fail "stormipmi: not started on every SNO (roles=sno, #269)"
        awk '/^spec    stormipmi/{f=1} f&&/^  argv/{exit} f' <<< "$svc" | grep -q '^  mount     sbrun /run/stormblock ro$' \
            || fail "stormipmi: cannot read the engine token"
        echo "   stormipmi: started on every SNO (roles=sno)"
    fi
    # stormraid on every node (#293): a host task from its golden, with the
    # node's name, the apiserver on loopback and its own token, no --scan.
    golden_cat stormpump ./etc/stormpump/boot.d/60-stormraid | grep -qx 'start   stormraid runs-from=/p/stormraid' \
        || fail "stormraid: not started on every node (#293)"
    sr=$(golden_cat stormpump ./usr/libexec/stormcos/stormraid)
    for want in '/pallets/stormraid/bin/stormraid daemon --kube' '--kube-token-file /data/stormcert/stormraid.token' '--kube-ca /data/stormcert/ca.crt' '/proc/sys/kernel/hostname'; do
        grep -qF -- "$want" <<< "$sr" || fail "stormraid: its script lacks '$want' (#293)"
    done
    ! grep -v '^ *#' <<< "$sr" | grep -qE -- '--scan|--recovery' || fail "stormraid: --scan or --recovery in its script (#293)"
    sh -n "$OUT/stormpump/usr/libexec/stormcos/stormraid" || fail "stormraid: its script does not parse"
    # The host root has no applet links (12.09: `cat: not found`, exit 127):
    # the script runs on shell builtins and stormraid only.
    for t in cat sed awk grep tr cut head tail; do
        ! grep -v '^ *#' <<< "$sr" | grep -qE "(^|[^a-z/-])$t( |$)" || fail "stormraid: its script calls '$t', which the host root does not have (#293)"
    done
    golden_cat stormpump ./etc/stormblock/mounts | grep -qx 'stormraid:/p/stormraid' || fail "stormraid: not in the mount list (#293)"
    echo "   stormraid: host task on every node, sysfs scan, node name from the kernel, its own token"
    # The CNI dhcp IPAM daemon on every node (#913, network-operator#32): a host
    # task (the host's /run, PIDs and root; never a container), untiered, on
    # the cni-bin volume's dhcp, and run for real by cni-dhcp.sh.
    cdu=$(golden_cat stormpump ./etc/stormpump/boot.d/64-cni-dhcp) || fail "cni-dhcp: no boot.d unit (#913)"
    [ "$(grep -v '^ *#' <<< "$cdu" | grep -v '^$')" = "$(printf 'spec    cni-dhcp\n  domain    task\n  argv      /usr/bin/busybox sh /usr/libexec/stormcos/cni-dhcp\nstart   cni-dhcp')" ] \
        || fail "cni-dhcp: its unit is not a plain host task started on every node (#913): $cdu"
    "$(dirname "$0")/cni-dhcp.sh" "$OUT/stormpump/usr/libexec/stormcos/cni-dhcp" "$OUT/stormpump/usr/bin/busybox" \
        || fail "cni-dhcp: the shipped script does not serve /run/cni/dhcp.sock with the pinned dhcp (#913)"
    # stormport on every node (#960, stormpump#236): its own root, binds in
    # order (/run/stormpump ro, then ports.d rw), tier-0 read-only, loopback
    # metrics. Then the shipped binary run from that root, with its own loader,
    # on a ports.json like PID 1's: /healthz and the port's series.
    spu=$(golden_cat stormpump ./etc/stormpump/boot.d/62-stormport) || fail "stormport: no boot.d unit (#960)"
    grep -qx 'start   stormport' <<< "$spu" || fail "stormport: not started (#960)"
    m=$(grep '^  mount ' <<< "$spu" | tr -s ' ')
    [ "$m" = "$(printf ' mount stportrun /run/stormpump ro\n mount stportd /run/stormpump/ports.d\n mount stportcert /data/stormcert ro')" ] \
        || fail "stormport: its binds are not exactly /run/stormpump ro, then ports.d rw, then tier-0 ro (#960): $m"
    grep -qE '^volume +stportd +/run/stormpump/ports.d$' <<< "$spu" || fail "stormport: ports.d is not its own volume (#960)"
    grep -qE '^  argv +/usr/bin/stormport .*--token-file /data/stormcert/stormport.token .*--listen 127.0.0.1:9112$' <<< "$spu" \
        || fail "stormport: argv lacks its token or the loopback listener (#960)"
    SPR="$OUT/stormpump/usr/lib/stormport"
    # Static musl on both architectures (#1489, #1667): no loader and no
    # library anywhere in this root. aarch64 runs through qemu-user when this
    # box is not aarch64.
    SPRUN=("$SPR/usr/bin/stormport")
    sparch='x86-64'
    if [ "${GOLDEN_ARCH:-x86_64}" = aarch64 ]; then
        sparch='ARM aarch64'
        [ "$(uname -m)" = aarch64 ] || SPRUN=(qemu-aarch64-static "$SPR/usr/bin/stormport")
    fi
    for b in "$OUT/stormpump/sbin/init" "$SPR/usr/bin/stormport" "$OUT/stormpump/usr/bin/busybox"; do
        [ -x "$b" ] || fail "stormpump: no $b"
        file -L "$b" | grep -Eq "$sparch.*(statically linked|static-pie linked)" || fail "stormpump: $b is not a static $sparch binary: $(file -L "$b") (#1489, #1667)"
    done
    dyn=$(find "$OUT/stormpump" -xdev -type f -size +1k -exec sh -c 'for f; do readelf -lW "$f" 2>/dev/null | grep -q INTERP && echo "$f"; done; :' sh {} +)
    [ -z "$dyn" ] || fail "stormpump: needs a loader this root does not carry (#1667): $dyn"
    [ -z "$(ls -A "$OUT/stormpump/lib64")" ] && [ ! -e "$SPR/lib64" ] || fail "stormpump: libraries in a root of static programs (#1667)"
    for l in sbin/modprobe usr/sbin/modprobe; do
        [ -L "$OUT/stormpump/$l" ] && [ "$(readlink -f "$OUT/stormpump/$l")" = "$(readlink -f "$OUT/stormpump/sbin/init")" ] || fail "stormpump: /$l is not a link to /sbin/init"
    done
    [ ! -e "$OUT/stormpump/SHA256SUMS" ] || fail "stormpump: stormpump-bin's SHA256SUMS in the root (#1667)"
    for kv in stormpump=sbin/init stormport=usr/lib/stormport/usr/bin/stormport; do
        r=$(awk -F'\t' -v n="${kv%%=*}" '$1=="binary" && $2==n {print $3}' "$OUT/stormpump/etc/stormcos/build-manifest.tsv")
        [ "$r" = "$(sha256sum < "$OUT/stormpump/${kv#*=}" | cut -d' ' -f1)" ] || fail "stormpump: build-manifest.tsv's ${kv%%=*} row is not the program shipped (#1667)"
    done
    echo "   stormpump: init, stormport and busybox are static $sparch; no loader or library in the root; the manifest names them (#1667)"
    if [ -n "${STORMPUMP_KEEP:-}" ]; then
        mkdir -p "$STORMPUMP_KEEP"; cp -a "$OUT/stormpump" "$STORMPUMP_KEEP/root"
        cp -a "$STAGE/tmp/stormpump-bin" "$STORMPUMP_KEEP/" 2>/dev/null || true
    fi
    for d in proc sys dev tmp run/stormpump data/stormcert; do [ -d "$SPR/$d" ] || fail "stormport: its root has no /$d to bind on (#960)"; done
    spw=$(mktemp -d "${TMPDIR:-/tmp}/sport.XXXXXX"); mkdir -p "$spw/ports.d"
    printf '%s\n' '{"ports":[{"name":"ens1f0np0","mac":"e8:eb:d3:94:a2:80","link":true,"speed":25000,"supported_speed":25000,"fec_want":"rs","fec_source":"table","fec_configured":"rs","fec_active":"rs","counters":{"rx_packets":5,"fec_corrected_blocks":7}}]}' > "$spw/ports.json"
    "${SPRUN[@]}" --node n1 --no-kube \
        --ports-json "$spw/ports.json" --ports-d "$spw/ports.d" --listen 127.0.0.1:19112 > "$spw/log" 2>&1 &
    sppid=$!
    for _ in $(seq 50); do curl -sf http://127.0.0.1:19112/healthz > "$spw/h" 2>/dev/null && grep -q ok "$spw/h" && break; sleep 0.2; done
    sleep 1.5
    curl -sf http://127.0.0.1:19112/metrics > "$spw/m" || { kill $sppid; cat "$spw/log" >&2; fail "stormport: no /metrics from the shipped binary (#960)"; }
    kill $sppid 2>/dev/null || true
    grep -q ok "$spw/h" || fail "stormport: /healthz did not answer ok (#960)"
    for want in 'storm_port_link_up{.*ifname="ens1f0np0".*} 1' 'storm_port_speed_mbps{.*} 25000' 'storm_port_fec_active{.*fec="rs".*} 1' 'storm_port_fec_corrected_blocks_total{.*} 7'; do
        grep -qE "^$want" "$spw/m" || { cat "$spw/m" >&2; fail "stormport: /metrics lacks $want (#960)"; }
    done
    rm -rf "$spw"
    echo "   stormport: unit (own root, ports.json ro + ports.d rw, tier-0 ro, :9112 loopback); the shipped binary serves /healthz and the port's FEC/link/counter series"
    # stormupdate on every node (#208): its unit with the reboot requests, /p
    # shared, tier-0 and the engine token, started everywhere.
    if ! case " $absent " in *" stormupdate "*) true ;; *) false ;; esac; then
        su=$(awk '/^spec    stormupdate/{f=1} f&&/^  argv/{exit} f' <<< "$svc")
        for want in '  mount     stureq /run/stormpump/requests' '  mount     stup /p rshared' '  mount     stormcertdata /data/stormcert ro' '  mount     sbrun /run/stormblock ro' '  mount     sturel /etc/stormcos/release rshared' '  mount     stucfg /etc/stormupdate/install ro'; do
            grep -qxF "$want" <<< "$su" || fail "stormupdate: unit lacks '$want' (#208)"
        done
        grep -qx 'start   stormupdate' <<< "$svc" || fail "stormupdate: not started on every node (#208)"
        grep -qx 'volume  stucfg      /state/config/stormupdate' <<< "$svc" || fail "stormupdate: no stucfg volume at /state/config/stormupdate (#604)"
        echo "   stormupdate: started on every node; reboot requests, /p rshared, tier-0, engine token, install update token ro (#604)"
        # PID 1's run directory, read-only and before health.d and requests,
        # which stay read-write on top (#1719, stormupdate#85: the golden gate
        # proves a direct spec back from assets.json and health.json).
        grep -qx 'volume  sturun      /run/stormpump' <<< "$svc" || fail "stormupdate: no sturun volume at /run/stormpump (#1719)"
        python3 - "$su" << 'PY' || fail "stormupdate: /run/stormpump is not bound read-only ahead of health.d and requests, so the golden gate cannot read assets.json/health.json (#1719)"
import sys
m = [l.split() for l in sys.argv[1].splitlines() if l.startswith("  mount ")]
at = {x[2]: i for i, x in enumerate(m)}
run = at.get("/run/stormpump")
assert run is not None and m[run][1] == "sturun" and m[run][3:] == ["ro"], m
assert run < at["/run/stormpump/health.d"] and run < at["/run/stormpump/requests"], at
assert "ro" not in m[at["/run/stormpump/requests"]][3:], m[at["/run/stormpump/requests"]]
PY
        echo "   stormupdate: /run/stormpump ro first (assets.json, health.json), health.d and requests read-write over it (#1719)"
    fi
    # The VGA console's screens tty1-tty4 (#218): one spec per VT on the fedora
    # root, `tty ttyN`, the host's issue read-only, started on every node.
    fed=$(golden_cat stormpump ./etc/stormpump/boot.d/20-fedora)
    for n in 1 2 3 4; do
        grep -qx "start   console-tty$n" <<< "$fed" || fail "console: tty$n not started (#218)"
        awk "/^spec    console-tty$n\$/{f=1} f&&/^  argv/{print; exit} f" <<< "$fed" | grep -qx "  argv      /usr/local/bin/console-vt tty$n" \
            || fail "console: tty$n does not run console-vt (#218)"
        awk "/^spec    console-tty$n\$/{f=1} f&&/^  argv/{exit} f" <<< "$fed" | grep -qx "  tty       tty$n" || fail "console: tty$n spec does not hold tty$n (#218)"
    done
    # The CLIs' images in every unit a person types into (#823).
    for u in fedora sshd console-tty1 console-tty2 console-tty3 console-tty4; do
        blk=$(awk "/^spec    $u\$/{f=1;next} f&&/^spec /{exit} f" <<< "$fed")
        for m in "fedclisb /opt/stormcos/cli/stormblock" "fedclireg /opt/stormcos/cli/registry" "fedclisd /opt/stormcos/cli/stormdrive"; do
            grep -qx "  mount     $m ro optional" <<< "$blk" || fail "fedora: $u does not mount ${m#* } (#823)"
        done
    done
    for v in "fedclisb   /pallets/stormblock" "fedclireg  /pallets/registry" "fedclisd   /pallets/stormdrive"; do
        grep -qx "volume  $v" <<< "$fed" || fail "fedora: no volume ${v%% *} (#823)"
    done
    grep -qx '  mount     spissue /run/stormpump-host ro' <<< "$fed" || fail "console: the banner's directory is not read-only (#218)"
    # The fedora unit takes no terminal (#543): its stealing claim on
    # /dev/console took tty1 where the console is a VT, and console-tty1 was
    # refused (EPERM).
    awk '/^spec    fedora$/{f=1} f&&/^start/{exit} f' <<< "$fed" | grep -qE '^  tty( |$)' \
        && fail "fedora: its unit claims a terminal, which takes tty1 from console-tty1 on a VT console (#543)"
    echo "   console: tty1-tty4 run console-vt (banner only, #513)"
    # ssh, the primary way in (#521): sshd is a boot service PID 1 restarts,
    # reading /state for install-config's keys; console-login leaves sshd to it;
    # the reporter runs from this golden's script with its own token.
    grep -qx "start   sshd" <<< "$fed" || fail "ssh: no sshd unit started (#521)"
    sshd_u=$(awk '/^spec    sshd$/{f=1} f&&/^start/{exit} f' <<< "$fed")
    for want in "  root      fed" "  profile   host" "  mount     nodestate /state ro" "  mount     sclibexec /mnt ro" "  argv      /bin/bash /mnt/sshd-unit"; do
        grep -qxF "$want" <<< "$sshd_u" || fail "ssh: sshd unit lacks '$want' (#521)"
    done
    grep -qx "start   ssh-keys" <<< "$fed" || fail "ssh: no ssh-keys reporter started (#521)"
    rep_u=$(awk '/^spec    ssh-keys$/{f=1} f&&/^start/{exit} f' <<< "$fed")
    for want in "  mount     sclibexec /mnt ro" "  mount     stormcertdata /data/stormcert ro" "  mount     nodestate /state ro" "  argv      /bin/bash /mnt/ssh-keys-report"; do
        grep -qxF "$want" <<< "$rep_u" || fail "ssh: ssh-keys unit lacks '$want' (#521)"
    done
    grep -q '^volume  sclibexec /usr/libexec/stormcos$' <<< "$fed" || fail "ssh: no sclibexec volume (#521)"
    grep -q <<< "$(listing stormpump)" '^-rwxr-xr-x .* ./usr/libexec/stormcos/ssh-keys-report$' \
        || fail "stormpump: /usr/libexec/stormcos/ssh-keys-report missing or not executable (#521)"
    grep -qxF "  share     pid" <<< "$rep_u" || fail "ssh: ssh-keys cannot see who holds :22 without the host's PIDs (#547)"
    # #545's clean console: stormraid waits for its stormcert files (#548);
    # coldplug does not ask for the sound drivers the image leaves out (#551).
    grep -q 'stormraid.token \]; }; do' "$OUT/stormpump/usr/libexec/stormcos/stormraid" || fail "stormraid: does not wait for its CA and token (#548)"
    # stormfw (#877): a host task from /p/stormfw, early; its wrapper, under
    # this golden's own busybox, finds the node network on the uplink (not
    # loopback, not a CNI device) and writes a kubeconfig to the loopback
    # apiserver with the node CA and stormfw's token.
    golden_cat stormpump ./etc/stormpump/boot.d/58-stormfw | grep -qx 'start   stormfw runs-from=/p/stormfw' \
        || fail "stormfw: no 58-stormfw unit running from /p/stormfw (#877)"
    SFT="$WORK/stormfw-unit"; mkdir -p "$SFT/t0" "$SFT/run"
    printf '%s\n' '1: lo    inet 127.0.0.1/8 scope host lo' '4: cilium_host    inet 10.0.0.12/32 scope global cilium_host' \
        '2: enp6s18    inet 192.168.31.172/20 brd 192.168.31.255 scope global dynamic enp6s18' > "$SFT/ip"
    echo n1 > "$SFT/host"; echo ca > "$SFT/t0/ca.crt"; echo tok > "$SFT/t0/stormfw.token"
    sfo=$(STORMFW_UNIT_BB="$OUT/stormpump/usr/bin/busybox" STORMFW_UNIT_IP_OUTPUT="$SFT/ip" STORMFW_UNIT_HOSTNAME="$SFT/host" \
          STORMFW_UNIT_TIER0="$SFT/t0" STORMFW_UNIT_RUN="$SFT/run" STORMFW_UNIT_PRINT=1 \
          "$OUT/stormpump/usr/bin/busybox" sh "$OUT/stormpump/usr/libexec/stormcos/stormfw" 2>&1) || fail "stormfw: the wrapper failed under the golden's busybox: $sfo (#877)"
    grep -q 'node network 192.168.16.0/20, pods 10.0.0.0/8' <<< "$sfo" || fail "stormfw: wrong node network: $sfo (#877)"
    grep -qx '    tokenFile: '"$SFT"'/t0/stormfw.token' "$SFT/run/kubeconfig" || fail "stormfw: kubeconfig has no tokenFile (#877)"
    grep -qx '    server: https://127.0.0.1:6443' "$SFT/run/kubeconfig" || fail "stormfw: kubeconfig is not the loopback apiserver (#877)"
    grep -qx 'env STORMFW_MGMT_CIDR=<unset> STORMFW_ADMIN_CIDR=<unset>' <<< "$sfo" || fail "stormfw: with no management/admin network it passes one: $sfo (#1663)"
    echo "   stormfw: 58-stormfw from /p/stormfw; wrapper under the golden's busybox: node network 192.168.16.0/20 from the uplink, kubeconfig to 127.0.0.1:6443 with stormfw.token (#877)"
    # The management and admin networks from env.d/stormfw (#1663, stormfw#14):
    # valid IPv4 entries passed on (a bare address as /32), the rest said and
    # left out, an empty list unset (stormfw refuses what it cannot parse).
    sfo=$(STORMFW_UNIT_BB="$OUT/stormpump/usr/bin/busybox" STORMFW_UNIT_IP_OUTPUT="$SFT/ip" STORMFW_UNIT_HOSTNAME="$SFT/host" \
          STORMFW_UNIT_TIER0="$SFT/t0" STORMFW_UNIT_RUN="$SFT/run" STORMFW_UNIT_PRINT=1 \
          STORMFW_MGMT_CIDR='192.168.8.0/24, 192.168.8.170 ,10.1.2.3/33,300.1.1.1,fe80::/10,,1.2.3' STORMFW_ADMIN_CIDR=' , ' \
          "$OUT/stormpump/usr/bin/busybox" sh "$OUT/stormpump/usr/libexec/stormcos/stormfw" 2>&1) || fail "stormfw: the wrapper failed with a management network: $sfo (#1663)"
    grep -qx 'env STORMFW_MGMT_CIDR=192.168.8.0/24,192.168.8.170/32 STORMFW_ADMIN_CIDR=<unset>' <<< "$sfo" || fail "stormfw: management/admin networks not cleaned: $sfo (#1663)"
    for bad in 10.1.2.3/33 300.1.1.1 fe80::/10 1.2.3; do
        grep -qF "'$bad' is not an IPv4 address or CIDR; left out" <<< "$sfo" || fail "stormfw: '$bad' not said and left out: $sfo (#1663)"
    done
    grep -q 'management 192.168.8.0/24,192.168.8.170/32, admin none (sshd unguarded)' <<< "$sfo" || fail "stormfw: the start line does not name the networks: $sfo (#1663)"
    sfo=$(STORMFW_UNIT_BB="$OUT/stormpump/usr/bin/busybox" STORMFW_UNIT_IP_OUTPUT="$SFT/ip" STORMFW_UNIT_HOSTNAME="$SFT/host" \
          STORMFW_UNIT_TIER0="$SFT/t0" STORMFW_UNIT_RUN="$SFT/run" STORMFW_UNIT_PRINT=1 STORMFW_ADMIN_CIDR=192.168.30.0/24 \
          "$OUT/stormpump/usr/bin/busybox" sh "$OUT/stormpump/usr/libexec/stormcos/stormfw" 2>&1) || fail "stormfw: the wrapper failed with an admin network: $sfo (#1663)"
    grep -qx 'env STORMFW_MGMT_CIDR=<unset> STORMFW_ADMIN_CIDR=192.168.30.0/24' <<< "$sfo" || fail "stormfw: admin network not passed: $sfo (#1663)"
    echo "   stormfw: management/admin networks from env.d passed as stormfw reads them (bare address /32, bad entries said and left out, empty unset) (#1663)"
    grep -qxF 'exec /usr/sbin/sshd -D -e "${HOSTKEYS[@]}"' "$OUT/stormpump/usr/libexec/stormcos/sshd-unit" || fail "sshd-unit: does not exec sshd in the foreground (#547)"
    for m in snd_hda_intel snd_pcsp; do
        golden_cat stormpump ./etc/modprobe.d/stormcos.conf | grep -qx "blacklist $m" || fail "stormpump: $m not blacklisted (#551)"
    done
    echo "   ssh: sshd a boot service (restarted by PID 1, reads /state), console-login defers to it, ssh-keys reporter started"
    # sectionsystems on every node (#227): the unit as its issue sketched it, and
    # a stormlb whose VIP API is off its port 9103 (stormlb#30).
    if ! case " $absent " in *" sectionsystems "*) true ;; *) false ;; esac; then
        grep -qx 'start   sectionsystems' <<< "$svc" || fail "sectionsystems: not started on every node (#227)"
        ss=$(awk '/^spec    sectionsystems/{f=1} f&&/^  argv/{exit} f' <<< "$svc")
        for want in "  profile   host" "  share     uts pid" "  mount     sectsdata /var/lib/sectionsystems" \
                    "  mount     sectslogs /var/log/stormd" "  mount     sbrun /run/stormblock ro" "  mount     hostdev2 /dev" \
                    "  mount     hostsys /sys ro" "  mount     stormcosrel /etc/stormcos/release ro rslave" \
                    "  mount     stormcertdata /data/stormcert ro" "  mount     stormcertdata /etc/stormcert ro"; do
            grep -qxF "$want" <<< "$ss" || fail "sectionsystems: unit lacks '$want' (#227)"
        done
        grep -q '^echo "@@SHIPS_WITH stormpump .*stormlb@>=golden-stormlb-2d03e5032e58' "$(cd "$(dirname "$0")/.." && pwd)/build-goldens.sh" \
            || fail "sectionsystems: stormpump does not ship with a stormlb off :9103 (#227, stormlb#30)"
        echo "   sectionsystems: started on every node; host net + pid, engine token, /dev, /sys ro, release, tier-0 ro; ships with stormlb >= 2d03e5032e58"
    fi
    # minismbd beside stormipmi on every SNO (#364), its state on its data.
    if ! case " $absent " in *" minismbd "*) true ;; *) false ;; esac && [ "$PROFILE" = sno ]; then
        grep -qE '^start +minismbd +roles=sno( after=rustkube-apiserver)?$' <<< "$svc" || fail "minismbd: not started on every SNO (#364)"
        awk '/^spec    minismbd/{f=1} f&&/^  argv/{exit} f' <<< "$svc" | grep -qxF '  mount     msmbdata /var/lib/minismbd' \
            || fail "minismbd: its data is not /var/lib/minismbd (#364)"
        echo "   minismbd: started on every SNO; state on its data volume"
    fi
    # stormoptions on the control plane (#346).
    if ! case " $absent " in *" stormoptions "*) true ;; *) false ;; esac; then
        grep -qE '^start +stormoptions +roles=sno,master( after=rustkube-apiserver)?$' <<< "$svc" || fail "stormoptions: not started on the control plane (#346)"
        so=$(awk '/^spec    stormoptions/{f=1} f&&/^  argv/{exit} f' <<< "$svc")
        for want in '  mount     stormcertdata /data/stormcert ro' '  mount     soptrel /etc/stormcos/release ro rslave'; do
            grep -qxF "$want" <<< "$so" || fail "stormoptions: unit lacks '$want' (#346)"
        done
        echo "   stormoptions: started on the control plane; tier-0 and the release ro"
    fi
    # Every start line names goldens this profile's image mounts (#77).
    spec=deploy/image.toml
    python3 deploy/test/check-boot-starts.py "$OUT/stormpump/etc/stormpump/boot.d" "$spec" \
        || fail "stormpump ($PROFILE): a start line names a golden $spec does not carry"
esac
case " $ONLY " in *" stormblock "*)
    # Every directory the 00-stormblock unit binds over exists in the image
    # (stormpump mounts only onto one that does, stormpump#102): /etc/stormcert
    # (#296) and /srv/registry (#373).
    for d in etc/stormcert srv/registry data dev run/stormblock; do
        [ -d "$OUT/stormblock/$d" ] || fail "stormblock: no /$d mount point in the image (#373, stormpump#102)"
    done
    # The erase word and boot-local's resets live in the engine (stormblock#788,
    # #291): it lays stormcert-data only and never names the CA escrow (#1726).
    ! grep -rqaF 'stormcert-escrow' "$OUT/stormblock" \
        || fail "stormblock: the engine names stormcert-escrow; the erase word and every reset path must not (#1726)"
    grep -qaF 'stormcert-data' "$OUT/stormblock/usr/bin/stormblock" \
        || fail "stormblock: the engine does not name stormcert-data, so this check no longer sees the erase word (#1726, stormblock#788)"
    echo "   stormblock: the erase word names stormcert-data; nothing names the CA escrow (#1726)"
    # A local boot keeps forwarding syslog (#1729, stormblock#804): /init's
    # logcast, this binary, takes the collector an install kept in system-data
    # when the boot itself names none. Without it a node booted from its own
    # disk sends only to the multicast group, which does not leave the subnet.
    grep -qaF 'the collector kept from the install' "$OUT/stormblock/usr/bin/stormblock" \
        || fail "stormblock: this engine does not keep the install's syslog collector, so a local boot forwards nothing (#1729, stormblock#804)"
    echo "   stormblock: logcast keeps the install's syslog collector for local boots (#1729, stormblock#804)"
    # The golden ships the crate's ship profile (#169): stormblock defines
    # [profile.dist] (stormblock#209), so its binary is the dist build,
    # byte for byte, not the thin-LTO release one.
    sbsrc="$WORK/src/stormblock"
    grep -q '^\[profile\.dist\]' "$sbsrc/Cargo.toml" || fail "stormblock: no [profile.dist] at this commit (#169's premise)"
    dist="$CARGO_TARGET_DIR/x86_64-unknown-linux-musl/dist/stormblock"
    [ -x "$dist" ] || fail "stormblock: no dist build at $dist (#169)"
    [ "$(golden_cat stormblock ./usr/bin/stormblock | sha256sum | cut -c1-64)" = "$(sha256sum < "$dist" | cut -c1-64)" ] \
        || fail "stormblock: the golden's binary is not the dist build (#169)"
    [ ! -e "$CARGO_TARGET_DIR/x86_64-unknown-linux-musl/release/stormblock" ] \
        || echo "   (a release-profile stormblock also exists in the target dir; the golden does not carry it)"
    echo "   stormblock: the golden carries target/…/dist/stormblock ($(stat -c %s "$dist") bytes)"
    # TLS on :9090 and the boot port (#374): the golden's own binary and config.
    golden_cat stormblock ./etc/stormblock/stormblock.toml > "$WORK/stormblock.toml"
    "$(dirname "$0")/engine-tls.sh" "$dist" "$WORK/stormblock.toml" || fail "stormblock: engine TLS (#374)"
;; esac
case " $ONLY " in *" passt "*)
    # pod:passt VMs (#565, stormvm#7): passt runs exactly as stormvm's helper
    # argv starts it, through the golden's own loader with only the golden's
    # libraries, and every file is traced to a signed Fedora package.
    P="$OUT/passt"
    [ -x "$P/usr/bin/passt" ] && [ -e "$P/lib64/ld-linux-x86-64.so.2" ] || fail "passt: no usr/bin/passt or lib64/ld-linux-x86-64.so.2 (#565)"
    # On an AVX2 CPU passt first says it can't re-exec <loader>.avx2 and runs
    # the portable build: that line is expected, the version line is the test.
    for b in passt passt.avx2; do
        [ -x "$P/usr/bin/$b" ] || { [ "$b" = passt.avx2 ] && continue; }
        out=$(env -i "$P/lib64/ld-linux-x86-64.so.2" --library-path "$P/lib64" "$P/usr/bin/$b" --version 2>&1) \
            || fail "passt: $b does not run through its own loader: $out (#565)"
        grep -q '^passt ' <<< "$out" || fail "passt: $b --version said '$out' (#565)"
    done
    pv=$(grep '^passt ' <<< "$out" | head -1)
    [ -s "$P/share/passt-rpms.tsv" ] && grep -q '^passt-' "$P/share/passt-rpms.tsv" || fail "passt: no share/passt-rpms.tsv trace (#447)"
    echo "   passt: $pv through /pallets/passt's own loader; $(ls "$P/lib64" | tr '\n' ' ')$(grep -vc '^#' "$P/share/passt-rpms.tsv") signed package(s)"
    ;;
esac
case " $ONLY " in *" kernel-rpms "*)
    # The kernel's signed RPMs, kept (#578): <nvr>/kernel the three kernel
    # packages, <nvr>/firmware the release's firmware, SHA256SUMS true, every
    # RPM signed by its release's Fedora key. KRPMS_KEEP=<dir> copies it out,
    # so a second run can take it as $STAGE_IN/kernel-rpms (no network).
    K="$OUT/kernel-rpms"; nvr=$(cd "$K" 2>/dev/null && ls | head -1)
    [ -n "$nvr" ] && [ "$(ls "$K/$nvr/kernel"/*.rpm 2>/dev/null | wc -l)" = 4 ] || fail "kernel-rpms: not exactly 4 kernel RPMs (#578; kernel-modules-internal since #850)"
    ls "$K/$nvr/kernel"/kernel-modules-internal-"$nvr".*.rpm >/dev/null 2>&1 || fail "kernel-rpms: no kernel-modules-internal (#850)"
    [ -n "$(ls "$K/$nvr/firmware"/*.rpm 2>/dev/null)" ] || fail "kernel-rpms: no firmware RPMs (#578)"
    ( cd "$K/$nvr" && sha256sum -c --quiet SHA256SUMS ) || fail "kernel-rpms: SHA256SUMS does not match (#578)"
    _fc=$(sed -n 's/.*\.fc\([0-9][0-9]*\).*/\1/p' <<< "$nvr")
    _kd=$(mktemp -d); rpmkeys --dbpath "$_kd" --import "/etc/pki/rpm-gpg/RPM-GPG-KEY-fedora-$_fc-$(uname -m)"
    ! rpmkeys --dbpath "$_kd" -K "$K/$nvr"/kernel/*.rpm "$K/$nvr"/firmware/*.rpm | grep -v "digests signatures OK" | grep . \
        || fail "kernel-rpms: an RPM is not signed by fedora $_fc's key (#578)"
    rm -rf "$_kd"
    echo "   kernel-rpms: $nvr, $(ls "$K/$nvr/kernel" | wc -l) kernel + $(ls "$K/$nvr/firmware" | wc -l) firmware RPMs, all signed; $(sed -n 2p "$K/$nvr/SOURCE")"
    if [ -n "${KRPMS_KEEP:-}" ]; then rm -rf "$KRPMS_KEEP"; mkdir -p "$KRPMS_KEEP"; cp -a "$K/." "$KRPMS_KEEP/"; fi
    ;;
esac
if [[ " $ONLY " == *" modules "* && " $ONLY " == *" stormpump "* ]]; then
    # Every name stormpump loads at boot is a module the release's kernel has,
    # or built in (#589): an unknown one is a console line on every boot.
    kv=$(cd "$OUT/modules/lib/modules" 2>/dev/null && ls | head -1)
    md="$OUT/modules/lib/modules/$kv"
    miss=$(golden_cat stormpump ./etc/modules-load.d/stormcos.conf | grep -v '^#' | grep . | while read -r m; do
        n=$(echo "$m" | tr '-' '_')
        grep -qE "/$(echo "$n" | sed 's/_/[_-]/g')\.ko(\.xz|\.zst)?:" "$md/modules.dep" \
            || grep -qE "/$(echo "$n" | sed 's/_/[_-]/g')\.ko$" "$md/modules.builtin" || echo "$m"
    done)
    [ -z "$miss" ] || fail "modules-load.d names modules the kernel neither has nor builds in: $miss (#589)"
    echo "   modules-load.d: every name a module or built in for $kv"
fi
case " $ONLY " in *" modules "*)
    # The kernel's modules (#199): depmod's tables, and the drivers the fleet
    # needs by name, e.g. the ConnectX-3's mlx4_en (#211).
    ml=$(listing modules)
    # At the exact path stormcentral's initramfs build reads (#246): the tree
    # under lib/modules/<kver>, its kernel/ directory and depmod's tables
    # beside it. A modules.dep anywhere else (usr/lib/modules) does not count.
    kv=$(cd "$OUT/modules/lib/modules" 2>/dev/null && ls | head -1)
    echo "   modules: modules.dep found at: $(grep -oE '\./[^ ]*/modules\.dep$' <<< "$ml" | tr '\n' ' ')"
    [ -d "$OUT/modules/lib/modules/$kv/kernel" ] || fail "modules: no lib/modules/$kv/kernel (#246)"
    [ ! -e "$OUT/modules/lib/modules/$kv/System.map" ] || fail "modules: System.map is carried (#824)"
    [ ! -e "$OUT/modules/lib/modules/$kv/vmlinuz" ] || fail "modules: vmlinuz is carried twice, beside the boot blob (#824)"
    for f in modules.dep modules.dep.bin modules.alias; do
        [ -s "$OUT/modules/lib/modules/$kv/$f" ] || fail "modules: no lib/modules/$kv/$f (#246): the initramfs cannot close its driver set"
    done
    grep -qE '/mlx4_en\.ko(\.xz|\.zst)?$' <<< "$ml" || fail "modules: no mlx4_en (#211)"
    if [ "${GOLDEN_ARCH:-x86_64}" = aarch64 ] || [ "${GOLDEN_ARCH:-}" = arm64 ]; then
        # An aarch64 kernel set (#666): every module of every set an aarch64
        # ELF (e_machine 183), as the platform checks before it seals; the
        # O6N's NIC driver and SoC mailbox in the core; rtl_nic's firmware.
        python3 - "$OUT" << 'PY' || fail "modules: not every module is aarch64 (#666)"
import lzma, os, sys
out = sys.argv[1]; n = 0; bad = []
for g in ("modules", "gpu", "misc"):
    for root, _, files in os.walk(os.path.join(out, g)):
        for f in files:
            if not (f.endswith(".ko") or f.endswith(".ko.xz")):
                continue
            p = os.path.join(root, f)
            with open(p, "rb") as fh:
                head = lzma.open(fh).read(20) if f.endswith(".xz") else fh.read(20)
            n += 1
            if head[:4] != b"\x7fELF" or int.from_bytes(head[18:20], "little") != 183:
                bad.append(p)
if bad:
    print(f"   {len(bad)} of {n} modules are not aarch64, e.g. {bad[:3]}"); sys.exit(1)
print(f"   modules: all {n} modules in modules/gpu/misc are aarch64 ELF")
PY
        for m in drivers/net/ethernet/realtek/r8169 drivers/mailbox/cix-mailbox drivers/nvme/host/nvme-tcp; do
            grep -qE " \./lib/modules/$kv/kernel/$m\.ko(\.xz|\.zst)?$" <<< "$ml" || fail "modules: no kernel/$m in the core golden (#666)"
        done
        grep -qE 'rtl_nic/rtl8125[^ ]*$' <<< "$ml" || fail "modules: no rtl_nic/rtl8125* firmware (#666: the O6N's NICs)"
        echo "   modules: aarch64: r8169, cix-mailbox, nvme-tcp in the core; rtl_nic/rtl8125 firmware; $kv"
    fi
    # The NFSv4.1 client and kernel TLS for shared claims (#519), in the core,
    # not an optional set: kernel/fs/nfs, kernel/net/sunrpc, kernel/net/tls.
    for m in fs/nfs/nfs fs/nfs/nfsv4 net/sunrpc/sunrpc net/tls/tls; do
        grep -qE " \./lib/modules/$kv/kernel/$m\.ko(\.xz|\.zst)?$" <<< "$ml" \
            || fail "modules: no kernel/$m in the core golden (#519)"
    done
    # RoCE on the ConnectX-3 (#914), in the core: the softdep loads these.
    for m in drivers/infiniband/hw/mlx4/mlx4_ib drivers/infiniband/core/ib_uverbs drivers/infiniband/core/rdma_ucm drivers/infiniband/core/rdma_cm drivers/infiniband/core/ib_core; do
        grep -qE " \./lib/modules/$kv/kernel/$m\.ko(\.xz|\.zst)?$" <<< "$ml" \
            || fail "modules: no kernel/$m in the core golden (#914)"
    done
    echo "   modules: RoCE verbs in the core (mlx4_ib, ib_uverbs, rdma_ucm, rdma_cm, ib_core)"
    # forge1's ConnectX-4 Lx (#958): mlx5_core in the core, so the port exists
    # for stormpump's FEC pin on every node that has the card.
    grep -qE " \./lib/modules/$kv/kernel/drivers/net/ethernet/mellanox/mlx5/core/mlx5_core\.ko(\.xz|\.zst)?$" <<< "$ml" \
        || fail "modules: no mlx5_core in the core golden (#958)"
    echo "   modules: mlx5_core in the core (#958)"
    # End-to-end PI (#1016): the tri-mode HBA driver in the core, and the two
    # parameters modprobe.d sets exist in this kernel's mpi3mr (a wrong name is
    # refused by the kernel at load and the HBA would not come up).
    mp=$(grep -oE " \./lib/modules/$kv/kernel/drivers/scsi/mpi3mr/mpi3mr\.ko(\.xz|\.zst)?$" <<< "$ml" | head -1) \
        || fail "modules: no mpi3mr in the core golden (#1016)"
    mparm=$(modinfo -F parm "$OUT/modules/${mp# ./}" 2>/dev/null) || fail "modules: modinfo cannot read mpi3mr (#1016)"
    for p in prot_mask prot_guard_mask; do
        grep -q "^$p:" <<< "$mparm" || fail "modules: mpi3mr has no $p parameter (#1016): $mparm"
    done
    echo "   modules: mpi3mr in the core with prot_mask and prot_guard_mask (#1016)"
    # scsi_debug (#850), from kernel-modules-internal, for stormraid's real-kernel
    # tests; in modules.dep, so the kernel's own tables know it.
    sd=$(grep -oE " \./lib/modules/$kv/kernel/drivers/scsi/scsi_debug\.ko(\.xz|\.zst)?$" <<< "$ml" | head -1) \
        || fail "modules: no scsi_debug in the core golden (#850)"
    modinfo -F parm "$OUT/modules/${sd# ./}" 2>/dev/null | grep -q '^dif:' || fail "modules: scsi_debug has no dif parameter (#850)"
    grep -q 'kernel/drivers/scsi/scsi_debug\.ko' "$OUT/modules/lib/modules/$kv/modules.dep" || fail "modules: scsi_debug is not in modules.dep (#850)"
    # SCTP (#1512, flowsdn#457): carried in the core, from kernel-modules-extra.
    grep -q 'kernel/net/sctp/sctp\.ko' "$OUT/modules/lib/modules/$kv/modules.dep" || fail "modules: sctp is not in modules.dep (#1512)"
    ls "$OUT"/modules/lib/modules/"$kv"/kernel/net/sctp/sctp.ko* > /dev/null 2>&1 || fail "modules: no kernel/net/sctp/sctp.ko (#1512)"
    # And the socket's alias maps to it, which is what loads it on first use.
    grep -Eq '^alias net-pf-(2|10)-proto-132 sctp$' "$OUT/modules/lib/modules/$kv/modules.alias" || fail "modules: no net-pf-*-proto-132 alias for sctp (#1512)"
    echo "   modules: sctp in the core, from kernel-modules-extra, with its socket alias (#1512)"
    echo "   modules: scsi_debug in the core, with dif (#850)"
    # NFSv4.1, which nextnfs serves: its session code is in nfsv4.ko (the 7.2
    # kernels have no CONFIG_NFS_V4_1 to check).
    python3 - "$OUT/modules/lib/modules/$kv/kernel/fs/nfs" << 'PY' || fail "modules: nfsv4.ko has no NFSv4.1 session code (#519)"
import glob, lzma, sys
f = (glob.glob(sys.argv[1] + "/nfsv4.ko*") or [""])[0]
raw = open(f, "rb").read()
if f.endswith(".xz"):
    raw = lzma.decompress(raw)
elif f.endswith(".zst"):
    import subprocess
    raw = subprocess.run(["zstd", "-dc", f], capture_output=True, check=True).stdout
assert b"nfs41_" in raw, f
print(f"   modules: {f.rsplit('/', 1)[1]} carries NFSv4.1 (nfs41_ session code)")
PY
    # Firmware from Fedora's signed packages, never the build host's (#465):
    # the package list, every entry signed, and NIC firmware in the core
    # (tigon: the tg3 ports on the Dell; bnx2x: Broadcom 10G).
    fwt="$OUT/modules/lib/firmware/.fedora-packages.tsv"
    [ -s "$fwt" ] || fail "modules: no lib/firmware/.fedora-packages.tsv: firmware not from fetched packages (#465)"
    grep -v '^#' "$fwt" | awk -F'\t' '$3 == "" || $3 ~ /none/' | grep -q . && fail "modules: an unsigned package in .fedora-packages.tsv (#465)"
    grep -v '^#' "$fwt" | awk -F'\t' '$6 !~ /^[0-9a-f]{64}$/' | grep -q . && fail "modules: a package without its .rpm sha256 (#447)"
    [ "$(grep -c '^kernel'"$(printf '\t')"'kernel-' "$fwt")" -ge 3 ] || fail "modules: the kernel's own RPMs are not in .fedora-packages.tsv (#447)"
    [ -d "$OUT/modules/lib/firmware/tigon" ] || [ -d "$OUT/modules/lib/firmware/bnx2x" ] \
        || fail "modules: no NIC firmware (tigon/bnx2x) in the core golden (#465)"
    # Not the fleet's hardware, so in the optional images, not the core (#465).
    for d in qcom mellanox dpaa2 netronome nxp liquidio vxge rtl_bt ti atmel; do
        [ -e "$OUT/modules/lib/firmware/$d" ] && [ ! -L "$OUT/modules/lib/firmware/$d" ] \
            && fail "modules: firmware/$d is in the core, not the misc image (#465)"
    done
    echo "   modules: firmware $(du -sh "$OUT/modules/lib/firmware" | cut -f1) from $(grep -c '^firmware' "$fwt") signed fedora packages, kernel $(grep '^kernel' "$fwt" | cut -f2 | grep '^kernel-core' )"
    # The split (#254): the core has no GPU, wireless, sound or media drivers,
    # keeps what a server's console needs, and loads on its own: every
    # dependency of a core module is in the core. The optional sets are links.
    OUTD="$OUT" KV="$kv" python3 - << 'PY' || fail "modules: the split is not self-contained (#254)"
import os, re, sys
out, kv = os.environ["OUTD"], os.environ["KV"]
core = os.path.join(out, "modules/lib/modules", kv)
bad = []
for line in open(os.path.join(core, "modules.dep")):
    mod, _, rest = line.partition(":")
    # An AI server carries gpu without wireless: gpu may need only the core.
    if mod.startswith("extra/gpu/"):
        bad += [f"{mod} needs {d}" for d in rest.split() if d.startswith("extra/wireless/")]
    if mod.startswith("extra/"):
        continue
    if not os.path.exists(os.path.join(core, mod)):
        bad.append(f"{mod} missing")
    bad += [f"{mod} needs {d}" for d in rest.split() if d.startswith("extra/")]
names = {re.sub(r"\.ko(\.xz|\.zst)?$", "", os.path.basename(l.split(":")[0]))
         for l in open(os.path.join(core, "modules.dep")) if not l.startswith("extra/")}
# #824: sensors, touchscreens, USB gadget, DSA, CAN and kheaders went to misc.
for gone in ("amdgpu", "i915", "iwlwifi", "snd-hda-intel", "kheaders", "industrialio", "can", "dsa_core", "libcomposite"):
    if gone in names: bad.append(f"{gone} is still in the core")
for kept in ("ast", "mgag200", "mlx4_en"):
    if kept not in names: bad.append(f"{kept} left the core")
for s, tgt in (("gpu", "/usr/lib/kernel-gpu/modules"), ("wireless", "/usr/lib/kernel-wireless/modules")):
    p = os.path.join(core, "extra", s)
    if not (os.path.islink(p) and os.readlink(p) == tgt): bad.append(f"extra/{s} is not a link to {tgt}")
fw = os.path.join(out, "modules/lib/firmware/amdgpu")
if os.path.lexists(fw) and os.readlink(fw) != "/usr/lib/kernel-gpu/firmware/amdgpu":
    bad.append("firmware/amdgpu does not point into the gpu image")
for b in bad[:20]: print("     ", b)
sys.exit(1 if bad else 0)
PY
    echo "   modules: core $(du -sh --exclude=extra "$OUT/modules/lib/modules/$kv" | cut -f1), firmware $(du -sh "$OUT/modules/lib/firmware" | cut -f1)"
    echo "   modules: $(grep -cE '\.ko(\.xz|\.zst)?$' <<< "$ml") modules, $(grep -oE 'lib/modules/[^/]+' <<< "$ml" | head -1)"
esac
case " $ONLY " in *" gpu "*)
    find "$OUT/gpu/modules" -name 'amdgpu.ko*' | grep -q . || fail "gpu: no amdgpu module (#254)"
    [ -d "$OUT/gpu/firmware/amdgpu" ] || [ -d "$OUT/gpu/firmware/i915" ] || fail "gpu: no GPU firmware (#254)"
    echo "   gpu: $(find "$OUT/gpu/modules" -name '*.ko*' | wc -l) modules, $(du -sh "$OUT/gpu" | cut -f1)"
esac
case " $ONLY " in *" misc "*)
    find "$OUT/misc/modules" -name 'iwlwifi.ko*' | grep -q . || fail "misc: no iwlwifi module (#254)"
    echo "   misc: $(find "$OUT/misc/modules" -name '*.ko*' | wc -l) modules, $(du -sh "$OUT/misc" | cut -f1)"
esac
case " $ONLY " in *" fedora "*)
    l=$(listing fedora)
    grep -q ' ./etc/profile.d/sc.sh$' <<< "$l" || fail "fedora: no sc.sh"
    grep -q ' ./usr/local/bin/sc$' <<< "$l" || fail "fedora: no sc"
    for alias in oc kubectl; do
        [ "$(readlink "$OUT/fedora/usr/local/bin/$alias")" = sc ] || fail "fedora: /usr/local/bin/$alias is not a link to sc (#1025)"
    done
    echo "   fedora: oc and kubectl -> sc (#1025)"
    # The engine, registry and stormdrive CLIs are the node's own images (#823):
    # links into mounts, never copies, and every unit a person types into
    # binds them.
    for t in stormblock:/opt/stormcos/cli/stormblock/usr/bin/stormblock sbregistry:/opt/stormcos/cli/registry/usr/bin/registry stormdrive:/opt/stormcos/cli/stormdrive/usr/sbin/stormdrive; do
        [ "$(readlink "$OUT/fedora/usr/local/bin/${t%%:*}")" = "${t#*:}" ] || fail "fedora: /usr/local/bin/${t%%:*} is not a link to ${t#*:} (#823)"
        d=${t#*:}; d=${d%/usr/*}
        [ -d "$OUT/fedora$d" ] || fail "fedora: no mount point $d (#823)"
    done
    for f in oui.txt iab.txt; do [ ! -e "$OUT/fedora/usr/share/hwdata/$f" ] || fail "fedora: hwdata/$f is carried (#823)"; done
    [ -e "$OUT/fedora/usr/share/hwdata/pci.ids" ] || fail "fedora: hwdata/pci.ids is gone; lspci needs it (#823)"
    echo "   fedora: stormblock, sbregistry, stormdrive -> the node's images; hwdata without oui/iab ($(du -sh "$OUT/fedora" | cut -f1)) (#823)"
    # No host key in a golden (#1485): every node would share it.
    ! ls "$OUT"/fedora/etc/ssh/ssh_host_* > /dev/null 2>&1 || fail "fedora: carries ssh host keys: $(ls "$OUT"/fedora/etc/ssh/ssh_host_* | tr '\n' ' ') (#1485)"
    echo "   fedora: no ssh host keys in the golden; each node makes its own (#1485)"
    golden_cat fedora ./etc/ssh/sshd_config.d/10-stormcos.conf \
        | grep -qx 'AuthorizedKeysFile /etc/ssh/stormcos_authorized_keys /state/config/ssh/authorized_keys' \
        || fail "fedora: sshd does not read the install-config's keys (#256)"
    # The image's own modes and owners survive a build with no root.
    grep -qE '^dr-xr-x--- 0/0 \./root$' <<< "$l" || fail "fedora: /root is not 0550 root: $(grep ' ./root$' <<< "$l")"
    grep -qE '^---------- 0/0 \./etc/shadow$' <<< "$l" || fail "fedora: /etc/shadow is not 0000 root"
    golden_cat fedora ./root/.ssh/authorized_keys | grep -q stage-test || fail "fedora: keys not baked"
    golden_cat fedora ./etc/shadow | grep -q '^root:\*:' || fail "fedora: root is still locked"
    # #521: sshd is its own boot.d unit; console-login starts one only for a
    # stormpump that has none. The reporter is bound in at /mnt, and runs
    # bash, ssh-keygen, sshd -T and curl from this root.
    golden_cat fedora ./usr/local/bin/console-login | grep -v '^ *#' | grep -q 'sshd' \
        && fail "fedora: console-login starts an sshd beside the sshd unit (#547)"
    grep -qE '^d.* \./mnt$' <<< "$l" || fail "fedora: no /mnt for the ssh-keys reporter (#521)"
    for b in bash ssh-keygen sshd curl awk; do
        grep -qE " \./usr/s?bin/$b( -> .*)?$" <<< "$l" || fail "fedora: no $b for the ssh-keys reporter (#521)"
    done
    echo "   fedora: sshd reads both key files; console-login defers to the sshd unit; reporter's tools present"
esac
case " $ONLY " in *" fedora-base "*)
    # What fedora clones (#521): sshd reads both key files, console-login
    # defers to the sshd unit, and the reporter's /mnt and tools are there.
    # The harness stages fedora-base; fedora itself needs the platform.
    l=$(listing fedora-base)
    golden_cat fedora-base ./etc/ssh/sshd_config.d/10-stormcos.conf \
        | grep -qx 'AuthorizedKeysFile /etc/ssh/stormcos_authorized_keys /state/config/ssh/authorized_keys' \
        || fail "fedora-base: sshd does not read the install-config's keys (#256)"
    golden_cat fedora-base ./etc/ssh/sshd_config.d/10-stormcos.conf | grep -q '^UsePAM' \
        && fail "fedora-base: UsePAM in 10-stormcos.conf, warned on every login (#549)"
    golden_cat fedora-base ./root/.ssh/authorized_keys | grep -q stage-test || fail "fedora-base: keys not baked"
    golden_cat fedora-base ./etc/ssh/stormcos_authorized_keys | grep -q stage-test \
        || fail "fedora-base: keys not baked outside /root, which is kept data (#968)"
    # The control container (#968): its tools, no package manager, no docs,
    # its kept /maint, and its size.
    for b in python3 smartctl nvme ipmitool lsscsi sg_inq sg_map lsusb lspci mstflint mstfwmanager \
             mstconfig modprobe lsmod modinfo ethtool xz; do
        grep -qE " \./usr/s?bin/$b( -> .*)?$" <<< "$l" || fail "fedora-base: no $b in the control container (#968)"
    done
    for b in dnf dnf5 yum microdnf; do
        if grep -qE " \./usr/s?bin/$b( -> .*)?$" <<< "$l"; then fail "fedora-base: $b is in the control container (#968)"; fi
    done
    grep -qE '^d.* \./maint$' <<< "$l" || fail "fedora-base: no /maint (#968)"
    # The directories are gone, and find says so: counted, not fatal (set -e, pipefail).
    _docs=$( (find "$OUT/fedora-base/usr/share/doc" "$OUT/fedora-base/usr/share/man" -type f 2>/dev/null || true) | wc -l)
    [ "$_docs" = 0 ] || fail "fedora-base: $_docs files of docs and manuals (#968)"
    _loc=$( (find "$OUT/fedora-base/usr/share/locale" -name '*.mo' 2>/dev/null || true) | wc -l)
    [ "$_loc" = 0 ] || fail "fedora-base: $_loc translations (#968)"
    [ -d "$OUT/fedora-base/usr/share/licenses" ] || fail "fedora-base: the packages' licences were stripped (#968)"
    chroot "$OUT/fedora-base" /usr/bin/python3 -c 'print(1)' | grep -qx 1 || fail "fedora-base: python3 does not run in its own root (#968)"
    # 326 MiB before #968 (the old list with dnf5, docs and locales, measured
    # on a build VM). The contract's target is under half (163). The list as
    # asked measures 226: python3 ~30, mstflint ~45 (31 of it register
    # databases), systemd + glib2 ~25 that ktls-utils (tlshd) pulls in, and
    # hwdata ~11. Accepted (master, 2026-11-16: nothing the contract names is
    # cut); 240 guards against growth, and the recipe prints the five largest
    # packages at every build.
    _mib=$(du -sm "$OUT/fedora-base" | cut -f1)
    # Inodes (#916): this harness writes a directory, which has no inode
    # limit, and the platform's volume has one inode per 16 KiB of the size
    # the recipe asks for. What has to fit is not the finished tree (about
    # 5700 files) but rpm's check before installing, which counts every
    # package's files before the stripping: about 34500 on Fedora 45 (the
    # platform's stage at 384M: 32768 inodes, "needs 1687 more"). 40000 floor.
    _req=$(sed -n 's/^MNT=$(mkfs_golden fedora-base \([0-9]*\)M ro)$/\1/p' deploy/build-goldens.sh)
    _files=$(find "$OUT/fedora-base" -xdev | wc -l)
    [ -n "$_req" ] || fail "fedora-base: cannot read its size from build-goldens.sh"
    [ $(( _req * 64 )) -ge 40000 ] \
        || fail "fedora-base: ${_req}M gives $(( _req * 64 )) inodes on the platform; rpm wants about 34500 (#916)"
    echo "   fedora-base: ${_req}M, $(( _req * 64 )) inodes on the platform (rpm's check wants ~34500); $_files files once stripped"
    if [ "$_mib" -ge "${CONTROL_MAX_MIB:-240}" ]; then
        echo "   fedora-base: the largest paths:"
        # head closes the pipe early: SIGPIPE upstream, not a failure here.
        (cd "$OUT/fedora-base" && du -xm --max-depth=4 usr var etc 2>/dev/null | sort -rn | head -40 | sed 's/^/     /') || true
        fail "fedora-base: $_mib MiB, over ${CONTROL_MAX_MIB:-240} (326 before #968)"
    fi
    echo "   fedora-base: the control container, $_mib MiB (was 326), tools present, no dnf, no docs"
    golden_cat fedora-base ./usr/local/bin/console-login | grep -v '^ *#' | grep -q 'sshd' \
        && fail "fedora-base: console-login starts an sshd beside the sshd unit (#547)"
    grep -qE '^d.* \./mnt$' <<< "$l" || fail "fedora-base: no /mnt for the ssh-keys reporter (#521)"
    # Fedora merges /usr/sbin into /usr/bin (sbin is a link to bin since F42),
    # so each tool is looked for in either.
    for b in bash ssh-keygen sshd curl awk; do
        grep -qE " \./usr/s?bin/$b( -> .*)?$" <<< "$l" || fail "fedora-base: no $b for the ssh-keys reporter (#521)"
    done
    grep -qE " \./usr/sbin( -> bin)?$| \./usr/sbin/sshd( -> .*)?$" <<< "$l" || fail "fedora-base: /usr/sbin/sshd does not resolve (#521)"
    grep -qE " \./usr/s?bin/tlshd( -> .*)?$" <<< "$l" || fail "fedora-base: no tlshd (ktls-utils) for RPC-over-TLS (#519)"
    golden_cat fedora-base ./etc/tlshd.conf | grep -qx 'x509.truststore=/data/stormcert/ca.crt' \
        || fail "fedora-base: tlshd does not trust the node CA (#519)"
    echo "   fedora-base: sshd reads both key files; console-login defers to the sshd unit; reporter's tools present"
esac
case " $ONLY " in *" control-data "*)
    l=$(listing control-data)
    grep -qE '^drwx------ .* \./root$' <<< "$l" || fail "control-data: no 0700 /root (#968)"
    grep -qE '^d.* \./maint$' <<< "$l" || fail "control-data: no /maint (#968)"
    echo "   control-data: /root (0700) and /maint"
esac
case " $ONLY " in *" flowsdn "*)
    # The CNI plugin stays static musl: it links no TLS (#171).
    f="$OUT/flowsdn/opt/cni/bin/flowsdn"
    [ -x "$f" ] || fail "flowsdn: no executable opt/cni/bin/flowsdn"
    python3 -c 'import sys; d=open(sys.argv[1],"rb").read(4096); sys.exit(1 if b"ld-linux" in d or b"ld-musl" in d else 0)' "$f" \
        || fail "flowsdn: the CNI plugin is dynamically linked (#171)"
    # The Kubernetes agent is GNU/glibc with Fedora's OpenSSL, so it must start
    # inside the golden's own root with only what the golden carries (#171).
    if [ -s "$OUT/flowsdn/usr/share/flowsdn/runtime-rpms.txt" ]; then
        v=$(chroot "$OUT/flowsdn" /flowsdn-agent --version 2>&1) || fail "flowsdn: the agent does not start in its own root: $v"
        n=$(chroot "$OUT/flowsdn" /usr/sbin/nft --version 2>&1) || fail "flowsdn: nft does not start in its own root: $n"
        [ -f "$OUT/flowsdn/etc/pki/tls/openssl.cnf" ] && [ -s "$OUT/flowsdn/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem" ] \
            || fail "flowsdn: no OpenSSL config or CA trust in the golden (#171)"
        # One copy of libssl/libcrypto (#825): lib64 a link, .so.3 a link to the
        # one real file each.
        [ -L "$OUT/flowsdn/lib64" ] || fail "flowsdn: lib64 is a directory, not a link to usr/lib64 (#825)"
        for l in libssl libcrypto; do
            nreal=$(find "$OUT/flowsdn" -name "$l.so.3*" -type f | wc -l)
            [ "$nreal" = 1 ] || fail "flowsdn: $nreal real copies of $l.so.3 (#825): $(find "$OUT/flowsdn" -name "$l.so.3*" -type f | tr '\n' ' ')"
        done
        echo "   flowsdn: agent in its own root: $v; $n; runtime from $(cut -f2 "$OUT/flowsdn/usr/share/flowsdn/runtime-rpms.txt" | sort -u | tr '\n' ' ')"
    else
        python3 -c 'import sys; d=open(sys.argv[1],"rb").read(4096); sys.exit(1 if b"ld-linux" in d else 0)' "$OUT/flowsdn/flowsdn-agent" \
            || fail "flowsdn: a dynamic agent with no runtime in the golden (#171)"
    fi
    # flowsdn's own manifests ride in its golden (#264): the agent DaemonSet,
    # and the config with egress: stack (Services through the host, #265).
    fm="$OUT/flowsdn/manifests/flowsdn.yaml"
    grep -q '^kind: DaemonSet' "$fm" && grep -q '"egress": "stack"' "$fm" \
        || fail "flowsdn: no manifests/flowsdn.yaml with the agent DaemonSet and egress: stack (#264)"
    echo "   flowsdn: manifests/flowsdn.yaml, $(grep -c '^kind:' "$fm") objects"
esac
# Upstream's release binary as pinned (#447): static, the pinned version, the
# pinned sha256, and provenance naming tag, commit and sha256.
case " $ONLY " in *" cloud-hypervisor "*)
    read -r _tag _commit _url _sha _ <<< "$(awk '!/^#/ && $1 == "cloud-hypervisor" { print $2, $3, $4, $5, $6 }' deploy/upstream-pins.txt)"
    b="$OUT/cloud-hypervisor/cloud-hypervisor"
    [ -x "$b" ] || fail "cloud-hypervisor: no binary in the golden"
    [ "$(sha256sum "$b" | cut -d' ' -f1)" = "$_sha" ] || fail "cloud-hypervisor: binary is not the pinned asset $_sha"
    grep -q "cloud-hypervisor@$_commit ($_tag" "$OUT/cloud-hypervisor/PROVENANCE" 2>/dev/null || fail "cloud-hypervisor: no PROVENANCE in the golden (#447)"
    # Its UEFI firmware (#930), as pinned, where stormvm's --kernel names it.
    read -r _ftag _fcommit _ _fsha _ <<< "$(awk '!/^#/ && $1 == "cloud-hypervisor-firmware" { print $2, $3, $4, $5, $6 }' deploy/upstream-pins.txt)"
    _fw="$OUT/cloud-hypervisor/CLOUDHV.fd"
    [ -f "$_fw" ] || fail "cloud-hypervisor: no CLOUDHV.fd in the golden; UEFI guests cannot boot (#930)"
    [ "$(sha256sum "$_fw" | cut -d' ' -f1)" = "$_fsha" ] || fail "cloud-hypervisor: CLOUDHV.fd is not the pinned $_fsha (#930)"
    grep -q "cloud-hypervisor-firmware@$_fcommit ($_ftag" "$OUT/cloud-hypervisor/PROVENANCE" || fail "cloud-hypervisor: CLOUDHV.fd has no provenance line (#930)"
    echo "   cloud-hypervisor: CLOUDHV.fd $_ftag, the pinned sha256, beside the binary (#930)"
    file "$b" | grep -q 'statically linked\|static-pie linked' || fail "cloud-hypervisor: not static: $(file "$b")"
    v=$("$b" --version 2>&1 | head -1)
    grep -q "${_tag#v}" <<< "$v" || fail "cloud-hypervisor: --version says '$v', pinned $_tag"
    _p=$(awk -F'\t' '$1=="golden" && $2=="cloud-hypervisor" {print $5}' "$STAGE/manifest.tsv")
    grep -q "cloud-hypervisor@$_commit ($_tag, .*sha256 $_sha" <<< "$_p" || fail "cloud-hypervisor: provenance '$_p' does not name tag, commit and sha256"
    # The row stormcentral's supply-chain gate reads (#447).
    grep -P "^source\tcloud-hypervisor\tupstream\t" "$STAGE/manifest.tsv" | grep -q "project=cloud-hypervisor;tag=$_tag;commit=$_commit;url=.*;sha256=$_sha" \
        || fail "cloud-hypervisor: no complete upstream source row for the gate (#447)"
    echo "   cloud-hypervisor: $_tag ($_commit), asset sha256 $_sha, '$v'"
esac
# qemu is Fedora's build, traced (#447): a package list in the golden, every
# package signed, and provenance naming the release and the qemu package.
case " $ONLY " in *" qemu "*)
    tsv="$OUT/qemu/share/qemu-rpms.tsv"
    [ -s "$tsv" ] || fail "qemu: no share/qemu-rpms.tsv (#447)"
    n=$(grep -vc '^#' "$tsv")
    grep -v '^#' "$tsv" | awk -F'\t' '$2 == "" || $2 == "(none)"' | grep -q . && fail "qemu: an unsigned package in qemu-rpms.tsv"
    _p=$(awk -F'\t' '$1=="golden" && $2=="qemu" {print $5}' "$STAGE/manifest.tsv")
    grep -qE '^fedora [0-9]+ qemu-system-x86-core-' <<< "$_p" || fail "qemu: provenance '$_p' does not name the Fedora release and package"
    # One fedora source row per package for the gate (#447): release, nvr, key,
    # koji and the .rpm's sha256, all present.
    rows=$(grep -cP "^source\tqemu\tfedora\t" "$STAGE/manifest.tsv")
    [ "$rows" = "$n" ] || fail "qemu: $rows fedora source rows for $n packages (#447)"
    grep -P "^source\tqemu\tfedora\t" "$STAGE/manifest.tsv" | cut -f4 \
        | grep -vE '^release=[0-9]+;nvr=[^;]+;key=[0-9a-f]+;koji=[^;]+;sha256=[0-9a-f]{64}$' | grep -q . \
        && fail "qemu: a fedora source row is incomplete (#447)"
    echo "   qemu: $_p; $n packages, all signed"
esac
case " $ONLY " in *" registry-data "*)
    # The node registry's blob store has room for real images (#122): a 4 GiB
    # blank, as kubelet-data, not the 64 MiB that refused every push.
    [ "$(cat "$STAGE/registry-data.size" 2>/dev/null)" = 4G ] \
        || fail "registry-data: staged at $(cat "$STAGE/registry-data.size" 2>/dev/null || echo ?), not 4G (#122)"
    echo "   registry-data: $(cat "$STAGE/registry-data.size"), $(du -sh "$OUT/registry-data" | cut -f1) used"
esac
case " $ONLY " in *" fips-base "*)
    [ -f "$OUT/fips-base/usr/lib64/ossl-modules/fips.so" ] || fail "fips-base: no ossl-modules/fips.so (#172)"
    [ -f "$OUT/fips-base/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem" ] || fail "fips-base: no CA trust (#172)"
    echo "   fips-base: $(du -sh "$OUT/fips-base" | cut -f1), fips.so present"
esac
case " $ONLY " in *" irondirectory "*)
    for b in iron-ldapd iron-kdcd iron-kdc-ctl iron-bootstrap fastetcd; do
        [ -x "$OUT/irondirectory/usr/bin/$b" ] || fail "irondirectory: no /usr/bin/$b (#172)"
    done
    [ -f "$OUT/irondirectory/etc/irondirectory/fips.cnf" ] || fail "irondirectory: no fips.cnf (#172)"
    cmp -s "$OUT/irondirectory/usr/bin/fastetcd" "$OUT/fastetcd/usr/bin/fastetcd" \
        || fail "irondirectory: /usr/bin/fastetcd is not the fastetcd golden's (#172)"
    # Every daemon's libraries resolve inside the root, by the root's own loader
    # (nothing is run): glibc and libcrypto from fips-base.
    for b in iron-ldapd iron-kdcd iron-kdc-ctl iron-bootstrap; do
        v=$(chroot "$OUT/irondirectory" /lib64/ld-linux-x86-64.so.2 --list "/usr/bin/$b" 2>&1) \
            && ! grep -q 'not found' <<< "$v" || fail "irondirectory: $b does not load in its root: $v"
    done
    grep -q libcrypto <<< "$v" || fail "irondirectory: the daemons do not link libcrypto"
    echo "   irondirectory: 4 daemons load in their root (libcrypto from fips-base); fastetcd is the golden's; $(du -sh "$OUT/irondirectory" | cut -f1)"
    # irondirectory's own acceptance test, when this box has its clients.
    if command -v ldapwhoami > /dev/null && command -v kinit > /dev/null; then
        ( cd "$IRONDIRECTORY_SRC" && bash test/golden-e2e.sh "$OUT/irondirectory" ) > "$WORK/iron-e2e.log" 2>&1 \
            && echo "   irondirectory: test/golden-e2e.sh PASS" \
            || fail "irondirectory: test/golden-e2e.sh failed: $(tail -n 5 "$WORK/iron-e2e.log")"
    else
        echo "   irondirectory: no ldapwhoami/kinit on this box; test/golden-e2e.sh not run"
    fi
esac
case " $ONLY " in *" rtbench "*)
    # The real-time measurement tools (#1477) run in their own root: cyclictest
    # measures (a short run, as a user; no SCHED_FIFO here), stress-ng loads.
    R="$OUT/rtbench"
    for b in cyclictest stress-ng; do [ -x "$R/usr/bin/$b" ] || fail "rtbench: no /usr/bin/$b (#1477)"; done
    ct=$(chroot "$R" /usr/bin/cyclictest -q -l 200 -i 1000 -t 1 2>&1) || ct=$(chroot "$R" /usr/bin/cyclictest --help 2>&1 | head -1)
    grep -qiE 'Max:|cyclictest' <<< "$ct" || fail "rtbench: cyclictest does not run in its root: $ct (#1477)"
    sn=$(chroot "$R" /usr/bin/stress-ng --cpu 1 --timeout 2s --metrics-brief 2>&1) || fail "rtbench: stress-ng does not run in its root: $sn (#1477)"
    [ -s "$R/usr/lib/sysimage/rpm/rpmdb.sqlite" ] || ls "$R"/var/lib/rpm/* > /dev/null 2>&1 || fail "rtbench: no rpm database, so no record of its packages (#1477)"
    echo "   rtbench: cyclictest and stress-ng run in their root ($(du -sh "$R" | cut -f1)); $(rpm --root "$R" -q realtime-tests stress-ng | tr '\n' ' ')"
esac
case " $ONLY " in *" cni-bin "*)
    # cni-bin carries upstream's static CNI plugins as pinned (#495, #447): the
    # ones a NAD names, all static, the provenance inside the golden; no copy at
    # boot, every install clones it.
    for b in bridge macvlan ipvlan vlan host-local static dhcp tuning; do
        f="$OUT/cni-bin/$b"
        [ -x "$f" ] || fail "cni-bin: no $b (#495)"
        ! file "$f" | grep -q 'dynamically linked' || fail "cni-bin: $b is dynamically linked (#495)"
    done
    grep -q '^cni-plugins@adc3e6b5b581638afbd194cf2e9319ecbb0151a1 (v1.9.1, ' "$OUT/cni-bin/.PROVENANCE" || fail "cni-bin: .PROVENANCE is not the pin (#495)"
    # Stripped (#825), and saying so in the provenance.
    ns=$(for f in "$OUT"/cni-bin/*; do file "$f"; done | grep -c 'not stripped\|with debug_info' || true)
    [ "$ns" = 0 ] || fail "cni-bin: $ns plugin(s) not stripped (#825)"
    grep -q 'stripped: strip --strip-all' "$OUT/cni-bin/.PROVENANCE" || fail "cni-bin: .PROVENANCE does not say it was stripped (#825)"
    echo "   cni-bin: $(ls "$OUT/cni-bin" | wc -l) static plugins, v1.9.1 as pinned, stripped ($(du -sh "$OUT/cni-bin" | cut -f1))"
esac
case " $ONLY " in *" fastetcd "*)
    # Metrics readable off the node (#242): the golden's own argv, run in a
    # network namespace of its own with the node's address on a dummy link.
    # /metrics answers on that address and on loopback (the node's own
    # scraper); the listener serves nothing but metrics.
    cfg=$(golden_cat fastetcd ./etc/stormd/config.toml)
    mapfile -t fe_args < <(CFG="$cfg" python3 -c '
import os, tomllib
for a in tomllib.loads(os.environ["CFG"])["process"][0]["args"]: print(a)')
    printf '%s\n' "${fe_args[@]}" | grep -qx 0.0.0.0:2381 || fail "fastetcd: no --listen-metrics-url 0.0.0.0:2381 (#242)"
    printf '%s\n' "${fe_args[@]}" | grep -qx -- --client-cert-auth || fail "fastetcd: no --client-cert-auth (#146)"
    # Peer mutual TLS (#350): https peer URLs and the four peer flags.
    for want in https://0.0.0.0:2380 'https://${NODE_IP}:2380' --peer-client-cert-auth /etc/stormcert/etcd-peer.crt /etc/stormcert/etcd-peer.key; do
        printf '%s\n' "${fe_args[@]}" | grep -qxF -- "$want" || fail "fastetcd: no $want (#350)"
    done
    # Mutual TLS on :2379 (#146), against a throwaway CA standing in for the
    # node's: the golden's argv with /etc/stormcert pointed at it.
    pki="$WORK/fe-pki"; mkdir -p "$pki"
    ( cd "$pki"
      openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout ca.key -out ca.crt -subj /CN=stage-node-ca -days 1 2>/dev/null
      openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout fastetcd.key -out fe.csr -subj /CN=fastetcd 2>/dev/null
      printf 'subjectAltName=IP:192.0.2.10,IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\n' > fe.ext
      openssl x509 -req -in fe.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out fastetcd.crt -days 1 -extfile fe.ext 2>/dev/null
      openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout client.key -out cl.csr -subj /CN=stage-client 2>/dev/null
      printf 'extendedKeyUsage=clientAuth\n' > cl.ext
      openssl x509 -req -in cl.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out client.crt -days 1 -extfile cl.ext 2>/dev/null
      openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout etcd-peer.key -out pe.csr -subj /CN=stage-node 2>/dev/null
      printf 'subjectAltName=IP:192.0.2.10,IP:127.0.0.1,DNS:stage-node,DNS:localhost\nextendedKeyUsage=serverAuth,clientAuth\n' > pe.ext
      openssl x509 -req -in pe.csr -CA ca.crt -CAkey ca.key -CAcreateserial -out etcd-peer.crt -days 1 -extfile pe.ext 2>/dev/null )
    ans=$(unshare -n -- bash -c '
        bin=$1 log=$2 dir=$3 pki=$4; shift 4
        mkdir -p "$dir"
        ip link set lo up
        ip link add n0 type dummy && ip addr add 192.0.2.10/32 dev n0 && ip link set n0 up
        args=(); for a in "$@"; do a=${a//\$\{NODE_IP\}/192.0.2.10}; a=${a/#\/etc\/stormcert/$pki}; [ "$a" = /data/fastetcd ] && a=$dir; args+=("$a"); done
        "$bin" "${args[@]}" > "$log" 2>&1 & pid=$!
        for i in $(seq 75); do
            m=$(curl -sf http://192.0.2.10:2381/metrics) && break; sleep 0.2
        done
        # Since fastetcd#176 (v1.36.1) :2381 answers while the member starts,
        # before :2379 listens: wait for /readyz, as the static pod does (#635).
        for i in $(seq 150); do
            curl -sf -o /dev/null http://192.0.2.10:2381/readyz && break; sleep 0.2
        done
        l=$(curl -sf http://127.0.0.1:2381/metrics | wc -l)
        api=$(curl -s -o /dev/null -w "%{http_code}" -X POST -d "{}" http://192.0.2.10:2381/v3/kv/range)
        # :2379: no plaintext, no answer without a client pair, an answer with one.
        plain=$(curl -s -o /dev/null -m 5 -w "%{http_code}" -X POST -d "{}" http://192.0.2.10:2379/v3/kv/range)
        nocert=$(curl -s -o /dev/null -m 5 -w "%{http_code}" --cacert "$pki/ca.crt" -X POST -d "{}" https://192.0.2.10:2379/v3/kv/range)
        cert=$(curl -s -o /dev/null -m 5 -w "%{http_code}" --cacert "$pki/ca.crt" --cert "$pki/client.crt" --key "$pki/client.key" -X POST -d "{\"key\":\"Zm9v\"}" https://192.0.2.10:2379/v3/kv/range)
        # :2380 (#350): no plaintext, no TLS handshake without a peer pair, one with it.
        pplain=$(curl -s -o /dev/null -m 5 -w "%{http_code}" http://192.0.2.10:2380/)
        pnocert=$(curl -s -o /dev/null -m 5 -w "%{http_code}" --cacert "$pki/ca.crt" https://192.0.2.10:2380/)
        pcert=$(curl -s -o /dev/null -m 5 -w "%{http_code}" --cacert "$pki/ca.crt" --cert "$pki/etcd-peer.crt" --key "$pki/etcd-peer.key" https://192.0.2.10:2380/)
        echo "$(wc -l <<< "$m") $l $api $plain $nocert $cert $pplain $pnocert $pcert"
        kill $pid 2>/dev/null; wait $pid 2>/dev/null' _ "$OUT/fastetcd/usr/bin/fastetcd" "$WORK/fastetcd.log" "$WORK/fastetcd-data" "$pki" "${fe_args[@]}" || true)
    read -r off lo api plain nocert cert pplain pnocert pcert <<< "$ans"
    [ "${off:-0}" -gt 1 ] || fail "fastetcd: no /metrics on the node address :2381 (#242): $(tail -5 "$WORK/fastetcd.log")"
    [ "${lo:-0}" -gt 1 ] || fail "fastetcd: no /metrics on 127.0.0.1:2381 (ironprom-node.yml reads it)"
    [ "$api" = 404 ] || fail "fastetcd: :2381 answered the client API ($api), not only metrics"
    [ "$plain" != 200 ] || fail "fastetcd: :2379 answered plaintext (#146)"
    [ "$nocert" != 200 ] || fail "fastetcd: :2379 answered without a client certificate (#146)"
    [ "$cert" = 200 ] || fail "fastetcd: :2379 refused a client pair from its CA ($cert) (#146): $(tail -5 "$WORK/fastetcd.log")"
    echo "   fastetcd: :2381/metrics $off lines on the node address, $lo on loopback; /v3/kv/range → $api"
    echo "   fastetcd: :2379 plaintext → ${plain:-none}, TLS without a client pair → ${nocert:-none}, with one → $cert (#146)"
    case "$pplain" in 2??|3??|4??|5??) fail "fastetcd: :2380 answered plaintext HTTP ($pplain) (#350)" ;; esac
    case "$pnocert" in 2??|3??|4??|5??) fail "fastetcd: :2380 completed a TLS handshake with no peer certificate ($pnocert) (#350)" ;; esac
    [ "${pcert:-000}" != 000 ] || fail "fastetcd: :2380 refused a peer pair from its CA (#350): $(tail -5 "$WORK/fastetcd.log")"
    echo "   fastetcd: :2380 plaintext → $pplain, TLS without a peer pair → $pnocert, with one → $pcert (#350)"
esac
case " $ONLY " in *" rustkube-apiserver "*)
    # Each flavor applies only its own pod network (#261): the links in
    # manifests.d resolve through a directory inside the network's golden
    # (/pallets/cilium/usr, /pallets/flowsdn/manifests), which only that flavor
    # mounts. The read-only root carries *every* mount point, so the absent
    # network's is an empty directory (#470; #500 was an empty /p/cilium
    # applying Cilium). Resolved by the kernel's own walk against a stand-in
    # root with both mount points and one network's content.
    APISRV="$OUT/rustkube-apiserver" python3 - << 'PY' || fail "rustkube-apiserver: network manifests do not follow the mounted network (#261)"
import os, sys, shutil, tempfile
g = os.environ["APISRV"]
md = os.path.join(g, "etc/kubernetes/manifests.d")
def applied(present):
    root = tempfile.mkdtemp()
    shutil.copytree(os.path.join(g, "etc/kubernetes/network"), os.path.join(root, "etc/kubernetes/network"))
    for n in ("cilium", "flowsdn"):
        os.makedirs(os.path.join(root, "pallets", n))
    # The cilium golden is a container root; the flowsdn golden carries
    # flowsdn's own manifests (#264).
    if "cilium" in present:
        os.makedirs(os.path.join(root, "pallets/cilium/usr/bin"))
    if "flowsdn" in present:
        os.makedirs(os.path.join(root, "pallets/flowsdn/manifests"))
        open(os.path.join(root, "pallets/flowsdn/manifests/flowsdn.yaml"), "w").write("kind: DaemonSet\n")
    out = set()
    for name in os.listdir(md):
        p = os.path.join(md, name)
        if os.path.islink(p):
            t = os.readlink(p)
            # PID 1's bootstrap-token Secrets (#1555): every flavor, not a
            # network's, so not through /pallets; checked by name below.
            if name == "05-bootstrap-tokens.yaml" and t == "/state/config/bootstrap-tokens.yaml":
                continue
            assert t.startswith("/pallets/"), t
            # the kernel's walk: every component must exist before /.. is
            # taken, so no normpath here
            # inside the golden: /pallets/<n>/<dir> before any ..
            assert t.split("/..")[0].count("/") >= 3, t
            if os.path.isfile(root + t):
                out.add(name)
        elif os.path.isfile(p):
            out.add(name)
    shutil.rmtree(root)
    return out
cil, fsd = applied(["cilium"]), applied(["flowsdn"])
assert "60-cilium-agent.yaml" in cil and "60-flowsdn.yaml" not in cil, sorted(cil)
assert "60-flowsdn.yaml" in fsd and not any("cilium" in n or "hubble" in n for n in fsd), sorted(fsd)
# Masquerade for the flowsdn edition's pods, where nothing else provides it (#261).
assert "63-flowsdn-masquerade.yaml" in fsd and "63-flowsdn-masquerade.yaml" not in cil, (sorted(fsd), sorted(cil))
# No kube-proxy in either flavor: Cilium replaces it, and flowsdn handles its
# own Services (owner, #265; flowsdn#292).
assert not any("kube-proxy" in n for n in fsd | cil), (sorted(fsd), sorted(cil))
assert "80-coredns.yaml" in cil and "80-coredns.yaml" in fsd
print(f"   apiserver manifests: cilium flavor applies {len(cil)}, flowsdn flavor {len(fsd)} (no cilium/hubble)")
PY
    # install-config's apiToken as a static admin bearer (#256, rustkube#188).
    golden_cat rustkube-apiserver ./etc/stormd/config.toml | grep -q '"--token-auth-file", "/state/config/token-auth.csv"' \
        || fail "rustkube-apiserver: no --token-auth-file for install-config's apiToken (#256)"
    # fastetcd over mutual TLS (#146): the pairs are minted, and the apiserver
    # dials https with its own.
    acfg=$(golden_cat rustkube-apiserver ./etc/stormd/config.toml)
    for m in stormcert-serving-fastetcd stormcert-client-apiserver-etcd stormcert-client-stormconsole-etcd stormcert-client-stormstorage-etcd stormcert-client-stormcluster-etcd; do
        grep -q "name = \"$m\"" <<< "$acfg" || fail "rustkube-apiserver: no $m mint (#146)"
    done
    # The console's pair for stormcluster's :9102 (#294): minted, and with no
    # organisation, so it can read the feed and never write the record.
    python3 - "$acfg" << 'PY' || fail "rustkube-apiserver: no stormconsole-client mint, or it carries an organisation (#294)"
import sys, tomllib
procs = {p["name"]: p for p in tomllib.loads(sys.argv[1]).get("process", [])}
p = procs["stormcert-client-stormconsole"]
a = p["args"]
assert a[a.index("--name") + 1] == "stormconsole-client" and a[a.index("--cn") + 1] == "stormconsole", a
assert not any(x.startswith("--org") for x in a), a
assert not p.get("depends_on"), p   # beside stormcert-init since #270
PY
    echo "   stormconsole-client: minted, CN stormconsole, no organisation"
    grep -q '"--etcd-servers", "https://127.0.0.1:2379"' <<< "$acfg" && grep -q '"--etcd-cert", "/data/stormcert/apiserver-etcd-client.crt"' <<< "$acfg" \
        || fail "rustkube-apiserver: does not dial fastetcd over mutual TLS (#146)"
    # Every container on a pinned image names its command (#619): a pinned
    # golden carries no image config, so there is no Entrypoint to fall back on.
    python3 deploy/test/pinned-commands.py "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d" \
        || fail "rustkube-apiserver: a container runs a pinned image with no command (#619)"
    # The snapshot controller (#357): its Deployment runs the pinned image the
    # stormpump golden mounts at /pallets/snapshot-controller (not optional).
    grep -qx '          image: /pallets/snapshot-controller' "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/93-snapshot-controller.yaml" \
        || fail "rustkube-apiserver: 93-snapshot-controller.yaml missing or not on /pallets/snapshot-controller (#357)"
    # stormcluster's CRDs and identity (#278): the objects sc reads, and the
    # token its controller uses on the node's own apiserver.
    for m in 81-cluster-storm-io-crd.yaml 87-stormcluster.yaml; do
        [ -f "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/$m" ] || fail "rustkube-apiserver: no $m (#278)"
    done
    golden_cat rustkube-apiserver ./etc/stormd/config.toml | grep -q '"storm-cluster/stormcluster"' \
        || fail "rustkube-apiserver: no sa-token mint for storm-cluster/stormcluster (#278; its project since #1240)"
    # stormlb's own identity (#395): its token, from its project.
    _sac=$(golden_cat rustkube-apiserver ./etc/stormd/config.toml)
    grep -qF '"sa-token", "--serviceaccount", "storm-lb/stormlb",' <<< "$_sac" && grep -qF '"--out", "/data/stormcert/stormlb.token",' <<< "$_sac" \
        || fail "rustkube-apiserver: no sa-token mint for storm-lb/stormlb into stormlb.token (#395)"
    echo "   apiserver: mints storm-lb/stormlb's token (#395)"
    # stormipmi's own identity (#380): its token, from its project, and its manifest shipped.
    grep -qF '"sa-token", "--serviceaccount", "storm-ipmi/stormipmi",' <<< "$_sac" && grep -qF '"--out", "/data/stormcert/stormipmi.token",' <<< "$_sac" \
        || fail "rustkube-apiserver: no sa-token mint for storm-ipmi/stormipmi into stormipmi.token (#380)"
    [ -f "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/86-stormipmi.yaml" ] \
        || fail "rustkube-apiserver: 86-stormipmi.yaml is not in manifests.d (#380)"
    echo "   apiserver: mints storm-ipmi/stormipmi's token, ships 86-stormipmi.yaml (#380)"
    # The agent it ships refuses to mint on a local-only boot with an empty
    # tier-0, and still mints on an install or a claimed boot (#1711,
    # stormcert#190): run, not grepped, against stormblock-shaped records.
    bash deploy/test/mint-guard.sh "$OUT/rustkube-apiserver/usr/bin/stormcert-agent" \
        || fail "rustkube-apiserver: its stormcert-agent mints a new node CA on a local boot with an empty tier-0, or does not restore tier-0 from the CA escrow (#1711, #1726, stormcert#190, #205)"
    # The server reports the escrow on /metrics from the same STORMCERT_ESCROW
    # the unit sets (#1726): its --escrow takes the variable.
    "$OUT/rustkube-apiserver/usr/bin/stormcert" --help 2>&1 | grep -q -- '--escrow' \
        || fail "rustkube-apiserver: this stormcert server has no --escrow (stormcert#205), so the escrow is not on /metrics (#1726)"
    echo "   apiserver: stormcert server takes --escrow / STORMCERT_ESCROW (#1726)"
    # What the schema does not declare is pruned as the object is written, so the
    # copy must declare what stormcluster reads from a Cluster (#833).
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/81-cluster-storm-io-crd.yaml" << 'PY' || fail "81-cluster-storm-io-crd.yaml: a stale copy, Cluster's spec.endpoint or spec.forge would be pruned (#833)"
import sys, yaml
crd = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["metadata"]["name"] == "clusters.cluster.storm.io")
spec = crd["spec"]["versions"][0]["schema"]["openAPIV3Schema"]["properties"]["spec"]["properties"]
assert {"paused", "forge", "endpoint"} <= set(spec), sorted(spec)
PY
    # It writes the Node's KernelImageAvailable condition (stormcluster#47):
    # patch on nodes/status, which nodes alone does not grant (#568).
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/87-stormcluster.yaml" << 'PY' || fail "87-stormcluster.yaml: stormcluster cannot patch nodes/status (#568)"
import sys, yaml
role = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "ClusterRole")
assert any("nodes/status" in r.get("resources", []) and "patch" in r.get("verbs", []) for r in role["rules"])
assert any("persistentvolumeclaims" in r.get("resources", []) and "list" in r.get("verbs", []) for r in role["rules"]), "no PVC list (#809)"
vmi = [r for r in role["rules"] if "virtualmachineinstances" in r.get("resources", [])]
assert vmi and set(vmi[0]["verbs"]) == {"get", "list"} and vmi[0]["apiGroups"] == ["kubevirt.io"], ("VMI read for the builder role (#1030)", vmi)
PY
    # stormcert's server names the node's address in its certificate (#148),
    # with a flag the staged binary accepts.
    golden_cat rustkube-apiserver ./etc/stormd/config.toml | grep -q '^  "--tls-name", "${NODE_IP}",$' \
        || fail "rustkube-apiserver: stormcert has no --tls-name \${NODE_IP} (#148)"
    "$OUT/rustkube-apiserver/usr/bin/stormcert" --help 2>&1 | grep -q -- '--tls-name' \
        || fail "rustkube-apiserver: this stormcert has no --tls-name (#148)"
    golden_cat rustkube-apiserver ./etc/stormd/config.toml | grep -q '^  "--tier0", "/data/stormcert",$' \
        || fail "rustkube-apiserver: the stormcert server has no --tier0 /data/stormcert (#289)"
    "$OUT/rustkube-apiserver/usr/bin/stormcert" --help 2>&1 | grep -q -- '--tier0' \
        || fail "rustkube-apiserver: this stormcert has no --tier0 (stormcert#49, #289)"
    echo "   stormcert: --tls-name \${NODE_IP}, --tier0 /data/stormcert"
    # A flavour switch over kept data prunes the old flavour (#668): every object
    # only one flavour applies says Reconcile, ours and flowsdn's golden's own.
    flavour_dirs=()
    [ -d "$OUT/flowsdn/manifests" ] && flavour_dirs+=("$OUT/flowsdn/manifests")
    python3 "$(dirname "$0")/flavour-prune.py" "$(dirname "$0")/../manifests" "${flavour_dirs[@]}" \
        || fail "a flavour-only manifest would never be pruned (#668)"
    # Capacity-aware scheduling for stormblock claims (#151).
    APISRV="$OUT/rustkube-apiserver" python3 - << 'PY' || fail "rustkube-apiserver: the stormblock CSIDriver does not set storageCapacity (Reconcile) (#151)"
import os, yaml
d = yaml.safe_load(open(os.path.join(os.environ["APISRV"], "etc/kubernetes/manifests.d/46-csidriver.yaml")))
assert d["spec"]["storageCapacity"] is True and d["spec"]["attachRequired"] is False
assert d["metadata"]["annotations"]["addonmanager.kubernetes.io/mode"] == "Reconcile"
print("   CSIDriver stormblock.storm.io: storageCapacity true, Reconcile")
PY
    # LoadBalancer addresses (#215), cilium flavor only: the two Cilium CRDs
    # ahead of their objects, the site's pool linked from /state, and the L2
    # announcement policy, each a link through /pallets/cilium.
    _md="$OUT/rustkube-apiserver/etc/kubernetes/manifests.d"
    for _l in 56-cilium-lb-crds.yaml 58-cilium-l2-announcement.yaml; do
        [ "$(readlink "$_md/$_l")" = "/pallets/cilium/usr/../../../etc/kubernetes/network/cilium/$_l" ] \
            || fail "rustkube-apiserver: $_l is not a cilium-only link (#215)"
    done
    [ "$(readlink "$_md/57-cilium-lb-pool.yaml")" = /pallets/cilium/usr/../../../state/config/lb-pool.yaml ] \
        || fail "rustkube-apiserver: 57-cilium-lb-pool.yaml does not link the site's pool (#215)"
    [ "$(readlink "$_md/05-bootstrap-tokens.yaml")" = /state/config/bootstrap-tokens.yaml ] \
        || fail "rustkube-apiserver: 05-bootstrap-tokens.yaml does not link PID 1's bootstrap-token Secrets (#1555, stormpump#320)"
    echo "   rustkube-apiserver: 05-bootstrap-tokens.yaml -> /state/config/bootstrap-tokens.yaml (#1555)"
    grep -q "^  enable-l2-announcements: 'true'$" "$OUT/rustkube-apiserver/etc/kubernetes/network/cilium/50-cilium-config.yaml" \
        || fail "rustkube-apiserver: Cilium does not announce LoadBalancer addresses (#215)"
    echo "   LoadBalancer: CRDs, pool link and L2 policy, cilium only"
    # And on the flowsdn flavor (#385, flowsdn#475): the site's pool, and the
    # fixed L2 policy, both through /pallets/flowsdn, after 60-flowsdn's CRDs.
    [ "$(readlink "$_md/61-flowsdn-lb-pool.yaml")" = /pallets/flowsdn/manifests/../../../state/config/lb-pool-flowsdn.yaml ] \
        || fail "rustkube-apiserver: 61-flowsdn-lb-pool.yaml does not link the site's flowsdn pool (#385)"
    [ "$(readlink "$_md/62-flowsdn-l2-announcement.yaml")" = /pallets/flowsdn/manifests/../../../etc/kubernetes/network/flowsdn/62-flowsdn-l2-announcement.yaml ] \
        || fail "rustkube-apiserver: 62-flowsdn-l2-announcement.yaml is not a flowsdn-only link (#385)"
    python3 -I -c "import yaml,sys; d=yaml.safe_load(open(sys.argv[1])); assert d['kind']=='FlowsdnL2AnnouncementPolicy' and d['spec']['loadBalancerIPs'] is True, d" \
        "$OUT/rustkube-apiserver/etc/kubernetes/network/flowsdn/62-flowsdn-l2-announcement.yaml" \
        || fail "rustkube-apiserver: the flowsdn L2 policy does not announce LoadBalancer addresses (#385)"
    echo "   LoadBalancer on flowsdn: the pool link and the L2 policy, flowsdn only (#385)"
    # stormcos-cilium@44f0084's render, copied verbatim (#482): a /23 per node
    # for 250 Pods (#329), the agent may hold the L2 announcement leases
    # (#215; without the rule nothing claims an address), and the operator
    # tolerates the storage taint (#316).
    CIL="$OUT/rustkube-apiserver/etc/kubernetes/network/cilium" python3 - << 'PY' || fail "rustkube-apiserver: the Cilium render lacks the /23 mask, the leases rule or the operator's storage toleration (#482)"
import os, yaml
d = os.environ["CIL"]
cfg = next(x for x in yaml.safe_load_all(open(f"{d}/50-cilium-config.yaml")) if x and x["kind"] == "ConfigMap")
assert cfg["data"]["cluster-pool-ipv4-mask-size"] == "23", cfg["data"]["cluster-pool-ipv4-mask-size"]
role = next(x for x in yaml.safe_load_all(open(f"{d}/30-cilium-roles.yaml"))
            if x and x["kind"] == "ClusterRole" and x["metadata"]["name"] == "cilium")
assert any("coordination.k8s.io" in r.get("apiGroups", []) and "leases" in r.get("resources", [])
           and {"create", "get", "update"} <= set(r.get("verbs", [])) for r in role["rules"]), "no leases rule"
op = next(x for x in yaml.safe_load_all(open(f"{d}/70-cilium-operator.yaml")) if x and x["kind"] == "Deployment")
assert any(t.get("key") == "node-role.kubernetes.io/storage" for t in op["spec"]["template"]["spec"].get("tolerations", [])), "operator"
# A required hostname anti-affinity rolls on one node only with no surge
# (stormcos-cilium#29, #488): the old pod goes first.
ru = op["spec"]["strategy"]["rollingUpdate"]
assert str(ru["maxSurge"]) == "0", ru
print("   cilium render: mask /23, agent leases rule, operator tolerates storage, rolls with maxSurge 0")
PY
    # The default StorageClass carries only parameters the kubelet's
    # provisioner takes (rustkube-node#71: redundancy, spread, tier, and
    # csi.storage.k8s.io/*); any other key fails every new claim (#488).
    MD="$OUT/rustkube-apiserver/etc/kubernetes/manifests.d" python3 - << 'PY' || fail "rustkube-apiserver: the stormblock StorageClass has a parameter the kubelet refuses (#488)"
import glob, os, yaml
ok = {"redundancy", "spread", "tier"}
n = 0
for f in sorted(glob.glob(os.environ["MD"] + "/*.yaml")):
    if not os.path.isfile(f):  # a link into /pallets/<network> (resolves on a node only)
        continue
    for d in yaml.safe_load_all(open(f)):
        if d and d.get("kind") == "StorageClass" and d.get("provisioner") == "stormblock.storm.io":
            bad = [k for k in (d.get("parameters") or {}) if k not in ok and not k.startswith("csi.storage.k8s.io/")]
            assert not bad, (f, bad)
            n += 1
            print(f"   StorageClass {d['metadata']['name']}: parameters {sorted(d.get('parameters') or {})} (all taken)")
assert n, "no stormblock StorageClass baked"
PY
    # Snapshots (#170): the external-snapshotter CRDs and KubeVirt's VM
    # snapshot/restore CRDs, each with its /status subresource where it has one.
    APISRV="$OUT/rustkube-apiserver" python3 - << 'PY' || fail "rustkube-apiserver: the snapshot CRDs are not baked as expected (#170)"
import os, yaml
md = os.path.join(os.environ["APISRV"], "etc/kubernetes/manifests.d")
want = {"volumesnapshots.snapshot.storage.k8s.io": True, "volumesnapshotcontents.snapshot.storage.k8s.io": True,
        "volumesnapshotclasses.snapshot.storage.k8s.io": False,
        "virtualmachinesnapshots.snapshot.kubevirt.io": True, "virtualmachinerestores.snapshot.kubevirt.io": True}
got = {}
for f in ("91-volumesnapshot-crds.yaml", "92-kubevirt-snapshot-crds.yaml"):
    for d in yaml.safe_load_all(open(os.path.join(md, f))):
        if d and d.get("kind") == "CustomResourceDefinition":
            stored = [v for v in d["spec"]["versions"] if v.get("served") and v.get("storage")]
            assert len(stored) == 1, (d["metadata"]["name"], "one served storage version")
            got[d["metadata"]["name"]] = "status" in (stored[0].get("subresources") or {})
assert got == want, (got, want)
# The default classes (#1032): stormblock grows claims, and is the snapshot class.
sc = next(d for d in yaml.safe_load_all(open(os.path.join(md, "45-storageclass.yaml"))) if d)
assert sc["allowVolumeExpansion"] is True, "stormblock does not allow expansion (#1032)"
vsc = [d for d in yaml.safe_load_all(open(os.path.join(md, "92-volumesnapshotclass.yaml"))) if d]
assert [(d["kind"], d["metadata"]["name"], d["driver"]) for d in vsc] == [("VolumeSnapshotClass", "stormblock", "stormblock.storm.io")], vsc
print(f"   snapshot CRDs baked: {len(got)}, /status where expected")
PY
    # Extra network attachments (#249): the Network Plumbing WG's
    # NetworkAttachmentDefinition CRD, k8s.cni.cncf.io/v1, namespaced.
    APISRV="$OUT/rustkube-apiserver" python3 - << 'PY' || fail "rustkube-apiserver: no NetworkAttachmentDefinition CRD (#249)"
import os, yaml
d = next(x for x in yaml.safe_load_all(open(os.path.join(os.environ["APISRV"], "etc/kubernetes/manifests.d/97-network-attachment-crd.yaml"))) if x)
assert d["metadata"]["name"] == "network-attachment-definitions.k8s.cni.cncf.io", d["metadata"]["name"]
assert d["spec"]["scope"] == "Namespaced" and d["spec"]["names"]["kind"] == "NetworkAttachmentDefinition"
assert [v["name"] for v in d["spec"]["versions"] if v["served"] and v["storage"]] == ["v1"]
print("   NetworkAttachmentDefinition CRD baked (k8s.cni.cncf.io/v1, namespaced)")
PY
    # Live migration (#288, rustkube#184): the VirtualMachineInstanceMigration
    # CRD beside the VM and VMI kinds, kubevirt.io/v1, namespaced, with /status.
    APISRV="$OUT/rustkube-apiserver" python3 - << 'PY' || fail "rustkube-apiserver: no VirtualMachineInstanceMigration CRD with /status (#288)"
import os, yaml
f = os.path.join(os.environ["APISRV"], "etc/kubernetes/manifests.d/90-virtualmachineinstances-crd.yaml")
crds = {d["metadata"]["name"]: d for d in yaml.safe_load_all(open(f)) if d and d.get("kind") == "CustomResourceDefinition"}
m = crds["virtualmachineinstancemigrations.kubevirt.io"]["spec"]
assert m["group"] == "kubevirt.io" and m["scope"] == "Namespaced" and m["names"]["kind"] == "VirtualMachineInstanceMigration", m
v = [x for x in m["versions"] if x.get("served") and x.get("storage")]
assert len(v) == 1 and v[0]["name"] == "v1" and "status" in (v[0].get("subresources") or {}), v
print(f"   kubevirt.io CRDs baked: {sorted(crds)}")
# A migration may allow post-copy through a MigrationPolicy (#1038, rustkube-node#397).
mp = yaml.safe_load(open(os.path.join(os.environ["APISRV"], "etc/kubernetes/manifests.d/90-migrationpolicy-crd.yaml")))
assert mp["metadata"]["name"] == "migrationpolicies.migrations.kubevirt.io" and mp["spec"]["scope"] == "Cluster", mp["metadata"]
assert [v["name"] for v in mp["spec"]["versions"] if v.get("served") and v.get("storage")] == ["v1alpha1"]
print("   migrations.kubevirt.io MigrationPolicy baked (#1038)")
PY
    # The storage roles ride in the apiserver's manifests (#250).
    # The console route is https (#200), to the stormconsole that serves TLS.
    golden_cat rustkube-apiserver ./etc/kubernetes/manifests.d/85-routes.yaml | python3 -I -c '
import sys, yaml
r = [d for d in yaml.safe_load_all(sys.stdin) if d and d.get("kind") == "HTTPRoute" and d["metadata"]["name"] == "console"]
assert r, "no console route"
a = r[0]["metadata"].get("annotations", {})
assert a.get("storm.io/backend") == "127.0.0.1:9094" and a.get("storm.io/backend-protocol") == "https", a' \
        || fail "apiserver: the console route is not https to 127.0.0.1:9094 (#200)"
    echo "   apiserver: console route https to 127.0.0.1:9094 (#200)"
    golden_cat rustkube-apiserver ./etc/kubernetes/manifests.d/47-storage-rbac.yaml | grep -q '^  name: storage-admin$' \
        || fail "rustkube-apiserver: no storage-admin ClusterRole in manifests.d (#250)"
    l=$(listing rustkube-apiserver)
    for b in kube-apiserver stormcert-agent stormcertctl stormcert; do
        grep -q " ./usr/bin/$b\$" <<< "$l" || fail "apiserver: no $b"
    done
    golden_cat rustkube-apiserver ./etc/stormd/config.toml | grep -q stormcert-node-admin \
        || fail "apiserver: no node-admin one-shot"
    # The control plane's client identities (#76), for real: the golden's own
    # stormcert-agent runs every one-shot its config lists, in order, against
    # a scratch tier-0, and the pairs are checked with openssl.
    T="$WORK/tier0"; B="$OUT/rustkube-apiserver"; mkdir -p "$T"
    python3 - "$B" "$T" << 'PY' || fail "apiserver: a stormcert one-shot failed"
import subprocess, sys, tomllib
b, t = sys.argv[1], sys.argv[2]
c = tomllib.load(open(f"{b}/etc/stormd/config.toml", "rb"))
args = [x for x in c["process"] if x["command"] == "/usr/bin/stormcert-agent" and x.get("on_exit") == "stop"]
assert any("client" in p["args"] for p in args), "no client one-shots"
apiserver = next(p for p in c["process"] if p["name"] == "apiserver")["args"]
assert "--client-ca-file" in apiserver, "apiserver does not ask for client certificates"
for p in args:
    # A writer that waits for an option's namespace on the apiserver (#1542)
    # needs one: deploy/test/stormgit-tls.sh runs it on a real rustkube.
    if "--wait-for-namespace" in p["args"]:
        print(f"   {p['name']}: needs an apiserver, run by stormgit-tls.sh")
        continue
    a = [x.replace("/data/stormcert", t).replace("${NODE_NAME}", "stage-node")
          .replace("${NODE_IP}", "192.0.2.10").replace(",${CLUSTER_VIP}", "") for x in p["args"]]
    r = subprocess.run([f"{b}/usr/bin/stormcert-agent", *a], capture_output=True, text=True)
    print(f"   {p['name']}: exit {r.returncode}")
    if r.returncode:
        print(r.stderr[-800:]); sys.exit(1)
PY
    # Beside stormcert-init (#270): every one-shot with no depends_on starts at
    # once on a blank tier-0, as stormd starts them at boot. All exit 0, every
    # pair verifies against the one ca.crt they share, and the config keeps the
    # edges that remain (apiserver after init and sa; sa-tokens after sa).
    T2="$WORK/tier0-par"; mkdir -p "$T2"
    python3 - "$B" "$T2" << 'PY' || fail "apiserver: the stormcert one-shots do not run beside stormcert-init (#270)"
import glob, subprocess, sys, tomllib
b, t = sys.argv[1], sys.argv[2]
c = tomllib.load(open(f"{b}/etc/stormd/config.toml", "rb"))
procs = {p["name"]: p for p in c["process"]}
first = [p for p in c["process"] if p["command"] == "/usr/bin/stormcert-agent" and p.get("on_exit") == "stop" and not p.get("depends_on")]
names = {p["name"] for p in first}
assert "stormcert-init" in names and "stormcert-sa" in names, names
for p in first:
    if p["name"] != "stormcert-init":
        assert p["args"][2] in ("client", "serving", "peer", "keypair"), (p["name"], p["args"][2])
assert set(procs["apiserver"]["depends_on"]) >= {"stormcert-init", "stormcert-sa"}, procs["apiserver"].get("depends_on")
for p in c["process"]:
    if p["command"] == "/usr/bin/stormcert-agent" and ("sa-token" in p["args"] or "node-admin-token" in p["args"]) and p["name"] != "stormcert-sa":
        assert "stormcert-sa" in p.get("depends_on", []), (p["name"], "signs with the SA key: must follow stormcert-sa")
run = []
for p in first:
    a = [x.replace("/data/stormcert", t).replace("${NODE_NAME}", "stage-node").replace("${NODE_IP}", "192.0.2.10").replace(",${CLUSTER_VIP}", "") for x in p["args"]]
    run.append((p["name"], subprocess.Popen([f"{b}/usr/bin/stormcert-agent", *a], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)))
bad = [(n, r.wait(), r.stdout.read()[-400:]) for n, r in run]
bad = [x for x in bad if x[1]]
assert not bad, bad
crts = [f for f in glob.glob(f"{t}/*.crt") if not f.endswith("/ca.crt")]
for f in crts:
    v = subprocess.run(["openssl", "verify", "-CAfile", f"{t}/ca.crt", f], capture_output=True, text=True)
    assert v.returncode == 0, (f, v.stdout, v.stderr)
print(f"   {len(first)} one-shots at once on a blank tier-0 (init among them): all exit 0, {len(crts)} certificates chain to one ca.crt")
PY
    for who in "kube-controller-manager:CN=system:kube-controller-manager" \
               "kube-scheduler:CN=system:kube-scheduler" \
               "kubelet:O=system:nodes, CN=system:node:stage-node"; do
        n=${who%%:*}; want=${who#*:}
        openssl verify -CAfile "$T/ca.crt" "$T/$n.crt" > /dev/null || fail "$n.crt does not verify against the node CA"
        subj=$(openssl x509 -in "$T/$n.crt" -noout -subject -nameopt RFC2253 | sed 's/^subject=//')
        case "$want" in
            *", "*) grep -q "CN=system:node:stage-node" <<< "$subj" && grep -q "O=system:nodes" <<< "$subj" \
                        || fail "$n.crt subject is $subj" ;;
            *)      [ "$subj" = "$want" ] || fail "$n.crt subject is $subj, want $want" ;;
        esac
        openssl x509 -in "$T/$n.crt" -noout -purpose | grep -q '^SSL client : Yes' || fail "$n.crt is not a client certificate"
        [ "$(stat -c %a "$T/$n.key")" = 600 ] || fail "$n.key is not 0600"
        echo "   $n: $subj"
    done
    # Renewal runs in the golden (#119): after every mint, followed only by the
    # Cilium Secret writers and their gate (#582), waiting only on the two
    # one-shots that fail the golden, restarting, and its pass keeps every
    # pair that is not due (here: all of them, just minted).
    python3 - "$B" << 'PY' || fail "apiserver: stormcert-renew is not after every mint, after init and sa only (#119, #582)"
import sys, tomllib
c = tomllib.load(open(f"{sys.argv[1]}/etc/stormd/config.toml", "rb"))
names = [x["name"] for x in c["process"]]
i = names.index("stormcert-renew")
after = names[i + 1:]
assert all(n in ("apiserver-listening", "apiservice-cabundle", "stormgit-secret") or n.startswith("cilium-secret-") for n in after), after  # #1637: mints nothing
p = c["process"][i]
assert p["args"] == ["--tier0", "/data/stormcert", "renew"], p["args"]
assert p["on_failure"] == "restart" and p["on_exit"] == "restart", p
assert sorted(p["depends_on"]) == ["stormcert-init", "stormcert-sa"], p["depends_on"]
# #1483: renew is the one helper; nothing that exits is marked.
assert p.get("helper") is True, "stormcert-renew is not helper = true (#1483)"
others = [x["name"] for x in c["process"] if x.get("helper") and x["name"] != "stormcert-renew"]
assert not others, f"helper on {others} (#1483)"
PY
    # The wildcard pairs (router.crt, hubble-server.crt) are re-issued on every
    # pass until stormcert#69; every other pair must be kept.
    before=$(cd "$T" && sha256sum ./*.crt | grep -vE ' ./(router|hubble-server)\.crt$' | sort)
    "$B/usr/bin/stormcert-agent" --tier0 "$T" renew --once > "$WORK/renew.log" 2>&1 \
        || { tail -20 "$WORK/renew.log"; fail "stormcert-agent renew --once failed on the minted tier-0 (#119)"; }
    after=$(cd "$T" && sha256sum ./*.crt | grep -vE ' ./(router|hubble-server)\.crt$' | sort)
    if [ "$after" != "$before" ]; then
        diff <(echo "$before") <(echo "$after") | sed 's/^/     /'
        tail -20 "$WORK/renew.log" | sed 's/^/     renew: /'
        fail "renew --once re-issued pairs that were not due (#119)"
    fi
    echo "   stormcert-renew: after every mint (only the Cilium writers and the caBundle injector follow), renew --once exit 0, $(wc -l <<< "$before") pairs kept"
    # The apiserver's client trust (#572, stormcert#118): stormcert-forge-trust
    # runs before the apiserver, after init only, and the apiserver reads its
    # two files. Run for real on the minted tier-0: with no forge, client-ca.crt
    # is the node CA and client.crl an empty CRL the node CA signed; with a
    # forge CA seeded but no forge CRL, forge's CA is kept (forge-ca.crt) and
    # still left out of client-ca.crt (fail closed).
    python3 - "$B" << 'PY' || fail "apiserver: stormcert-forge-trust or the apiserver's client trust flags are wrong (#572)"
import sys, tomllib
c = tomllib.load(open(f"{sys.argv[1]}/etc/stormd/config.toml", "rb"))
names = [x["name"] for x in c["process"]]
assert names.index("stormcert-forge-trust") < names.index("apiserver"), names
p = c["process"][names.index("stormcert-forge-trust")]
assert p["command"] == "/usr/bin/stormcert-agent" and p["args"] == ["--tier0", "/data/stormcert", "forge-trust", "--node-crl", "/data/stormcert/crl/root.crl"], p
assert p["on_failure"] == "restart" and p["on_exit"] == "restart" and p["depends_on"] == ["stormcert-init"], p
a = c["process"][names.index("apiserver")]["args"]
assert a[a.index("--client-ca-file") + 1] == "/data/stormcert/client-ca.crt", a
assert a[a.index("--client-crl-file") + 1] == "/data/stormcert/client.crl,/data/stormcert/crl/root.crl", a
PY
    # The aggregator's front proxy (#1557): its pair from the node CA, the
    # requestheader CA and the one allowed CN, and the apiserver waits for the
    # pair (rustkube reads it at start).
    python3 - "$B" << 'PY' || fail "apiserver: the front-proxy flags or their pair's one-shot are wrong (#1557)"
import sys, tomllib
c = tomllib.load(open(f"{sys.argv[1]}/etc/stormd/config.toml", "rb"))
names = [x["name"] for x in c["process"]]
p = c["process"][names.index("stormcert-client-front-proxy")]
assert p["args"] == ["--tier0", "/data/stormcert", "client", "--name", "front-proxy-client", "--cn", "front-proxy-client", "--out-dir", "/data/stormcert"], p
ap = c["process"][names.index("apiserver")]
assert "stormcert-client-front-proxy" in ap["depends_on"], ap["depends_on"]
a = ap["args"]
for flag, want in [("--proxy-client-cert-file", "/data/stormcert/front-proxy-client.crt"),
                   ("--proxy-client-key-file", "/data/stormcert/front-proxy-client.key"),
                   ("--requestheader-client-ca-file", "/data/stormcert/ca.crt"),
                   ("--requestheader-allowed-names", "front-proxy-client")]:
    assert a[a.index(flag) + 1] == want, (flag, a)
r = c["process"][names.index("stormcert-serving-registry")]["args"]
assert "registry.storm-registry.svc" in r[r.index("--dns") + 1].split(","), r
PY
    # The aggregated APIServices' caBundle injector and stormupdate's pair
    # (#1637, stormcert#178).
    python3 - "$B" << 'PY' || fail "apiserver: apiservice-cabundle, its token or stormupdate's serving pair is wrong (#1637)"
import sys, tomllib
c = tomllib.load(open(f"{sys.argv[1]}/etc/stormd/config.toml", "rb"))
names = [x["name"] for x in c["process"]]
p = c["process"][names.index("apiservice-cabundle")]
assert p["args"] == ["--tier0", "/data/stormcert", "k8s-cabundle", "--apiservice", "v1alpha1.update.storm.io",
                     "--apiservice", "v1.image.openshift.io", "--ca", "/data/stormcert/ca.crt",
                     "--kube-api", "https://127.0.0.1:6443", "--kube-ca", "/data/stormcert/ca.crt",
                     "--token-file", "/data/stormcert/stormcert-cabundle.token"], p
assert p["on_exit"] == "restart" and set(p["depends_on"]) == {"stormcert-sa-stormcert-cabundle", "apiserver-listening"}, p
t = c["process"][names.index("stormcert-sa-stormcert-cabundle")]["args"]
assert t[t.index("--serviceaccount") + 1] == "storm-cert/stormcert-cabundle" and t[-1] == "/data/stormcert/stormcert-cabundle.token", t
u = c["process"][names.index("stormcert-serving-stormupdate")]["args"]
assert "stormupdate.storm-update.svc" in u[u.index("--dns") + 1].split(","), u
PY
    # stormgit/stormgit-tls's writer (#1542): waits for the option's namespace.
    python3 - "$B" << 'PY' || fail "apiserver: stormgit-secret or its token is wrong (#1542)"
import sys, tomllib
c = tomllib.load(open(f"{sys.argv[1]}/etc/stormd/config.toml", "rb"))
names = [x["name"] for x in c["process"]]
p = c["process"][names.index("stormgit-secret")]
a = p["args"]
assert a[2:4] == ["k8s-secret", "--wait-for-namespace"], a
for flag, want in [("--name", "stormgit-tls"), ("--namespace", "stormgit"), ("--cert", "/data/stormcert/stormgit.crt"),
                   ("--key", "/data/stormcert/stormgit.key"), ("--ca", "/data/stormcert/ca.crt"),
                   ("--token-file", "/data/stormcert/stormgit-certs.token")]:
    assert a[a.index(flag) + 1] == want, (flag, a)
assert p["on_failure"] == "restart" and p["on_exit"] == "stop", p
assert set(p["depends_on"]) == {"stormcert-serving-stormgit", "stormcert-sa-stormgit-certs", "apiserver-listening"}, p
t = c["process"][names.index("stormcert-sa-stormgit-certs")]["args"]
assert t[t.index("--serviceaccount") + 1] == "kube-system/stormgit-certs", t
PY
    "$B/usr/bin/stormcert-agent" k8s-secret --help 2>&1 | grep -q -- --wait-for-namespace \
        || fail "the staged stormcert-agent's k8s-secret has no --wait-for-namespace (stormcert#179): stormgit-secret would fail (#1542)"
    # And the writer for real, with this golden's own stormcert-agent, on a real
    # rustkube when SC_TOOLS gives one: no namespace, no Role, then the Secret.
    if [ -n "${KUBE_APISERVER_BIN:-}" ] && [ -n "${FASTETCD_BIN:-}" ]; then
        STORMCERT_AGENT_BIN="$B/usr/bin/stormcert-agent" "$(dirname "$0")/stormgit-tls.sh" \
            || fail "stormgit-secret's writer did not wait for the option and then write stormgit-tls (#1542)"
    else
        echo "   stormgit-tls.sh skipped: no SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd"
    fi
    "$B/usr/bin/stormcert-agent" k8s-cabundle --help > /dev/null 2>&1 \
        || fail "the staged stormcert-agent has no k8s-cabundle (stormcert#178): apiservice-cabundle would restart for ever (#1637)"
    for f in --proxy-client-cert-file --requestheader-allowed-names; do
        "$B/usr/bin/kube-apiserver" --help 2>&1 | grep -q -- "$f" || fail "the staged kube-apiserver has no $f: it would not start (#1557)"
    done
    # An apiserver that does not know the flag would never start (rustkube#260).
    "$B/usr/bin/kube-apiserver" --help 2>&1 | grep -q -- '--client-crl-file' \
        || fail "the staged kube-apiserver has no --client-crl-file (rustkube#260): it would not start (#572)"
    mkdir -p "$WORK/no-forge" "$WORK/forge-seed"
    "$B/usr/bin/stormcert-agent" --tier0 "$T" forge-trust --once --seed "$WORK/no-forge" > "$WORK/ft.log" 2>&1 \
        || { tail -20 "$WORK/ft.log"; fail "stormcert-agent forge-trust --once failed on the minted tier-0 (#572)"; }
    cmp -s <(openssl x509 -in "$T/ca.crt" -outform DER) <(openssl x509 -in "$T/client-ca.crt" -outform DER) \
        || fail "client-ca.crt does not start with the node CA (#572)"
    [ "$(grep -c 'BEGIN CERTIFICATE' "$T/client-ca.crt")" = "$(grep -c 'BEGIN CERTIFICATE' "$T/ca.crt")" ] \
        || fail "client-ca.crt holds more than the node CA with no forge (#572)"
    openssl crl -in "$T/client.crl" -CAfile "$T/ca.crt" -noout 2> "$WORK/crl.err" \
        || { cat "$WORK/crl.err"; fail "client.crl is not a CRL the node CA signed (#572)"; }
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj /CN=stage-forge-ca \
        -keyout "$WORK/forge-seed/ca.key" -out "$WORK/forge-seed/ca.crt" 2> /dev/null
    # As the initramfs leaves it: `from` written last (stormcert#137 reads a seed only then).
    echo 'claim stage-forge' > "$WORK/forge-seed/from"
    "$B/usr/bin/stormcert-agent" --tier0 "$T" forge-trust --once --seed "$WORK/forge-seed" > "$WORK/ft2.log" 2>&1 \
        || { tail -20 "$WORK/ft2.log"; fail "forge-trust --once failed with a seeded forge CA (#572)"; }
    cmp -s "$WORK/forge-seed/ca.crt" "$T/forge-ca.crt" || fail "forge's seeded CA was not kept as forge-ca.crt (#572)"
    ! grep -q "$(sed -n 2p "$WORK/forge-seed/ca.crt")" "$T/client-ca.crt" \
        || fail "forge's CA is in client-ca.crt with no forge CRL held: must fail closed (#572)"
    echo "   stormcert-forge-trust: before the apiserver; client-ca.crt = node CA, client.crl signed by it; a seeded forge CA kept, not trusted without its CRL"
    # The RDP gateway's token (#69): minted for storm-rdp/stormrdp, 0600.
    [ -s "$T/stormrdp.token" ] || fail "no stormrdp.token (#69)"
    [ "$(stat -c %a "$T/stormrdp.token")" = 600 ] || fail "stormrdp.token is not 0600"
    # stormfn's token (#636): storm-fn/stormfn, 0600, and its RBAC shipped.
    [ -s "$T/stormfn.token" ] && [ "$(stat -c %a "$T/stormfn.token")" = 600 ] || fail "no 0600 stormfn.token (#636)"
    grep -q 'name: stormfn' "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/98-stormfn.yaml" 2>/dev/null \
        || fail "no 98-stormfn.yaml in the apiserver's manifests.d (#636)"
    echo "   stormfn: storm-fn/stormfn token minted (0600), RBAC shipped (#636)"
    # The node's forge client (#486): the image's agent, no forge: not an error,
    # and it says so where the node's panel reads it.
    python3 - "$B" << 'PY' || fail "apiserver: no stormcert-forge-enroll as a long-running process with the kept state dir (#486)"
import sys, tomllib
c = tomllib.load(open(sys.argv[1] + "/etc/stormd/config.toml", "rb"))
p = {x["name"]: x for x in c["process"]}["stormcert-forge-enroll"]
assert p["on_exit"] == "restart" and p["on_failure"] == "restart", p
a = p["args"]
assert a[a.index("--state-dir") + 1] == "/system-data/identity" and "forge-enroll" in a, a
PY
    mkdir -p "$WORK/enroll-state" "$WORK/enroll-noforge"
    if "$B/usr/bin/stormcert-agent" --tier0 "$T" forge-enroll --once --state-dir "$WORK/enroll-state" --forge-dir "$WORK/enroll-noforge" \
            --node-name stage-node > "$WORK/enroll.log" 2>&1; then fail "forge-enroll --once passed with no forge (#486)"; fi
    grep -q '"state": *"no-forge"' "$WORK/enroll-state/status.json" || fail "forge-enroll with no forge: status.json is not no-forge: $(cat "$WORK/enroll-state/status.json" 2>&1; tail -3 "$WORK/enroll.log")"
    echo "   forge-enroll: long-running, kept state dir; with no forge it says no-forge, sends nothing (#486)"
    # The forge server's bearer and roles (#490).
    [ -s "$T/stormcert-forge.token" ] && [ "$(stat -c %a "$T/stormcert-forge.token")" = 600 ] || fail "no 0600 stormcert-forge.token (#490)"
    "$(dirname "$0")/forge-signer-check.py" "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/84-forge-signer.yaml" \
        || fail "84-forge-signer.yaml is not what the forge server needs (#490)"
    echo "   forge: stormcert-forge token minted (0600); signer, bootstrap-token and engine-trust roles shipped (#490)"
    # Where people live (#802): admin is cluster-admin, and nothing else there is bound.
    "$(dirname "$0")/forge-signer-check.py" --users "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/89-storm-users.yaml" \
        || fail "89-storm-users.yaml: storm-users/admin is not bound to cluster-admin alone (#802)"
    echo "   storm-users: admin -> cluster-admin, one binding (#802)"
    # The storage services' identities (#296): each token minted, 0600, and the
    # manifest that binds them (storage-admin; the engine's token reviewer).
    for n in stormblock stormdrive stormstorage stormimds; do
        [ -s "$T/$n.token" ] && [ "$(stat -c %a "$T/$n.token")" = 600 ] || fail "no 0600 $n.token (#296)"
    done
    [ -f "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/88-storage-identities.yaml" ] \
        || fail "rustkube-apiserver: no 88-storage-identities.yaml (#296)"
    # The CSR signer's RBAC (#286): User stormcert:csr-signer, its four signers only (#1764: SQLair's).
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/84-csr-signer.yaml" << 'PY' || fail "84-csr-signer.yaml: stormcert:csr-signer is not bound to exactly its four signers (#286, #1764)"
import sys, yaml
docs = list(yaml.safe_load_all(open(sys.argv[1])))
role = next(d for d in docs if d["kind"] == "ClusterRole" and d["metadata"]["name"] == "stormcos:csr-signer")
bind = next(d for d in docs if d["kind"] == "ClusterRoleBinding" and d["metadata"]["name"] == "stormcos:csr-signer")
signers = [r for r in role["rules"] if "signers" in r["resources"]]
assert len(signers) == 1 and sorted(signers[0]["verbs"]) == ["approve", "sign"]
assert sorted(signers[0]["resourceNames"]) == ["kubernetes.io/kube-apiserver-client",
    "kubernetes.io/kube-apiserver-client-kubelet", "kubernetes.io/kubelet-serving", "storm.io/sqlair-serving"]
assert bind["subjects"] == [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": "stormcert:csr-signer"}]
assert not any("*" in r["verbs"] or "*" in r["resources"] for r in role["rules"])
PY
    # Its NodeCertificateAuthority CRD and objects (#1736, stormcert#205).
    "$(dirname "$0")/forge-signer-check.py" --nodeca "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/84-csr-signer.yaml" \
        || fail "84-csr-signer.yaml: stormcert:csr-signer cannot register nodecertificateauthorities.storm.io or write its object (#1736)"
    echo "   csr-signer: four signers (SQLair's, #1764); NodeCertificateAuthority CRD and objects (#286, #1736)"
    # stormstorage at one address (#354): the Service and its identity's rights ship,
    # and no Endpoints, which only the leader writes. stormstorage-service.sh runs
    # them against a real apiserver.
    _ssm="$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/88-stormstorage-service.yaml"
    grep -q 'kind: Service$' "$_ssm" 2>/dev/null || fail "no 88-stormstorage-service.yaml in manifests.d (#354)"
    ! grep -q '^kind: Endpoints' "$_ssm" || fail "88-stormstorage-service.yaml ships Endpoints, which the applier would keep resetting (#354)"
    [ -s "$T/stormstorage-etcd.crt" ] || fail "no stormstorage-etcd.crt minted (#354)"
    echo "   stormstorage: Service shipped with no Endpoints; stormstorage-etcd pair minted (#354)"
    # stormstorage's token reads PVs and PVCs (stormstorage#28, #290).
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/88-storage-identities.yaml" << 'PY' || fail "88-storage-identities.yaml: kube-system/stormstorage cannot read PVs and PVCs (#290)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
role = next(d for d in docs if d["kind"] == "ClusterRole" and d["metadata"]["name"] == "stormcos:stormstorage")
assert {"persistentvolumes", "persistentvolumeclaims"} <= set(role["rules"][0]["resources"]) and set(role["rules"][0]["verbs"]) == {"get", "list", "watch"}, role
b = next(d for d in docs if d["kind"] == "ClusterRoleBinding" and d["roleRef"]["name"] == "stormcos:stormstorage")
assert {"kind": "ServiceAccount", "name": "stormstorage", "namespace": "kube-system"} in b["subjects"], b
PY
    # The engine's revoked-client list (#1723, stormblock#773): the engine gets
    # it, stormcentral writes it; that one ConfigMap in storm-block, nothing wider.
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/88-storage-identities.yaml" \
              "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/99-stormcentral-forge.yaml" << 'PY' || fail "the revoked-client list's RBAC is missing or wider than get (engine) and get/update/patch + create (stormcentral) in storm-block (#1723)"
import sys, yaml
d = {(o["kind"], o["metadata"].get("namespace"), o["metadata"]["name"]): o
     for f in sys.argv[1:] for o in yaml.safe_load_all(open(f)) if o}
cm = {"apiGroups": [""], "resources": ["configmaps"], "resourceNames": ["stormblock-revoked-clients"]}
r = d[("Role", "storm-block", "stormcos:stormblock-revoked-clients")]["rules"]
assert r == [dict(cm, verbs=["get"])], r
b = d[("RoleBinding", "storm-block", "stormcos:stormblock-revoked-clients")]
assert b["roleRef"]["name"] == "stormcos:stormblock-revoked-clients", b
assert sorted((x["namespace"], x["name"]) for x in b["subjects"]) == [("kube-system", "stormblock"), ("storm-block", "stormblock")], b
assert all(x["kind"] == "ServiceAccount" for x in b["subjects"]), b
r = d[("Role", "storm-block", "stormcentral:forge-revoked-clients")]["rules"]
assert r == [dict(cm, verbs=["get", "update", "patch"]), {"apiGroups": [""], "resources": ["configmaps"], "verbs": ["create"]}], r
b = d[("RoleBinding", "storm-block", "stormcentral:forge-revoked-clients")]
assert b["roleRef"]["name"] == "stormcentral:forge-revoked-clients", b
assert b["subjects"] == [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "stormcentral:forge"}], b
print("   revoked clients: the engine gets storm-block/stormblock-revoked-clients; stormcentral:forge gets, updates, patches it and creates configmaps there (#1723)")
PY
    echo "   storage identities: stormblock, stormdrive, stormstorage tokens minted; 88-storage-identities.yaml"
    # The NetworkPort controller (#960): its token, the CRD and its role.
    [ -s "$T/stormport.token" ] && [ "$(stat -c %a "$T/stormport.token")" = 600 ] || fail "no 0600 stormport.token (#960)"
    for f in 99-networkport-crds.yaml 99-stormport.yaml; do
        [ -e "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/$f" ] || fail "apiserver: $f not in manifests.d (#960)"
    done
    echo "   stormport: token minted (0600); NetworkPort CRD and stormport-controller in manifests.d"
    # The builder role's project (#1029): storm-build and stormcentral:builds.
    grep -q '^  name: storm-build$' "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/97-storm-build.yaml" \
        || fail "apiserver: 97-storm-build.yaml not in manifests.d (#1029)"
    # The console's identity (#802): its token, and its role in manifests.d,
    # which signs users in from storm-users and binds nothing itself.
    [ -s "$T/stormconsole.token" ] && [ "$(stat -c %a "$T/stormconsole.token")" = 600 ] || fail "no 0600 stormconsole.token (#802)"
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/89-stormconsole.yaml" << 'PY' || fail "89-stormconsole.yaml: the console's role is not as stormconsole names it (#802)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
assert not [d for d in docs if d["kind"] == "Namespace"], "storm-users is 89-storm-users.yaml's"
# Its project alone since release 2 (#1452; #1240 had kube-system's too).
sas = [{"kind": "ServiceAccount", "name": "stormconsole", "namespace": "storm-console"}]
for d in docs:
    if d["kind"].endswith("Binding"):
        assert d["subjects"] == sas, d
        assert d["roleRef"]["name"] != "cluster-admin", d
users = next(d for d in docs if d["kind"] == "Role" and d["metadata"]["name"] == "stormconsole-users")
assert users["metadata"]["namespace"] == "storm-users"
got = {(r, v) for rule in users["rules"] for r in rule["resources"] for v in rule["verbs"]}
assert got == {("serviceaccounts", "get"), ("serviceaccounts/token", "create")}, got
cr = next(d for d in docs if d["kind"] == "ClusterRole")
for rule in cr["rules"]:
    for r in rule.get("resources", []):
        assert r != "secrets", ("no cluster-wide secrets", rule)
        assert r not in ("serviceaccounts/token", "clusterrolebindings") or set(rule["verbs"]) <= {"get", "list"}, rule
    assert not {"bind", "escalate", "impersonate", "*"} & set(rule["verbs"]), rule
PY
    echo "   stormconsole: token minted (0600); 89-stormconsole.yaml: users from storm-users, no cluster-wide secrets, no bind/escalate/impersonate"
    # Live migration's credential (#682, stormstorage#117).
    [ -s "$T/vm-migration.token" ] && [ "$(stat -c %a "$T/vm-migration.token")" = 600 ] || fail "no 0600 vm-migration.token (#682)"
    echo "   vm-migration: token minted (0600)"
    # The registry's identity and its Image CRD (#1043, stormblock-registry#187).
    [ -s "$T/registry.token" ] && [ "$(stat -c %a "$T/registry.token")" = 600 ] || fail "no 0600 registry.token (#1043)"
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d" << 'PY' || fail "registry: the Image CRD or storm-registry/registry's rights are not as shipped (#1043)"
import sys, yaml
d = sys.argv[1]
crd = next(x for x in yaml.safe_load_all(open(f"{d}/95-registry-image-crd.yaml")) if x)
assert crd["metadata"]["name"] == "images.registry.storm.io" and crd["spec"]["scope"] == "Namespaced", crd["metadata"]
assert crd["spec"]["versions"][0]["subresources"] == {"status": {}}
docs = [x for x in yaml.safe_load_all(open(f"{d}/95-registry.yaml")) if x]
sas = [{"kind": "ServiceAccount", "name": "registry", "namespace": "storm-registry"}]  # its project alone (#1452)
roles = {b["roleRef"]["name"] for b in docs if b["kind"] == "ClusterRoleBinding" and b["subjects"] == sas}
assert roles == {"stormcos:registry-images", "system:registry", "stormcos:registry-engine", "system:auth-delegator"}, roles  # + #905, + #1627
cr = next(x for x in docs if x["kind"] == "ClusterRole")
got = {(r, v) for rule in cr["rules"] for r in rule["resources"] for v in rule["verbs"]}
assert ("images/status", "update") in got and ("images", "create") in got and not any(v in ("delete", "*") for _, v in got), got
PY
    echo "   registry: token minted (0600); images.registry.storm.io CRD; storm-registry/registry may write Images and their status, not delete them"
    # The RaidSet controller (#293): its token, CRDs and role.
    [ -s "$T/stormraid.token" ] && [ "$(stat -c %a "$T/stormraid.token")" = 600 ] || fail "no 0600 stormraid.token (#293)"
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d" << 'PY' || fail "stormraid CRDs or controller role missing (#293)"
import sys, yaml
d = sys.argv[1]
crds = {x["metadata"]["name"] for x in yaml.safe_load_all(open(f"{d}/94-stormraid-crds.yaml")) if x}
assert crds == {"raidsets.storage.storm.io", "raidpools.storage.storm.io", "raidspares.storage.storm.io", "raidbenches.storage.storm.io"}, crds
docs = [x for x in yaml.safe_load_all(open(f"{d}/94-stormraid.yaml")) if x]
b = next(x for x in docs if x["kind"] == "ClusterRoleBinding" and x["roleRef"]["name"] == "stormraid-controller")
assert {"kind": "ServiceAccount", "name": "stormraid", "namespace": "storm-raid"} in b["subjects"], b
PY
    echo "   stormraid: token minted; 4 CRDs (RaidBench, #856) and the controller role in manifests.d"
    # stormdrive's controller (#369): its six CRDs (Shelf, #683; HostBusAdapter and
    # CardOperation, #1242), DriveOperation's format
    # step with `protection` (stormdrive#85; a schema without it prunes it),
    # and its role bound to the identity whose token it presents.
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d" << 'PY' || fail "stormdrive CRDs or controller role missing (#369)"
import sys, yaml
d = sys.argv[1]
crds = {x["metadata"]["name"]: x for x in yaml.safe_load_all(open(f"{d}/82-stormdrive-crds.yaml")) if x}
assert set(crds) == {"drives.storage.storm.io", "driveoperations.storage.storm.io", "drivepolicies.storage.storm.io", "shelves.storage.storm.io",
                     "hostbusadapters.storage.storm.io", "cardoperations.storage.storm.io"}, sorted(crds)  # + #1242
assert "protection" in yaml.safe_dump(crds["driveoperations.storage.storm.io"]["spec"]), "DriveOperation has no protection"
# The v0.51.0 copy (#683, #1005): op details, Drive's format, pages and link, the Link column, Shelf's bays.
op = yaml.safe_dump(crds["driveoperations.storage.storm.io"]["spec"])
assert "details" in op, "DriveOperation has no op: details (#1005)"
drv = yaml.safe_dump(crds["drives.storage.storm.io"]["spec"])
for f in ("format", "pages", "linkRate", "link"):
    assert f + ":" in drv, f"Drive schema has no {f} (#683, #1005)"
cols = [c["name"] for v in crds["drives.storage.storm.io"]["spec"]["versions"] for c in v.get("additionalPrinterColumns", [])]
assert "Link" in cols, ("Drive has no Link column (#1005)", cols)
sh = yaml.safe_dump(crds["shelves.storage.storm.io"]["spec"])
for f in ("position", "through", "bays"):
    assert f + ":" in sh, f"Shelf schema has no {f} (#683)"
docs = [x for x in yaml.safe_load_all(open(f"{d}/83-stormdrive.yaml")) if x]
role = next(x for x in docs if x["kind"] == "ClusterRole" and x["metadata"]["name"] == "stormdrive-controller")
got = {(r, v) for rule in role["rules"] for r in rule["resources"] for v in rule["verbs"]}
assert {("shelves", "create"), ("shelves", "patch"), ("shelves", "list"), ("shelves/status", "patch")} <= got, "no shelves rights (#683)"
assert {("hostbusadapters", "create"), ("hostbusadapters/status", "patch"), ("cardoperations", "list"), ("cardoperations/status", "patch")} <= got, "no HostBusAdapter/CardOperation rights (#1242)"
assert ("cardoperations", "create") not in got, "the controller may create a CardOperation: a flash is storage-admin's (#1242)"
b = next(x for x in docs if x["kind"] == "ClusterRoleBinding" and x["roleRef"]["name"] == "stormdrive-controller")
assert b["subjects"] == [{"kind": "ServiceAccount", "name": "stormdrive", "namespace": ns} for ns in ("kube-system", "storm-drive")], b  # both, #1240
print("   stormdrive: 6 CRDs (Shelf, HostBusAdapter, CardOperation; DriveOperation protection and details; Drive format, pages, link, Link column) and the controller role with shelves, HBAs and card operations")
PY
    # The control plane's metrics (#384): ironprom's token and binding, and the
    # node-CA serving pairs for :10257 and :10259.
    [ -s "$T/ironprom.token" ] && [ "$(stat -c %a "$T/ironprom.token")" = 600 ] || fail "no 0600 ironprom.token (#384)"
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/95-ironprom.yaml" << 'PY' || fail "95-ironprom.yaml: storm-ironprom/ironprom is not bound to system:monitoring (#384)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
b = next(d for d in docs if d["kind"] == "ClusterRoleBinding")
assert b["roleRef"]["name"] == "system:monitoring", b
assert b["subjects"] == [{"kind": "ServiceAccount", "name": "ironprom", "namespace": "storm-ironprom"}], b  # its project alone (#1452)
PY
    for c in kube-controller-manager kube-scheduler; do
        f="$T/$c-serving.crt"
        [ -s "$f" ] && [ -s "$T/$c-serving.key" ] || fail "no $c-serving pair (#384)"
        openssl verify -CAfile "$T/ca.crt" "$f" > /dev/null || fail "$c-serving.crt does not verify against the node CA (#384)"
        openssl x509 -in "$f" -noout -purpose | grep -q '^SSL server : Yes' || fail "$c-serving.crt is not a server certificate (#384)"
        _s=$(openssl x509 -in "$f" -noout -ext subjectAltName)
        for want in DNS:localhost "IP Address:127.0.0.1" "IP Address:192.0.2.10"; do
            grep -q "$want" <<< "$_s" || fail "$c-serving.crt has no $want: $_s"
        done
    done
    echo "   control-plane metrics: ironprom.token minted, bound to system:monitoring; 10257/10259 serving pairs from the node CA"
    # sectionsystems' Event identity (#227): token minted; get nodes, create events in default.
    [ -s "$T/sectionsystems.token" ] && [ "$(stat -c %a "$T/sectionsystems.token")" = 600 ] || fail "no 0600 sectionsystems.token (#227)"
    [ -s "$T/vmimages.token" ] && [ "$(stat -c %a "$T/vmimages.token")" = 600 ] || fail "no 0600 vmimages.token (#241)"
    # cadvisor review auth, step 1 (#143, cadvisor#27): its own token, the
    # apiserver's scraper token, and a :9096 serving pair from the node CA.
    for t in cadvisor cadvisor-scraper stormfw; do
        [ -s "$T/$t.token" ] && [ "$(stat -c %a "$T/$t.token")" = 600 ] || fail "no 0600 $t.token (#143)"
    done
    f="$T/cadvisor.crt"
    [ -s "$f" ] && [ -s "$T/cadvisor.key" ] || fail "no cadvisor serving pair (#143)"
    openssl verify -CAfile "$T/ca.crt" "$f" > /dev/null || fail "cadvisor.crt does not verify against the node CA (#143)"
    openssl x509 -in "$f" -noout -purpose | grep -q '^SSL server : Yes' || fail "cadvisor.crt is not a server certificate (#143)"
    _s=$(openssl x509 -in "$f" -noout -ext subjectAltName)
    for want in DNS:localhost "IP Address:127.0.0.1" "IP Address:192.0.2.10"; do
        grep -q "$want" <<< "$_s" || fail "cadvisor.crt has no $want: $_s"
    done
    [ -f "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/96-cadvisor.yaml" ] || fail "96-cadvisor.yaml is not in the apiserver's manifests (#143)"
    grep -q 'name: machineconfigpools.machineconfiguration.openshift.io' "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/99-machineconfig.yaml" 2>/dev/null \
        && grep -q 'name: stormcos:machineconfig-writer' "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/99-machineconfig.yaml" \
        || fail "99-machineconfig.yaml (MachineConfigPool/MachineConfig, stormupdate's writer role) is not in the apiserver's manifests (#1490)"
    echo "   machineconfiguration.openshift.io (#1490): MachineConfigPool, MachineConfig and stormupdate's writer role shipped"
    echo "   cadvisor (#143 step 1): cadvisor.token, cadvisor-scraper.token, a :9096 serving pair from the node CA; 96-cadvisor.yaml shipped"
    # Step 2 (#143): with CADVISOR_TLS=1 the apiserver reads cadvisor over https
    # as cadvisor-scraper and the route is back; without it, neither (a reader
    # on https against a plain cadvisor empties metrics.k8s.io).
    _cfg="$OUT/rustkube-apiserver/etc/stormd/config.toml"
    _route="$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/85-cadvisor-route.yaml"
    if [ "${CADVISOR_TLS:-1}" = 1 ]; then
        for _f in '"--cadvisor-scheme", "https",' '"--cadvisor-ca-file", "/data/stormcert/ca.crt",' '"--cadvisor-token-file", "/data/stormcert/cadvisor-scraper.token",'; do
            grep -qF "$_f" "$_cfg" || fail "CADVISOR_TLS=1: the apiserver has no $_f (#143)"
        done
        grep -q 'storm.io/backend-protocol: https' "$_route" 2>/dev/null || fail "CADVISOR_TLS=1: no https cadvisor route (#143)"
        echo "   cadvisor (#143 step 2, on): apiserver --cadvisor-scheme https + node CA + cadvisor-scraper.token; route over https"
    else
        ! grep -q '^  "--cadvisor-' "$_cfg" || fail "the apiserver reads cadvisor over https while cadvisor is plain (#143)"
        [ ! -e "$_route" ] || fail "cadvisor is routed while it is plain and anonymous (#143)"
        echo "   cadvisor (#143 step 2, off): the apiserver reads it plain, no route"
    fi
    [ -s "$T/stormupdate.token" ] && [ "$(stat -c %a "$T/stormupdate.token")" = 600 ] || fail "no 0600 stormupdate.token (#208)"
    # Every token file tier-0 holds is exactly the token's bytes (#1626,
    # stormcert#177): kube 0.99 reads token_file without trimming, and a
    # newline in the Authorization header is refused ("invalid bearer token:
    # failed to parse header value"), which tombstoned 13.00.
    nt=0
    for _t in "$T"/*.token; do
        [ -s "$_t" ] || continue
        _last=$(tail -c 1 "$_t" | od -An -c | tr -d ' ')
        case "$_last" in
            '\n'|'\r'|'') fail "$(basename "$_t") ends with whitespace; a kube 0.99 client refuses it (#1626, stormcert#177)" ;;
        esac
        if LC_ALL=C grep -q '[[:space:]]' "$_t"; then fail "$(basename "$_t") holds whitespace (#1626)"; fi
        nt=$((nt + 1))
    done
    [ "$nt" -gt 5 ] || fail "only $nt token files minted: the check saw too few (#1626)"
    echo "   tokens (#1626): $nt token files, each exactly the token's bytes (no newline)"
    [ -s "$T/stormoptions.token" ] && [ "$(stat -c %a "$T/stormoptions.token")" = 600 ] || fail "no 0600 stormoptions.token (#346)"
    [ -s "$T/ssh-keys.token" ] && [ "$(stat -c %a "$T/ssh-keys.token")" = 600 ] || fail "no 0600 ssh-keys.token (#521)"
    python3 - "$B/etc/kubernetes/manifests.d/98-ssh-keys.yaml" << 'PY' || fail "98-ssh-keys.yaml: storm-control/ssh-keys is not limited to config maps in kube-system (#521)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
kinds = sorted(d["kind"] for d in docs)
assert kinds == ["Role", "RoleBinding", "ServiceAccount"], kinds   # no ClusterRole; its SA in storm-control alone (#1452)
role = next(d for d in docs if d["kind"] == "Role")
assert role["metadata"]["namespace"] == "kube-system"
assert role["rules"] == [{"apiGroups": [""], "resources": ["configmaps"], "verbs": ["get", "create", "update"]}], role["rules"]
rb = next(d for d in docs if d["kind"] == "RoleBinding")
assert rb["subjects"] == [{"kind": "ServiceAccount", "name": "ssh-keys", "namespace": "storm-control"}], rb["subjects"]  # its project alone (#1452)
print("   ssh-keys: token minted; config maps in kube-system only")
PY
    for f in 99-stormupdate.yaml; do [ -f "$B/etc/kubernetes/manifests.d/$f" ] || fail "rustkube-apiserver: no $f (#208)"; done
    # stormcentral's checks (#572): its forge-CA certificate's group bound to
    # exactly the checks' rights, and nothing that grants or reads secrets.
    python3 - "$B/etc/kubernetes/manifests.d/99-stormcentral-checks.yaml" << 'PY' || fail "99-stormcentral-checks.yaml: the stormcentral:checks group is not bound to exactly the checks' rights (#572)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
assert sorted(d["kind"] for d in docs) == ["ClusterRole", "ClusterRoleBinding"]
cr = next(d for d in docs if d["kind"] == "ClusterRole")
crb = next(d for d in docs if d["kind"] == "ClusterRoleBinding")
assert crb["subjects"] == [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "stormcentral:checks"}], crb["subjects"]
assert crb["roleRef"]["name"] == cr["metadata"]["name"] == "stormcentral:checks"
got = set()
for r in cr["rules"]:
    for v in r["verbs"]:
        assert v in ("get", "list", "create", "delete"), f"verb {v} (#572: no update, watch, bind, escalate or *)"
        for res in r.get("resources", []):
            for g in r["apiGroups"]:
                got.add((g, res, v))
        for u in r.get("nonResourceURLs", []):
            got.add(("url", u, v))
want = {("url", "/readyz", "get"), ("", "nodes", "list"), ("", "pods/log", "get"),
        ("apps", "daemonsets", "list"), ("apps", "deployments", "list"),
        ("kubevirt.io", "virtualmachines", "create"), ("kubevirt.io", "virtualmachines", "delete"),
        ("kubevirt.io", "virtualmachineinstances", "get"),
        ("storm.io", "cloudimages", "list"), ("storm.io", "cloudimageplacements", "list"),
        ("network.storm.io", "networkports", "list")}
want |= {("", "namespaces", v) for v in ("list", "create", "delete")}
want |= {("", "pods", v) for v in ("list", "get", "create", "delete")}
want |= {("", "persistentvolumeclaims", v) for v in ("get", "create", "delete")}
want |= {("", "configmaps", v) for v in ("list", "get", "create", "delete")}
assert got == want, (sorted(got - want), sorted(want - got))
print(f"   stormcentral:checks: group bound, {len(got)} rights = stormcentral's list, no secrets or grants (#572)")
PY
    # Zero-touch forge onboarding (#1553): stormcentral:forge files and reads
    # its own renewal CSR, and nothing else (no list, approval or delete).
    python3 - "$B/etc/kubernetes/manifests.d/99-stormcentral-forge.yaml" << 'PY' || fail "99-stormcentral-forge.yaml: issuer or named-client scopes differ (#1553, #1709, #1710)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
roles = {d["metadata"]["name"]: d for d in docs if d["kind"] == "ClusterRole"}
crbs = {d["metadata"]["name"]: d for d in docs if d["kind"] == "ClusterRoleBinding"}
assert sorted(roles) == ["stormcentral:forge", "stormcos:forge-client-map", "stormcos:forge-client-read", "stormcos:forge-client-seal"], sorted(roles)
assert sorted(crbs) == ["stormcentral:forge", "stormcentral:forge-storage-admin", "stormcos:forge-client-map", "stormcos:forge-client-read", "stormcos:forge-client-seal"], sorted(crbs)
g = [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "stormcentral:forge"}]
assert crbs["stormcentral:forge"]["subjects"] == crbs["stormcentral:forge-storage-admin"]["subjects"] == g, crbs
assert crbs["stormcentral:forge"]["roleRef"]["name"] == "stormcentral:forge"
assert crbs["stormcentral:forge-storage-admin"]["roleRef"]["name"] == "storage-admin"
assert roles["stormcentral:forge"]["rules"] == [{"apiGroups": ["certificates.k8s.io"], "resources": ["certificatesigningrequests"], "verbs": ["create", "get"]}]
for scope in ("read", "map", "seal"):
    n = "stormcos:forge-client-" + scope
    assert roles[n]["rules"] == [{"apiGroups": ["storage.storm.io"], "resources": ["forge-clients"], "verbs": [scope]}], roles[n]
    assert crbs[n]["roleRef"]["name"] == n and crbs[n]["subjects"] == [{"apiGroup": "rbac.authorization.k8s.io", "kind": "Group", "name": "stormcentral:forge-client:" + scope}], crbs[n]
assert not any(s.get("name") in ("stormcentral:credential", "stormcentral:scope:seal") for b in crbs.values() for s in b.get("subjects", [])), crbs
# Its only namespaced grant: the engine's revoked-client list (#1723), checked in full with 88's.
assert sorted((o["kind"], o["metadata"]["namespace"], o["metadata"]["name"]) for o in docs if o["kind"] in ("Role", "RoleBinding")) == \
    [("Role", "storm-block", "stormcentral:forge-revoked-clients"), ("RoleBinding", "storm-block", "stormcentral:forge-revoked-clients")]
print("   forge: issuer storage-admin unchanged; named client scopes kept; the retired sc-cred groups have no binding (#1709, #1710)")
PY
    # stormcert signs that group only by its two seeded Policies (#1553, stormcert#171).
    python3 - "$B/etc/stormcert-server.toml" << 'PY' || fail "rustkube-apiserver: stormcert-server.toml forge policies are missing or wider than the issuer and named-client contracts (#1553, #1709)"
import sys, tomllib
c = tomllib.load(open(sys.argv[1], "rb"))
pol = {p["name"]: p for p in c.get("policy", [])}
assert sorted(pol) == ["ktest-fleet", "ktest-fleet-issuer-bootstrap", "sqlair-operator-serving", "stormcentral-forge-first", "stormcentral-forge-named-client", "stormcentral-forge-renew"], sorted(pol)
# SQLair's (#1764): exactly the scope SECURITY.md states; sqlair-signer.sh runs it.
q = pol["sqlair-operator-serving"]
assert q["signer"] == "storm.io/sqlair-serving" and c["csr-signer"]["signers"]["storm.io/sqlair-serving"] == "root", q
assert q["matches"] == {"requesterGroups": ["system:serviceaccounts:kube-system"],
                        "requesterUsernames": ["system:serviceaccount:kube-system:sqlair-operator"], "usages": ["serverAuth"]}, q
assert q["allow"] == {"dnsPattern": r"[a-z0-9]([-a-z0-9]*[a-z0-9])?\.[a-z0-9]([-a-z0-9]*[a-z0-9])?\.svc(\.cluster\.local)?",
                      "dnsExclude": ["kubernetes.default.svc", "kubernetes.default.svc.cluster.local"],
                      "dnsSuffixes": ["svc", "svc.cluster.local"], "maxDuration": "720h"}, q
assert "delegate" not in q, q
# ktest's issuer (#1826): .g16.lo only, and its bootstrap only its own CN;
# ktest-fleet-policy.sh runs both.
k = {x: v for x, v in pol["ktest-fleet"].items() if x != "name"}
assert k == {"signer": "root", "matches": {"requesterGroups": ["ktest:fleet-issuer"], "requesterUsernames": ["ktest-fleet-issuer"]},
             "allow": {"dnsSuffixes": [".g16.lo"], "maxDuration": "720h"}, "delegate": {"issue": True, "revoke": True}}, k
k = {x: v for x, v in pol["ktest-fleet-issuer-bootstrap"].items() if x != "name"}
assert k == {"signer": "root", "matches": {"requesterGroups": ["stormcert:admins"], "usages": ["clientAuth"], "subjectPattern": "^ktest-fleet-issuer$"},
             "allow": {"subjectPattern": "^ktest-fleet-issuer$", "organizations": ["ktest:fleet-issuer"], "noSans": True, "maxDuration": "720h"}}, k
want_allow = {"subjectPattern": "^stormcentral$", "organizations": ["stormcentral:forge"], "noSans": True, "maxDuration": "720h"}
for name, m in (("stormcentral-forge-first", {"requesterGroups": ["system:bootstrappers:stormcentral"], "usages": ["clientAuth"]}),
                ("stormcentral-forge-renew", {"requesterGroups": ["stormcentral:forge"], "usages": ["clientAuth"], "subjectPattern": "^stormcentral$"})):
    p = pol[name]
    assert p["signer"] == "kubernetes.io/kube-apiserver-client", p
    assert p["matches"] == m, p
    assert p["allow"] == want_allow, p
    assert "delegate" not in p, p
assert c["csr-signer"]["signers"]["kubernetes.io/kube-apiserver-client"] == "root"
n = pol["stormcentral-forge-named-client"]
assert n["signer"] == "kubernetes.io/kube-apiserver-client", n
assert n["matches"] == {"requesterGroups": ["stormcentral:forge"], "usages": ["clientAuth"], "subjectPattern": "^forge-client:"}, n
assert n["allow"] == {"subjectPattern": "^forge-client:[a-z0-9][a-z0-9-]{0,62}$", "organizations": ["stormcentral:forge-client:read", "stormcentral:forge-client:map", "stormcentral:forge-client:seal"], "noSans": True, "maxDuration": "720h", "refuseOverMaxDuration": True}, n
assert n["delegate"] == {"revoke": True}, n
print("   stormcert: issuer unchanged; named clients limited to forge-client:<name>, read/map/seal O, no SANs, 720h refused over; each policy matches its own CNs (#1712); stormcentral revokes only named clients (#1709)")
PY
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/96-sectionsystems.yaml" << 'PY' || fail "96-sectionsystems.yaml: storm-sectionsystems/sectionsystems cannot get nodes or create events in default (#227)"
import sys, yaml
docs = [d for d in yaml.safe_load_all(open(sys.argv[1])) if d]
sa = {"kind": "ServiceAccount", "name": "sectionsystems", "namespace": "storm-sectionsystems"}
cr = next(d for d in docs if d["kind"] == "ClusterRole")
assert cr["rules"] == [{"apiGroups": [""], "resources": ["nodes"], "verbs": ["get"]}], cr
r = next(d for d in docs if d["kind"] == "Role")
assert r["metadata"]["namespace"] == "default" and r["rules"][0]["resources"] == ["events"] and "create" in r["rules"][0]["verbs"], r
for k in ("ClusterRoleBinding", "RoleBinding"):
    b = next(d for d in docs if d["kind"] == k)
    assert sa in b["subjects"], b
PY
    echo "   sectionsystems: token minted; get nodes, create events in default"
    # kube-dns forwards CoreDNS's metrics port (#152).
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/80-coredns.yaml" << 'PY' || fail "80-coredns.yaml: kube-dns has no 9153 metrics port (#152)"
import sys, yaml
svc = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "Service" and d["metadata"]["name"] == "kube-dns")
assert any(p.get("port") == 9153 and p.get("protocol", "TCP") == "TCP" for p in svc["spec"]["ports"]), svc["spec"]["ports"]
PY
    python3 - "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/80-coredns.yaml" << 'PY' || fail "80-coredns.yaml: CoreDNS has no /health liveness and /ready readiness (#377)"
import sys, yaml
c = next(d for d in yaml.safe_load_all(open(sys.argv[1])) if d and d["kind"] == "Deployment")["spec"]["template"]["spec"]["containers"][0]
assert c["livenessProbe"]["httpGet"] == {"path": "/health", "port": 8080, "scheme": "HTTP"}, c.get("livenessProbe")
assert c["readinessProbe"]["httpGet"] == {"path": "/ready", "port": 8181, "scheme": "HTTP"}, c.get("readinessProbe")
PY
    echo "   coredns (#377): liveness /health :8080, readiness /ready :8181"
    # The engine's serving pair (#374): from the node CA, serverAuth, for the
    # node's address and loopback; 0600 key; no engine config names it yet.
    # (These pairs carry no EKU extension: -purpose is what says server.)
    openssl verify -CAfile "$T/ca.crt" "$T/stormblock.crt" > /dev/null || fail "stormblock.crt does not verify against the node CA (#374)"
    openssl x509 -in "$T/stormblock.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "stormblock.crt is no server certificate (#374)"
    openssl x509 -in "$T/stormblock.crt" -noout -ext subjectAltName | grep -q 'IP Address:127.0.0.1' || fail "stormblock.crt does not name 127.0.0.1 (#374)"
    [ "$(stat -c %a "$T/stormblock.key")" = 600 ] || fail "stormblock.key is not 0600 (#374)"
    # The node registry's serving pair (#355): from the node CA, a server
    # certificate for the node's name and address and loopback.
    openssl verify -CAfile "$T/ca.crt" "$T/registry.crt" > /dev/null || fail "registry.crt does not verify against the node CA (#355)"
    openssl x509 -in "$T/registry.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "registry.crt is not a server certificate (#355)"
    rsan=$(openssl x509 -in "$T/registry.crt" -noout -ext subjectAltName)
    for want in DNS:stage-node DNS:localhost "IP Address:192.0.2.10" "IP Address:127.0.0.1"; do
        grep -q "$want" <<< "$rsan" || fail "registry.crt has no $want (#355)"
    done
    [ "$(stat -c %a "$T/registry.key")" = 600 ] || fail "registry.key is not 0600 (#355)"
    grep -q 'DNS:registry.storm-registry.svc' <<< "$rsan" || fail "registry.crt has no DNS:registry.storm-registry.svc, which the aggregator verifies (#1557)"
    echo "   registry (#355, #1557): serving pair from the node CA for the node, its address, loopback and registry.storm-registry.svc"
    # The apiserver's front-proxy pair (#1557): a node-CA client certificate,
    # CN front-proxy-client and no organisation (no one's group, no admin).
    openssl verify -CAfile "$T/ca.crt" "$T/front-proxy-client.crt" > /dev/null || fail "front-proxy-client.crt does not verify against the node CA (#1557)"
    openssl x509 -in "$T/front-proxy-client.crt" -noout -purpose | grep -q '^SSL client : Yes' || fail "front-proxy-client.crt is not a client certificate (#1557)"
    fsubj=$(openssl x509 -in "$T/front-proxy-client.crt" -noout -subject -nameopt RFC2253)
    [ "$fsubj" = "subject=CN=front-proxy-client" ] || fail "front-proxy-client.crt: $fsubj, want CN front-proxy-client and no organisation (#1557)"
    echo "   front proxy (#1557): client pair CN=front-proxy-client from the node CA"
    # stormupdate's aggregated listener (#1637): a node-CA server pair naming
    # stormupdate.storm-update.svc, which the aggregator verifies.
    openssl verify -CAfile "$T/ca.crt" "$T/stormupdate.crt" > /dev/null || fail "stormupdate.crt does not verify against the node CA (#1637)"
    openssl x509 -in "$T/stormupdate.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "stormupdate.crt is not a server certificate (#1637)"
    openssl x509 -in "$T/stormupdate.crt" -noout -ext subjectAltName | grep -q 'DNS:stormupdate.storm-update.svc' \
        || fail "stormupdate.crt has no DNS:stormupdate.storm-update.svc (#1637)"
    echo "   stormupdate (#1637): serving pair from the node CA naming stormupdate.storm-update.svc"
    # stormgit's HTTPS pair (#1542): server names for the Service only.
    openssl verify -CAfile "$T/ca.crt" "$T/stormgit.crt" > /dev/null || fail "stormgit.crt does not verify against the node CA (#1542)"
    openssl x509 -in "$T/stormgit.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "stormgit.crt is not a server certificate (#1542)"
    gsan=$(openssl x509 -in "$T/stormgit.crt" -noout -ext subjectAltName)
    for want in DNS:stormgit.stormgit.svc DNS:stormgit.stormgit.svc.cluster.local; do
        grep -q "$want" <<< "$gsan" || fail "stormgit.crt has no $want (#1542)"
    done
    echo "   stormgit (#1542): serving pair from the node CA for stormgit.stormgit.svc[.cluster.local]"
    # vmimages' serving pair (#320): from the node CA, a server certificate for
    # the node's name and address and loopback.
    openssl verify -CAfile "$T/ca.crt" "$T/vmimages.crt" > /dev/null || fail "vmimages.crt does not verify against the node CA (#320)"
    openssl x509 -in "$T/vmimages.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "vmimages.crt is not a server certificate (#320)"
    vsan=$(openssl x509 -in "$T/vmimages.crt" -noout -ext subjectAltName)
    for want in DNS:stage-node DNS:localhost "IP Address:192.0.2.10" "IP Address:127.0.0.1"; do
        grep -q "$want" <<< "$vsan" || fail "vmimages.crt has no $want (#320)"
    done
    [ -f "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/89-vmimages-console.yaml" ] || fail "no 89-vmimages-console.yaml (#320)"
    # What the console presents to :9099 (stormconsole#55): the real minted pair
    # is a client certificate of the node CA whose CN is the user the manifest
    # grants. vmimages takes the CN as the user and each O as a group.
    openssl verify -CAfile "$T/ca.crt" "$T/stormconsole-client.crt" > /dev/null || fail "stormconsole-client.crt does not verify against the node CA (#320)"
    openssl x509 -in "$T/stormconsole-client.crt" -noout -purpose | grep -q '^SSL client : Yes' || fail "stormconsole-client.crt is not a client certificate (#320)"
    csubj=$(openssl x509 -in "$T/stormconsole-client.crt" -noout -subject -nameopt RFC2253)
    [ "$csubj" = "subject=CN=stormconsole" ] || fail "stormconsole-client.crt: $csubj, want CN stormconsole and no organisation (#320)"
    grep -q 'kind: User, name: stormconsole }' "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/89-vmimages-console.yaml" \
        || fail "89-vmimages-console.yaml does not grant User stormconsole (#320)"
    # stormdrive's serving pair and the scraper's client pair (#352).
    openssl verify -CAfile "$T/ca.crt" "$T/stormdrive.crt" > /dev/null || fail "stormdrive.crt does not verify against the node CA (#352)"
    openssl x509 -in "$T/stormdrive.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "stormdrive.crt is not a server certificate (#352)"
    openssl x509 -in "$T/stormdrive.crt" -noout -ext subjectAltName | grep -q 'IP Address:127.0.0.1' || fail "stormdrive.crt has no 127.0.0.1, which the router verifies (#352)"
    openssl verify -CAfile "$T/ca.crt" "$T/ironprom-client.crt" > /dev/null && openssl x509 -in "$T/ironprom-client.crt" -noout -purpose | grep -q '^SSL client : Yes' \
        || fail "no node-CA client pair for ironprom (#352)"
    echo "   stormdrive: serving pair (127.0.0.1 SAN); ironprom: client pair"
    # The router's wildcard pair (#363).
    openssl verify -CAfile "$T/ca.crt" "$T/router.crt" > /dev/null || fail "router.crt does not verify against the node CA (#363)"
    rsan=$(openssl x509 -in "$T/router.crt" -noout -ext subjectAltName)
    for want in 'DNS:\*\.storm1\.g8\.lo' DNS:stage-node "IP Address:192.0.2.10"; do
        grep -q "$want" <<< "$rsan" || fail "router.crt has no $want: $rsan (#363)"
    done
    echo "   router: *.storm1.g8.lo from the node CA"
    # Cilium's listeners (#327): Hubble's server with the name Hubble clients
    # verify, the two metrics listeners for loopback scrapes, relay's client.
    # stormd's serving pair (#371): the node's name, address and loopback.
    openssl verify -CAfile "$T/ca.crt" "$T/stormd.crt" > /dev/null || fail "stormd.crt does not verify against the node CA (#371)"
    ssan=$(openssl x509 -in "$T/stormd.crt" -noout -ext subjectAltName)
    for want in DNS:stage-node "IP Address:192.0.2.10" "IP Address:127.0.0.1"; do grep -q "$want" <<< "$ssan" || fail "stormd.crt has no $want (#371)"; done
    echo "   stormd: serving pair for every process API on the node"
    # fastetcd's peer pair (#350): both EKUs and the node's names, from the node CA.
    openssl verify -CAfile "$T/ca.crt" "$T/etcd-peer.crt" > /dev/null || fail "etcd-peer.crt does not verify against the node CA (#350)"
    peku=$(openssl x509 -in "$T/etcd-peer.crt" -noout -ext extendedKeyUsage)
    grep -q 'TLS Web Server' <<< "$peku" && grep -q 'TLS Web Client' <<< "$peku" || fail "etcd-peer.crt lacks serverAuth or clientAuth (#350): $peku"
    psan=$(openssl x509 -in "$T/etcd-peer.crt" -noout -ext subjectAltName)
    for want in DNS:stage-node "IP Address:192.0.2.10"; do grep -q "$want" <<< "$psan" || fail "etcd-peer.crt has no $want (#350)"; done
    echo "   etcd-peer: serverAuth + clientAuth, node name and address, from the node CA"
    for c in hubble-server hubble-metrics cilium-operator-metrics hubble-relay-client; do
        openssl verify -CAfile "$T/ca.crt" "$T/$c.crt" > /dev/null || fail "$c.crt does not verify against the node CA (#327)"
        [ "$(stat -c %a "$T/$c.key")" = 600 ] || fail "$c.key is not 0600 (#327)"
    done
    hsan=$(openssl x509 -in "$T/hubble-server.crt" -noout -ext subjectAltName)
    for want in 'DNS:\*\.default\.hubble-grpc\.cilium\.io' DNS:stage-node 'IP Address:127.0.0.1'; do
        grep -q "$want" <<< "$hsan" || fail "hubble-server.crt has no $want: $hsan (#327)"
    done
    openssl x509 -in "$T/hubble-relay-client.crt" -noout -ext extendedKeyUsage | grep -q 'TLS Web Client' \
        || fail "hubble-relay-client.crt is not a client certificate (#327)"
    # #559: stormcert.toml is config.toml less the apiserver (a static pod),
    # renew after every mint, every depends_on inside it, the control plane reported.
    python3 - "$OUT/rustkube-apiserver" << 'PY' || fail "rustkube-apiserver: stormcert.toml is not config.toml less the apiserver (#559)"
import sys, tomllib
a = sys.argv[1]
full = tomllib.load(open(f"{a}/etc/stormd/config.toml", "rb"))
sc = tomllib.load(open(f"{a}/etc/stormd/stormcert.toml", "rb"))
fn = [p["name"] for p in full["process"]]; sn = [p["name"] for p in sc["process"]]
assert sn == [n for n in fn if n != "apiserver"], (fn, sn)
assert sc["general"]["name"] == "stormcert" and sc["api_health"]["state_file"] == "/run/stormpump/health.d/stormcert.json"
st = next(p for p in sc["process"] if p["name"] == "stormcert")
rep = {x["name"]: x for x in st.get("api", [])}
for n in ("fastetcd-readyz", "apiserver-namespace-default", "controller-manager-healthz", "scheduler-healthz"):
    assert n in rep and "restart_after_stalled_secs" not in rep[n], f"{n}: not reported, or acted on"
print(f"   stormcert.toml: {len(sn)} processes, no apiserver, renew after every mint; 4 control-plane APIs reported, never restarted")
PY
    # #1842: both configs carry the log limits, and this stormd keeps to them.
    # stormcert.toml is made before they are added, and forge1's had none.
    for c in config stormcert; do
        deploy/test/stormd-log-limits.sh "$OUT/rustkube-apiserver" "$OUT/rustkube-apiserver/etc/stormd/$c.toml" \
            || fail "rustkube-apiserver: $c.toml's log limits (#1842)"
    done
    # The API VIP (#362): the golden's own stormd and agent, with and without it.
    deploy/test/vip-san.sh "$OUT/rustkube-apiserver" || fail "rustkube-apiserver: the API VIP in the certificate (#362)"
    # #371: with TLS on (STORMD_API_TLS=1), a first boot through the golden's own
    # stormd and mints; off, the golden's stormd names no pair.
    if [ "${STORMD_API_TLS:-0}" = 1 ]; then
        deploy/test/stormd-tls.sh "$OUT/rustkube-apiserver" "$OUT/rustkube-apiserver/etc/stormd/stormcert.toml" || fail "rustkube-apiserver: stormd TLS (#371)"
    else
        ! grep -q '^tls_cert_file' "$OUT/rustkube-apiserver/etc/stormd/stormcert.toml" || fail "rustkube-apiserver: stormd TLS is on with the switch off (#371)"
    fi
    # #327: the four pairs become kube-system Secrets, cilium only, as cilium-certs;
    # no shell (the golden has none, #579); --only-if-exists exits 0 off cilium.
    golden_cat rustkube-apiserver ./etc/stormd/config.toml | python3 -c '
import sys, tomllib
procs = tomllib.load(sys.stdin.buffer)["process"]
names = [p["name"] for p in procs]
want = {"hubble-server": "hubble-server-certs", "hubble-metrics": "hubble-metrics-server-certs",
        "cilium-operator-metrics": "cilium-operator-metrics-certs", "hubble-relay-client": "hubble-relay-client-certs"}
assert "stormcert-sa-cilium-certs" in names
w = [f"cilium-secret-{p}" for p in want]
assert all(n in names for n in w), names
by = {p["name"]: p for p in procs}
for pair, secret in want.items():
    p = by[f"cilium-secret-{pair}"]
    assert p["command"] == "/usr/bin/stormcert-agent", p["command"]
    assert p["args"][p["args"].index("--name") + 1] == secret
    a = p["args"]; assert a[a.index("--only-if-exists") + 1] == "/pallets/cilium/usr", p
    assert p["on_failure"] == "restart" and "stormcert-sa-cilium-certs" in p["depends_on"], p
    # #582: they start only once the apiserver listens, after renew.
    assert "apiserver-listening" in p["depends_on"], p["depends_on"]
    assert names.index(p["name"]) > names.index("stormcert-renew"), "a writer before renew holds it back (#582)"
g = by["apiserver-listening"]
assert g["command"] == "/usr/bin/sleep" and g["ready_probe"] == {"type": "tcp", "port": 6443, "interval_secs": 2}, g
# #904: sleep stops at 60 s (stormd#67); a window shorter than that never reaches max_restarts.
assert g.get("restart_window_secs", 3600) < 60, ("apiserver-listening is stopped after 10 minutes of 60 s exits (#904)", g)
assert names.index("apiserver-listening") > names.index("stormcert-renew"), "the gate before renew (#582)"
print("   cilium Secrets: 4 writers, no shell, --only-if-exists /pallets/cilium/usr + cilium-certs token; after renew, once :6443 listens (#582)")
' || fail "rustkube-apiserver: Cilium's TLS Secrets are not written (#327, #579)"
    [ "$(readlink "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/59-cilium-certs.yaml")" = /pallets/cilium/usr/../../../etc/kubernetes/network/cilium/59-cilium-certs.yaml ] \
        || fail "rustkube-apiserver: 59-cilium-certs.yaml is not a cilium-only manifest (#327)"
    echo "   cilium: hubble-server (*.default.hubble-grpc.cilium.io), hubble/operator metrics, relay client from the node CA"
    echo "   vmimages: serving pair from the node CA; the console's user may use cloudimages"
    # The console's own bearer (#200): minted per node, 0600, never in a golden.
    [ -s "$T/console-admin.token" ] || fail "no console-admin.token (#200)"
    [ "$(stat -c %a "$T/console-admin.token")" = 600 ] || fail "console-admin.token is not 0600"
    # The kubelet's serving pair (#81): the node CA, a server certificate,
    # for the node's name and address.
    openssl verify -CAfile "$T/ca.crt" "$T/kubelet-serving.crt" > /dev/null \
        || fail "kubelet-serving.crt does not verify against the node CA"
    openssl x509 -in "$T/kubelet-serving.crt" -noout -purpose | grep -q '^SSL server : Yes' \
        || fail "kubelet-serving.crt is not a server certificate"
    san=$(openssl x509 -in "$T/kubelet-serving.crt" -noout -ext subjectAltName)
    for want in DNS:stage-node "IP Address:192.0.2.10" "IP Address:127.0.0.1"; do
        grep -q "$want" <<< "$san" || fail "kubelet-serving.crt has no $want: $san"
    done
    echo "   kubelet-serving: $(tr -d '\n' <<< "$san" | sed 's/.*Alternative Name: *//')"
    # stormcluster's :9102 pairs (#279): a server pair naming the node, and a
    # client pair in the group stormcluster:nodes, both from the node CA.
    for f in stormcluster-serving stormcluster-client; do
        [ -s "$T/$f.crt" ] && [ -s "$T/$f.key" ] || fail "no $f pair (#279)"
        openssl verify -CAfile "$T/ca.crt" "$T/$f.crt" > /dev/null || fail "$f.crt does not verify against the node CA (#279)"
    done
    openssl x509 -in "$T/stormcluster-serving.crt" -noout -purpose | grep -q '^SSL server : Yes' \
        || fail "stormcluster-serving.crt is not a server certificate (#279)"
    _ssan=$(openssl x509 -in "$T/stormcluster-serving.crt" -noout -ext subjectAltName)
    for want in DNS:stage-node DNS:localhost "IP Address:192.0.2.10" "IP Address:127.0.0.1"; do
        grep -q "$want" <<< "$_ssan" || fail "stormcluster-serving.crt has no $want: $_ssan"
    done
    _csub=$(openssl x509 -in "$T/stormcluster-client.crt" -noout -subject -nameopt RFC2253)
    grep -q 'CN=stormcluster:stage-node' <<< "$_csub" && grep -q 'O=stormcluster:nodes' <<< "$_csub" \
        || fail "stormcluster-client.crt subject is not CN stormcluster:<node>, O stormcluster:nodes: $_csub"
    openssl x509 -in "$T/stormcluster-client.crt" -noout -purpose | grep -q '^SSL client : Yes' \
        || fail "stormcluster-client.crt is not a client certificate (#279)"
    echo "   stormcluster: serving pair ($(tr -d '\n' <<< "$_ssan" | sed 's/.*Alternative Name: *//')), client $_csub"
    # The console's :9094 serving pair (#200): the node's names, loopback.
    [ -s "$T/stormconsole-serving.crt" ] && [ -s "$T/stormconsole-serving.key" ] || fail "no stormconsole-serving pair (#200)"
    [ "$(stat -c %a "$T/stormconsole-serving.key")" = 600 ] || fail "stormconsole-serving.key is not 0600 (#200)"
    openssl verify -CAfile "$T/ca.crt" "$T/stormconsole-serving.crt" > /dev/null || fail "stormconsole-serving.crt does not verify against the node CA (#200)"
    openssl x509 -in "$T/stormconsole-serving.crt" -noout -purpose | grep -q '^SSL server : Yes' || fail "stormconsole-serving.crt is not a server certificate (#200)"
    _csan=$(openssl x509 -in "$T/stormconsole-serving.crt" -noout -ext subjectAltName)
    for want in DNS:stage-node DNS:localhost "IP Address:192.0.2.10" "IP Address:127.0.0.1"; do
        grep -q "$want" <<< "$_csan" || fail "stormconsole-serving.crt has no $want: $_csan"
    done
    echo "   stormconsole: serving pair ($(tr -d '\n' <<< "$_csan" | sed 's/.*Alternative Name: *//'))"
    # stormcert's serving certificate names the --tls-name address (#148): the staged server against the
    # scratch tier-0 the one-shots minted above, on loopback, for a moment.
    if true; then
        "$OUT/rustkube-apiserver/usr/bin/stormcert" --tier cluster --data-dir "$T" --tier0 "$T" \
            --listen 127.0.0.1:19098 --tls-name 192.0.2.10 > "$WORK/stormcert-srv.log" 2>&1 & _scp=$!
        # Wait for a certificate that parses and names the address, not just a
        # file that exists: a non-empty server.crt can still be mid-write, and a
        # busy build box can take longer than 20 s to start the server.
        _san=no
        for _i in $(seq 300); do
            openssl x509 -in "$T/tls/server.crt" -noout -ext subjectAltName 2>/dev/null | grep -q "IP Address:192.0.2.10" \
                && { _san=yes; break; }
            sleep 0.2
        done
        kill "$_scp" 2>/dev/null; wait "$_scp" 2>/dev/null || true   # 143, the TERM above: not a failure
        [ "$_san" = yes ] \
            || fail "stormcert: its serving certificate does not name the --tls-name address (#148): $(tail -3 "$WORK/stormcert-srv.log")"
        # Signed by the node CA (#289): the served certificate verifies against tier-0's ca.crt.
        openssl verify -CAfile "$T/ca.crt" "$T/tls/server.crt" > /dev/null 2>&1 \
            || fail "stormcert: its serving certificate does not chain to tier-0's ca.crt (#289): $(openssl verify -CAfile "$T/ca.crt" "$T/tls/server.crt" 2>&1 | tail -2)"
        echo "   stormcert: serving certificate names 192.0.2.10 and chains to tier-0's ca.crt"
        # The external CSR signer (#286): its identity is minted, and the
        # golden's own stormcert-server.toml starts the server and keeps it
        # up with no apiserver to talk to (the CSR loop just retries).
        _ssub=$(openssl x509 -in "$T/stormcert-signer.crt" -noout -subject -nameopt RFC2253 2>/dev/null)
        grep -q 'CN=stormcert:csr-signer' <<< "$_ssub" || fail "no stormcert-signer.crt with CN stormcert:csr-signer (#286): $_ssub"
        openssl x509 -in "$T/stormcert-signer.crt" -noout -purpose | grep -q '^SSL client : Yes' \
            || fail "stormcert-signer.crt is not a client certificate (#286)"
        golden_cat rustkube-apiserver ./etc/stormcert-server.toml | sed "s#/data/stormcert#$T#g" > "$WORK/stormcert-server.toml"
        for want in '\[csr-signer\]' '"kubernetes.io/kube-apiserver-client" = "root"' \
                    '"kubernetes.io/kube-apiserver-client-kubelet" = "root"' '"kubernetes.io/kubelet-serving" = "root"' \
                    '"storm.io/sqlair-serving" = "root"'; do
            grep -q "$want" "$WORK/stormcert-server.toml" || fail "stormcert-server.toml lacks $want (#286)"
        done
        # [forge] (#490). The server below must come up on it with no apiserver: it
        # writes the CRL the apiserver waits for (#481, stormcert#135), which the
        # checks below read, or a first boot never comes up.
        "$(dirname "$0")/forge-signer-check.py" --config "$WORK/stormcert-server.toml" "$T" \
            || fail "stormcert-server.toml: [forge] is not its engine on loopback, its bearer and the apiserver's CA (#490)"
        grep -q 'env = { HOSTNAME = "${NODE_NAME}" }' <<< "$(golden_cat rustkube-apiserver ./etc/stormd/stormcert.toml)" \
            || fail "the stormcert process does not set HOSTNAME: [forge]'s own node name would be wrong (#490)"
        grep -q '"--config", "/etc/stormcert-server.toml"' <<< "$(golden_cat rustkube-apiserver ./etc/stormd/stormcert.toml)" \
            || fail "the stormcert process does not read /etc/stormcert-server.toml (#286)"
        "$OUT/rustkube-apiserver/usr/bin/stormcert" --config "$WORK/stormcert-server.toml" --tier cluster --data-dir "$T" \
            --tier0 "$T" --listen 127.0.0.1:19099 --tls-name 192.0.2.10 > "$WORK/stormcert-csr.log" 2>&1 & _scp=$!
        sleep 8
        kill -0 "$_scp" 2>/dev/null || fail "stormcert with the golden's stormcert-server.toml did not stay up (#286): $(tail -5 "$WORK/stormcert-csr.log")"
        # Its [[policy]] entries seeded at start (#1553, stormcert#129): a bad one
        # would have stopped the server above; this is the server naming them.
        _seed=$(grep 'policies from \[\[policy\]\]' "$WORK/stormcert-csr.log" || true)
        grep -q 'stormcentral-forge-first' <<< "$_seed" && grep -q 'stormcentral-forge-renew' <<< "$_seed" \
            && grep -q 'stormcentral-forge-named-client' <<< "$_seed" \
            && grep -q 'ktest-fleet' <<< "$_seed" && grep -q 'ktest-fleet-issuer-bootstrap' <<< "$_seed" \
            || fail "stormcert did not seed the issuer, named-client and ktest Policies from the golden's config (#1553, #1709, #1826): ${_seed:-no seed line}"
        echo "   stormcert: seeded at start: $(sed 's/.*policies from/policies from/' <<< "$_seed" | head -1)"
        # The same policies judging requests (#1709, #1712, stormcert#188):
        # stormcentral renews beside the named-client policy, a named client
        # issues inside its bounds only, and stormcentral's delegated revoke
        # reaches named clients and nothing else.
        bash "$(dirname "$0")/named-client-policies.sh" "$OUT/rustkube-apiserver/usr/bin/stormcert" \
            "$OUT/rustkube-apiserver/etc/stormcert-server.toml" \
            || fail "stormcert: the golden's stormcentral Policies do not issue, refuse and revoke as #1709 and #1712 need"
        # ktest's delegated fleet issuer beside them (#1826, stormcert#223).
        bash "$(dirname "$0")/ktest-fleet-policy.sh" "$OUT/rustkube-apiserver/usr/bin/stormcert" \
            "$OUT/rustkube-apiserver/etc/stormcert-server.toml" \
            || fail "stormcert: the golden's ktest-fleet Policy does not issue, refuse and revoke as #1826 needs"
        # SQLair's serving signer on a real rustkube (#1764, stormcert#220): this
        # golden's stormcert, agent, apiserver, config and signer RBAC; fastetcd
        # from SC_TOOLS or this stage. CSRs filed with real ServiceAccount tokens.
        _fe=${FASTETCD_BIN:-$OUT/fastetcd/usr/bin/fastetcd}
        if [ -x "$_fe" ]; then
            _rb="$OUT/rustkube-apiserver/usr/bin"
            bash "$(dirname "$0")/sqlair-signer.sh" "$_rb/stormcert" "$_rb/stormcert-agent" "$_rb/kube-apiserver" "$_fe" \
                "$OUT/rustkube-apiserver/etc/stormcert-server.toml" \
                "$OUT/rustkube-apiserver/etc/kubernetes/manifests.d/84-csr-signer.yaml" \
                || fail "stormcert: the golden does not sign SQLair's serving CSR, or signs one it must deny (#1764)"
        else
            echo "   sqlair-signer.sh skipped: no fastetcd (SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd or ONLY=... fastetcd)"
        fi
        # The pairs stormcentral dials from off the node name the node's own
        # names and every global address (#1553, stormcert#173, stormblock#662),
        # and the image's agent takes the flag: a pair it minted here names this
        # build VM's hostname and its address on the default route.
        python3 - "$OUT/rustkube-apiserver/etc/stormd/config.toml" << 'PY' || fail "rustkube-apiserver: a serving pair dialled from off the node (apiserver, stormblock, stormdrive, stormd, registry, vmimages, cadvisor, router) lacks --node-names (#1553, #1740)"
import sys, tomllib
procs = {p["name"]: p for p in tomllib.load(open(sys.argv[1], "rb"))["process"]}
off_node = ("stormcert-init", "stormcert-serving-stormblock", "stormcert-serving-stormdrive", "stormcert-serving-stormd",
            "stormcert-serving-registry", "stormcert-serving-vmimages", "stormcert-serving-cadvisor", "stormcert-serving-router")
for n in off_node:
    a = procs[n]["args"]
    assert a[a.index("--tier0") + 2] == "serving" and "--node-names" in a, (n, a)
# The registry keeps the name the aggregator verifies it by (#1557).
assert "registry.storm-registry.svc" in procs["stormcert-serving-registry"]["args"][procs["stormcert-serving-registry"]["args"].index("--dns") + 1]
print("   serving pairs with --node-names: apiserver, stormblock, stormdrive, stormd, registry, vmimages, cadvisor, router (#1553, #1740)")
PY
        mkdir -p "$WORK/node-names"
        "$OUT/rustkube-apiserver/usr/bin/stormcert-agent" --tier0 "$T" serving --cn stormblock --dns localhost --ip 127.0.0.1 \
            --node-names --out-dir "$WORK/node-names" > "$WORK/node-names.log" 2>&1 \
            || fail "the image's stormcert-agent refused serving --node-names (#1553, stormcert#173): $(tail -3 "$WORK/node-names.log")"
        _sans=$(openssl x509 -in "$WORK/node-names/stormblock.crt" -noout -ext subjectAltName 2>/dev/null | tail -1)
        _addr=$(ip -4 route get 1.1.1.1 2>/dev/null | grep -o 'src [0-9.]*' | cut -d' ' -f2)
        grep -q "DNS:$(hostname -s)\b" <<< "$_sans" && { [ -z "$_addr" ] || grep -q "IP Address:$_addr\b" <<< "$_sans"; } \
            || fail "serving --node-names did not name this VM's hostname $(hostname -s) and address ${_addr:-?}: $_sans (#1553)"
        # What DNS calls the address (stormcert >= ded09cf, #1740, stormcert#218):
        # a two-port node's other name (forge1.g16.lo, the PTR of .203). Only
        # when the build VM's resolver has a PTR for it.
        _ptr=$(getent hosts "$_addr" 2>/dev/null | awk '{print $2}' | sed 's/\.$//' || true)
        if [ -n "$_addr" ] && [ -n "$_ptr" ] && [ "$_ptr" != "$_addr" ]; then
            grep -q "DNS:$_ptr\b" <<< "$_sans" \
                || fail "serving --node-names did not name $_ptr, the PTR of $_addr: the image's stormcert predates ded09cf (#1740, stormcert#218): $_sans"
            echo "   stormcert-agent serving --node-names names the PTR of $_addr: $_ptr (#1740)"
        else
            echo "   stormcert-agent serving --node-names: no PTR for ${_addr:-the address} on this build VM; the PTR name is not checked here (#1740)"
        fi
        echo "   stormcert-agent serving --node-names: $_sans (#1553)"
        # The apiserver waits 120 s for crl/root.crl (#481): the server has
        # written it, signed by the node CA, within these 8 s.
        [ -s "$T/crl/root.crl" ] || fail "stormcert did not write crl/root.crl within 8 s of start: the apiserver would wait for it (#481)"
        openssl crl -inform DER -in "$T/crl/root.crl" -CAfile "$T/ca.crt" -noout 2>/dev/null \
            || fail "crl/root.crl is not a CRL the node CA signed (#481)"
        grep -q '^apiserver-enforces = true$' "$WORK/stormcert-server.toml" || fail "stormcert-server.toml: [revocation] apiserver-enforces is not true (#481)"
        echo "   stormcert: crl/root.crl written at start, signed by the node CA; apiserver-enforces = true (#481)"
        kill "$_scp" 2>/dev/null; wait "$_scp" 2>/dev/null || true
        if grep -q "cannot list the apiserver's CSRs" "$WORK/stormcert-csr.log"; then _loop="its CSR loop runs (no apiserver here: retried)"
        else _loop="CSR loop not seen in 8 s (it lists only while it holds the lease)"; fi
        echo "   stormcert: csr-signer config loads and the server stays up; $_loop; signer identity CN stormcert:csr-signer"
        grep -iE 'forge' "$WORK/stormcert-csr.log" | cut -c1-180 | head -6 || true
    fi
esac
# Each consumer presents the pair a mint writes (#76).
for comp in controller-manager scheduler; do
    case " $ONLY " in *" rustkube-$comp "*)
        cfg=$(golden_cat rustkube-$comp ./etc/stormd/config.toml)
        grep -q "\"--client-certificate\", \"/data/stormcert/kube-$comp.crt\"" <<< "$cfg" || fail "$comp: no client certificate"
        grep -q "\"--client-key\", \"/data/stormcert/kube-$comp.key\"" <<< "$cfg" || fail "$comp: no client key"
        # HTTPS on its port (#384): the serving pair the apiserver golden mints.
        grep -q "\"--tls-cert-file\", \"/data/stormcert/kube-$comp-serving.crt\"" <<< "$cfg" \
            && grep -q "\"--tls-private-key-file\", \"/data/stormcert/kube-$comp-serving.key\"" <<< "$cfg" \
            || fail "$comp: no --tls-cert-file/--tls-private-key-file (#384)"
        "$OUT/rustkube-$comp/usr/bin/kube-$comp" --help 2>&1 | grep -q -- '--tls-cert-file' \
            || fail "$comp: this kube-$comp has no --tls-cert-file (rustkube#90, #384)"
        if [ "$comp" = controller-manager ]; then
            # stormcert signs these three (#286): the controller-manager leaves them alone.
            grep -q '"--csr-external-signer-names", "kubernetes.io/kube-apiserver-client,kubernetes.io/kube-apiserver-client-kubelet,kubernetes.io/kubelet-serving"' <<< "$cfg" \
                || fail "controller-manager: no --csr-external-signer-names for stormcert's signers (#286)"
            "$OUT/rustkube-$comp/usr/bin/kube-$comp" --help 2>&1 | grep -q -- '--csr-external-signer-names' \
                || fail "controller-manager: this kube-controller-manager has no --csr-external-signer-names (rustkube#199)"
            echo "   controller-manager: leaves kube-apiserver-client, -client-kubelet and kubelet-serving to stormcert (#286)"
        fi
        case "$comp" in controller-manager) h=10257 ;; scheduler) h=10259 ;; esac
        # And the golden's own binary answers there: started in a network
        # namespace of its own (no port clash on a shared build box) against
        # an apiserver that is not there, which it waits for while serving.
        # With a serving pair (#384): a scratch CA and a pair for 127.0.0.1, as
        # the node's would be. /healthz over HTTPS verifies against that CA;
        # plain HTTP gets nothing.
        P="$WORK/tls-$comp"; mkdir -p "$P"
        openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 -subj /CN=stage-ca \
            -keyout "$P/ca.key" -out "$P/ca.crt" 2> /dev/null
        openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj /CN=kube-$comp-serving \
            -keyout "$P/s.key" -out "$P/s.csr" 2> /dev/null
        openssl x509 -req -in "$P/s.csr" -CA "$P/ca.crt" -CAkey "$P/ca.key" -CAcreateserial -days 1 \
            -extfile <(printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\n') -out "$P/s.crt" 2> /dev/null
        ans=$(unshare -n -- bash -c '
            ip link set lo up 2>/dev/null || busybox ip link set lo up
            "$1" --apiserver https://127.0.0.1:6443 --tls-cert-file "$4/s.crt" --tls-private-key-file "$4/s.key" > "$3" 2>&1 & pid=$!
            for i in $(seq 50); do
                a=$(curl -sf --cacert "$4/ca.crt" "https://127.0.0.1:$2/healthz") && { echo "$a"; break; }
                sleep 0.2
            done
            p=$(curl -s -m 2 -o /dev/null -w "%{http_code}" "http://127.0.0.1:$2/healthz")
            echo "plain=$p"
            kill $pid 2>/dev/null; wait $pid 2>/dev/null' _ "$OUT/rustkube-$comp/usr/bin/kube-$comp" "$h" "$WORK/$comp.log" "$P" || true)
        [ "$(head -1 <<< "$ans")" = ok ] || fail "$comp: https://:$h/healthz answered '$ans' (#78, #384): $(tail -5 "$WORK/$comp.log")"
        grep -q '^plain=\(000\|400\)$' <<< "$ans" || fail "$comp: :$h still answers plain HTTP ($ans) (#384)"
        echo "   $comp: https://:$h/healthz → ok (node-style pair), plain HTTP refused"
    esac
done
# fastetcd's data dir and the kubelet's apiserver URL come from env_default
# (#282), so env.d can override them, but only with a stormd that honours it
# (an older one ignores the key and fastetcd would start an empty cluster).
# Either the flag is in args, or it is in env_default and the golden's stormd
# knows env_default. Never neither.
# #371: the kubelet's stormd names the same pair and CAs (stormd-tls.sh ran them).
if [ "${STORMD_API_TLS:-0}" = 1 ] && [ -f "$OUT/rustkube-node/etc/stormd/config.toml" ]; then
    python3 -I - "$OUT/rustkube-node/etc/stormd/config.toml" << 'PY' || fail "rustkube-node: [api] TLS (#371)"
import sys, tomllib
a = tomllib.load(open(sys.argv[1], "rb"))["api"]
assert a["bind"] == "0.0.0.0:9085" and a["tls_cert_file"] == "/data/stormcert/stormd.crt" and a["tls_key_file"] == "/data/stormcert/stormd.key" \
    and a["client_ca_file"] == ["/data/stormcert/ca.crt", "/run/stormblock/forge/ca.crt"], a
print("   rustkube-node: [api] TLS, the node's pair, node + forge CA")
PY
fi
for pair in "fastetcd fastetcd --data-dir FASTETCD_DATA_DIR" "rustkube-node kubelet --apiserver APISERVER_URL"; do
    set -- $pair
    case " $ONLY " in *" $1 "*)
        # The file, not `golden_cat | grep -q`: grep stops at the first match, cat
        # takes SIGPIPE, and under pipefail the pipeline reads as no match.
        has_ed=0; grep -aq env_default "$OUT/$1/stormd" && has_ed=1
        CFG="$(golden_cat "$1" ./etc/stormd/config.toml)" python3 - "$2" "$3" "$4" "$has_ed" << 'PY' || fail "$1: $3 is neither in args nor safely in env_default (#282)"
import os, sys, tomllib
proc, flag, var, has_ed = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
p = next(p for p in tomllib.loads(os.environ["CFG"])["process"] if p["name"] == proc)
in_args, in_ed = flag in p.get("args", []), var in p.get("env_default", {})
assert in_args != in_ed, (in_args, in_ed)
assert not in_ed or has_ed, "env_default in the config, but this golden's stormd does not know it"
print(f"   {proc}: {flag} " + (f"from env_default {var}={p['env_default'][var]}" if in_ed else "in args (stormd without env_default)"))
PY
    esac
done
# No stormd liveness on the control plane (owner, #523): Kubernetes' job, and
# stormd has ignored the old table since stormd#48. These are stormd processes
# in PID 1's containers, not kubelet pods, so no probe may kill a fastetcd that
# is still opening a large store. ready_probe stays: it only holds dependents.
for g in fastetcd rustkube-apiserver rustkube-controller-manager rustkube-scheduler rustkube-node; do
    case " $ONLY " in *" $g "*)
        CFG="$(golden_cat "$g" ./etc/stormd/config.toml)" python3 - "$g" << 'PY' || fail "$g: a stormd liveness probe on the control plane (#523)"
import os, sys, tomllib
procs = tomllib.loads(os.environ["CFG"])["process"]
bad = [p["name"] for p in procs if "liveness" in p or "liveness_probe" in p or "livenessProbe" in p]
assert not bad, bad
print(f"   {sys.argv[1]}: no stormd liveness ({len(procs)} processes)")
PY
    esac
done
# Every process a stormd golden runs is in that golden (#579: a /bin/sh the
# apiserver golden did not have failed stormd's start, and every process after
# it never ran). Links followed inside the golden, as at runtime.
for g in fastetcd rustkube-apiserver rustkube-controller-manager rustkube-scheduler rustkube-node; do
    case " $ONLY " in *" $g "*)
        python3 - "$OUT/$g" << 'PY' || fail "$g: a stormd process or static pod names a program the golden does not have (#579, #559)"
import os, sys, tomllib
root = sys.argv[1]
def resolve(path, depth=0):
    parts = [p for p in path.split("/") if p]; cur = ""
    for i, p in enumerate(parts):
        full = root + cur + "/" + p
        if os.path.islink(full):
            t = os.readlink(full); rest = "/".join(parts[i + 1:])
            base = t if t.startswith("/") else os.path.normpath(cur + "/" + t)
            return resolve(base + ("/" + rest if rest else ""), depth + 1) if depth < 40 else None
        if not os.path.lexists(full): return None
        cur += "/" + p
    return root + cur
import glob, json
progs = []
for c in ("config.toml", "stormcert.toml"):
    f = f"{root}/etc/stormd/{c}"
    if os.path.exists(f):
        progs += [(f"{c}:{p['name']}", p["command"]) for p in tomllib.load(open(f, "rb"))["process"]]
# And every static pod's container command (#559): the kubelet runs it in a
# clone of this golden.
for f in glob.glob(f"{root}/etc/kubernetes/static/*.json"):
    for k in ("initContainers", "containers"):
        for ct in json.load(open(f))["spec"].get(k, []):
            progs.append((f"{os.path.basename(f)}:{ct['name']}", ct["command"][0]))
bad = [(n, c) for n, c in progs if not (lambda r: r and os.access(r, os.X_OK))(resolve(c))]
assert not bad, bad
print(f"   {os.path.basename(root)}: every stormd process's and static pod's program is in the golden ({len(progs)})")
PY
    esac
done
# The control plane's static pods (#559): each golden carries its own,
# generated from its stormd config, with the program and args of that process
# exactly (stormd ${VAR} as $(VAR), env_default as @@VAR@@ listed in .env), an
# image that is its own pallet, and hostPaths that already exist (#470).
for gp in fastetcd:fastetcd:etcd rustkube-apiserver:apiserver:kube-apiserver \
          rustkube-controller-manager:controller-manager:kube-controller-manager \
          rustkube-scheduler:scheduler:kube-scheduler; do
    IFS=: read -r g proc pod <<< "$gp"
    case " $ONLY " in *" $g "*)
        python3 - "$OUT/$g" "$g" "$proc" "$pod" << 'PY' || fail "$g: its static pod does not match its stormd config (#559)"
import json, re, sys, tomllib
root, g, proc, pod = sys.argv[1:5]
cfg = tomllib.load(open(f"{root}/etc/stormd/config.toml", "rb"))
pr = next(p for p in cfg["process"] if p["name"] == proc)
m = json.load(open(f"{root}/etc/kubernetes/static/{pod}.json"))
env_keys = [l.split("=", 1)[0] for l in open(f"{root}/etc/kubernetes/static/{pod}.env").read().split()]
assert m["kind"] == "Pod" and m["metadata"]["name"] == pod and m["metadata"]["namespace"] == "kube-system"
s = m["spec"]; c = s["containers"][0]
assert s["hostNetwork"] is True
assert c["image"] == f"/pallets/{g}", c["image"]
assert c["command"] == [pr["command"]], c["command"]
want = [re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", r"$(\1)", a) for a in pr.get("args", [])]
assert c["args"] == want, (c["args"], want)
assert sorted(env_keys) == sorted(pr.get("env_default", {})), (env_keys, pr.get("env_default"))
envs = {e["name"]: e for e in c.get("env", [])}
for k in env_keys:
    assert envs[k]["value"] == f"@@{k}@@", envs[k]
for v in re.findall(r"\$\(([A-Za-z_][A-Za-z0-9_]*)\)", " ".join(c["args"])):
    assert v in envs, f"$({v}) has no env entry"
for v in s.get("volumes", []):
    assert v["hostPath"]["type"] == "Directory", v
sp = c["startupProbe"]; assert sp["periodSeconds"] * sp["failureThreshold"] >= 600, sp
if g == "fastetcd":
    # Its backups (#132): the backup volume inside /data, and the variable.
    assert envs["FASTETCD_BACKUP_DIR"]["value"] == "/data/backup"
    assert envs["FASTETCD_BACKUP_RETAIN"]["value"] == "2", envs.get("FASTETCD_BACKUP_RETAIN")  # #648, against the 3G volume
    # Membership from env.d (#635, stormcluster#21), SNO defaults as fastetcd's own.
    ed = pr.get("env_default", {})
    for k, v in {"FASTETCD_NAME": "default", "FASTETCD_INITIAL_CLUSTER": "", "FASTETCD_INITIAL_CLUSTER_STATE": "new",
                 "FASTETCD_HEARTBEAT_INTERVAL": "250", "FASTETCD_ELECTION_TIMEOUT": "1000"}.items():
        assert ed.get(k) == v, (k, ed.get(k))
        assert envs[k]["value"] == f"@@{k}@@", envs[k]
    assert not any(a in c["args"] for a in ("--name", "--initial-cluster", "--initial-cluster-state")), c["args"]
    mounts = {x["mountPath"]: x["name"] for x in c["volumeMounts"]}
    vols = {v["name"]: v["hostPath"]["path"] for v in s["volumes"]}
    assert vols[mounts["/data"]] == "/data/fastetcd" and vols[mounts["/data/backup"]] == "/data/fe-backup", (mounts, vols)
    assert mounts["/etc/stormcert"] == "stormcert" and next(x for x in c["volumeMounts"] if x["mountPath"] == "/etc/stormcert")["readOnly"]
if g == "rustkube-apiserver":
    # The cluster manifests are the stormpump root's (#1665): its directory,
    # read-only, over the image's --manifest-dir.
    mounts = {x["mountPath"]: x for x in c["volumeMounts"]}
    vols = {v["name"]: v["hostPath"]["path"] for v in s["volumes"]}
    md = mounts["/etc/kubernetes/manifests.d"]
    assert md["readOnly"] and vols[md["name"]] == "/usr/share/stormcos/kubernetes/manifests.d", (md, vols)
    assert "/etc/kubernetes/manifests.d" in c["args"], "--manifest-dir is not the mounted path"
    print("   rustkube-apiserver: manifests.d is the stormpump root's /usr/share/stormcos/kubernetes/manifests.d, read-only (#1665)")
print(f"   {g}: static pod {pod} = [[process]] {proc} ({len(want)} args" + (f", env.d: {' '.join(env_keys)}" if env_keys else "") + ")")
PY
    esac
done
# API health (#458, stormd#49): each control-plane process declares a real
# read, with a budget and a timeout, as stormd validates them; the store and
# the engine are never restarted on a stall, the others after 10 minutes.
for g in fastetcd rustkube-apiserver rustkube-controller-manager rustkube-scheduler rustkube-node; do
    case " $ONLY " in *" $g "*)
        if [ "$g" = rustkube-node ]; then
            golden_cat "$g" ./etc/stormd/config.toml | grep -q '"--pod-manifest-path", "/run/kubernetes/manifests"' \
                || fail "rustkube-node: no --pod-manifest-path (#559)"
            # #1842: a kubelet older than the flag would exit at every start.
            golden_cat "$g" ./etc/stormd/config.toml | grep -q '"--node-log-max-size", "768Mi"' \
                || fail "rustkube-node: no --node-log-max-size (#1842)"
            K=$(find "$OUT/$g" -type f -name kubelet | head -1)
            [ -n "$K" ] && "$K" --help 2>&1 | grep -q -- '--node-log-max-size' \
                || fail "rustkube-node: this kubelet has no --node-log-max-size (#1842, rustkube-node#493)"
            # Last boot's Cilium CNI config is removed before the kubelet starts
            # (#646): a one-shot through stormd's rm applet, the kubelet after it.
            CFG="$(golden_cat "$g" ./etc/stormd/config.toml)" python3 - << 'PY' || fail "rustkube-node: cni-stale-config is not before the kubelet (#646)"
import os, tomllib
procs = tomllib.loads(os.environ["CFG"])["process"]
names = [p["name"] for p in procs]
assert names.index("cni-stale-config") < names.index("kubelet"), names
p = procs[names.index("cni-stale-config")]
assert p["command"] == "/usr/bin/rm" and p["args"] == ["-f", "/etc/cni/net.d/05-cilium.conflist"], p
assert p["on_exit"] == "stop" and p["on_failure"] == "restart", p
assert "cni-stale-config" in procs[names.index("kubelet")].get("depends_on", []), procs[names.index("kubelet")].get("depends_on")
PY
            [ -L "$OUT/$g/usr/bin/rm" ] || fail "rustkube-node: no /usr/bin/rm applet link for cni-stale-config (#646)"
            mkdir -p "$WORK/cnid" && echo '{}' > "$WORK/cnid/05-cilium.conflist" && echo keep > "$WORK/cnid/00-flowsdn.conflist"
            ( exec -a rm "$OUT/$g/stormd" -f "$WORK/cnid/05-cilium.conflist" ) || fail "rustkube-node: rm -f of a present conflist failed (#646)"
            [ ! -e "$WORK/cnid/05-cilium.conflist" ] && [ -e "$WORK/cnid/00-flowsdn.conflist" ] || fail "rustkube-node: rm did not remove exactly 05-cilium.conflist (#646)"
            ( exec -a rm "$OUT/$g/stormd" -f "$WORK/cnid/05-cilium.conflist" ) || fail "rustkube-node: rm -f of a missing conflist is not a clean exit (#646)"
            echo "   rustkube-node: cni-stale-config before the kubelet; the golden's rm applet removes 05-cilium.conflist, exit 0 when absent"
        fi
        # And stormd writes the states where PID 1 merges them (stormd#52):
        # health.d/<container>.json, the container being the boot.d spec.
        golden_cat "$g" ./etc/stormd/config.toml | python3 -c 'import sys, tomllib; c = tomllib.load(sys.stdin.buffer); sys.exit(c.get("api_health", {}).get("state_file") != f"/run/stormpump/health.d/{sys.argv[1]}.json")' "$g" \
            || fail "$g: no [api_health] state_file /run/stormpump/health.d/$g.json (#458, stormd#52)"
        CFG="$(golden_cat "$g" ./etc/stormd/config.toml)" python3 - "$g" << 'PY' || fail "$g: API health declarations missing or invalid (#458)"
import os, sys, tomllib
want = {
    "fastetcd": {("fastetcd", "readyz")},
    "rustkube-apiserver": {("apiserver", "namespace-default"), ("stormcert", "readyz")},
    "rustkube-controller-manager": {("controller-manager", "healthz")},
    "rustkube-scheduler": {("scheduler", "healthz")},
    "rustkube-node": {("kubelet", "pods")},
}[sys.argv[1]]
got = set()
for p in tomllib.loads(os.environ["CFG"])["process"]:
    names = [a["name"] for a in p.get("api", [])]
    assert len(names) == len(set(names)), (p["name"], names)
    for a in p.get("api", []):
        assert a["url"].startswith(("http://", "https://")), a
        assert a.get("timeout_secs", 5) >= 1 and a.get("p99_ms", 1) >= 1, a
        assert ("client_cert_file" in a) == ("client_key_file" in a), a
        if p["name"] in ("fastetcd",):
            assert "restart_after_stalled_secs" not in a, ("never restart the store", a)
        got.add((p["name"], a["name"]))
missing = want - got
assert not missing, f"missing {missing}, have {got}"
print(f"   {sys.argv[1]}: API health {sorted(got)}")
PY
    esac
done
case " $ONLY " in *" rustkube-node "*)
    cfg=$(golden_cat rustkube-node ./etc/stormd/config.toml)
    grep -q '"--client-certificate", "/data/stormcert/kubelet.crt"' <<< "$cfg" || fail "kubelet: no client certificate"
    grep -q '"--client-key", "/data/stormcert/kubelet.key"' <<< "$cfg" || fail "kubelet: no client key"
    grep -q '"--tls-cert-file", "/data/stormcert/kubelet-serving.crt"' <<< "$cfg" || fail "kubelet: no serving certificate (#81)"
    grep -q '"--tls-private-key-file", "/data/stormcert/kubelet-serving.key"' <<< "$cfg" || fail "kubelet: no serving key (#81)"
    # 250 Pods per node (#329, rustkube#205), and this kubelet takes the flag.
    grep -q '"--max-pods", "250"' <<< "$cfg" || fail "kubelet: no --max-pods 250 (#329)"
    "$OUT/rustkube-node/usr/bin/kubelet" --help 2>&1 | grep -q -- '--max-pods' || fail "kubelet: this kubelet has no --max-pods (rustkube-node#165, #329)"
    echo "   kubelet: --max-pods 250"
    # The engine over https against the node CA (#374, rustkube-node#312).
    grep -q '"--stormblock", "https://127.0.0.1:9090",' <<< "$cfg" && grep -q '"--stormblock-ca", "/data/stormcert/ca.crt",' <<< "$cfg" \
        || fail "kubelet: the engine is not https against the node CA (#374)"
    "$OUT/rustkube-node/usr/bin/kubelet" --help 2>&1 | grep -q -- '--stormblock-ca' || fail "kubelet: this kubelet has no --stormblock-ca (rustkube-node#312)"
    grep -q '"--registry", "https://127.0.0.1:5100",' <<< "$cfg" && grep -q '"--registry-ca", "/data/stormcert/ca.crt",' <<< "$cfg" \
        || fail "kubelet: the node registry is not https with the node CA (#355)"
    "$OUT/rustkube-node/usr/bin/kubelet" --help 2>&1 | grep -q -- '--registry-ca' || fail "kubelet: this kubelet has no --registry-ca (rustkube-node#167)"
    echo "   kubelet: the node registry at https://127.0.0.1:5100, verified against the node CA (#355)"
    echo "   kubelet: the engine at https://127.0.0.1:9090, verified against the node CA"
    # Live migration's TLS (#682): the kubelet-serving pair, which a join
    # replaces with the cluster-issued node certificate, and ca.crt.
    for kv in '"--migration-tls-cert", "/data/stormcert/kubelet-serving.crt"' \
              '"--migration-tls-key", "/data/stormcert/kubelet-serving.key"' \
              '"--migration-tls-ca", "/data/stormcert/ca.crt"' \
              '"--stormstorage-token-file", "/data/stormcert/vm-migration.token"'; do
        grep -qF "$kv" <<< "$cfg" || fail "kubelet: no $kv (#682)"
    done
    "$OUT/rustkube-node/usr/bin/kubelet" --help 2>&1 | grep -q -- '--migration-tls-cert' || fail "kubelet: this kubelet has no --migration-tls-cert (rustkube-node#40)"
    echo "   kubelet: live migration's TLS is the kubelet-serving pair (#682)"
    # Each node service's project (#1020): the mirror-pod namespace map.
    golden_cat rustkube-node ./etc/kubernetes/mirror-namespaces.json | python3 -I -c "import json,sys; m=json.load(sys.stdin)
assert m['stormblock']=='storm-block' and m['rustkube-apiserver']=='kube-system' and len(m)>20, m" \
        || fail "rustkube-node: no /etc/kubernetes/mirror-namespaces.json with every service's project (#1020)"
    echo "   kubelet: mirror-namespaces.json (stormblock -> storm-block, the control plane -> kube-system)"
esac
# CoreDNS's probes against the staged binary and the shipped Corefile (#377).
case " $ONLY " in *" coredns "*) [ -x "$OUT/coredns/stormcoredns" ] || fail "coredns: no stormcoredns at the golden's root ($OUT/coredns)" ;; esac
if [ -x "$OUT/coredns/stormcoredns" ]; then
    if [ -n "${KUBE_APISERVER_BIN:-}" ] && [ -n "${FASTETCD_BIN:-}" ]; then
        "$(dirname "$0")/coredns-probes.sh" "$OUT/coredns/stormcoredns" || fail "coredns-probes failed (#377)"
    else
        echo "   coredns-probes: skipped (no SC_TOOLS apiserver; SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd runs it)"
    fi
fi
echo "PASS: staged $(echo $ONLY | wc -w) golden(s) without root"
