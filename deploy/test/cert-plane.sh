#!/usr/bin/env bash
# The certificate plane and the kube-* static pods in the stormpump root (#1665).
#
#   sc-build deploy/test/cert-plane.sh [<dir of staged goldens>]
#
# build-goldens.sh's own functions, run on their own (stage-build.sh runs them
# in a real stage):
#   1. the root's stormcert.toml is the apiserver image's, but for the path of
#      the server's config and stormcert's own image for the programs, and stormcert-server.toml is the same bytes;
#   2. the kube-apiserver pod is the same from an apiserver image of this recipe
#      and from rustkube's own (rustkube#403: no policy flags in it), and has
#      each policy flag once; the others are what gen-static-pod.py makes;
#   3. an input that is not mounted writes nothing and is no failure;
#   4. the unit binds the root's directory where both images have one;
#   5. given staged goldens: the root's copy is the apiserver golden's, and the
#      three pods made from the real images are the ones they carry.
set -euo pipefail
cd "$(dirname "$0")/../.."
W=$(mktemp -d "${TMPDIR:-/tmp}/certplane.XXXXXX"); trap 'rm -rf "${W:?}"' EXIT
fail() { echo "FAIL: cert-plane: $*" >&2; exit 1; }
B=deploy/build-goldens.sh
fn() { sed -n "/^$1() {/,/^}\$/p" "$B"; }
for f in cluster_vip_san cadvisor_tls_apiserver stormd_api_tls stormd_log_limits apiserver_profile_flags \
         lay_cert_plane lay_root_cert_plane lay_control_plane_pods; do
    [ -n "$(fn "$f")" ] || fail "no $f in $B"
    fn "$f" >> "$W/fns.sh"
done
# The functions find their neighbours from $0's directory.
sed -i "s|\$(cd \"\$(dirname \"\$0\")\" \&\& pwd)|$PWD/deploy|g" "$W/fns.sh"
# A stormd that fills a declared variable in args, as cluster_vip_san asks.
cat > "$W/stormd" << 'SH'
#!/bin/sh
printf '[]' > "$(sed -n 's/.*> \([^"]*\/out\)".*/\1/p' "$2")"
SH
chmod +x "$W/stormd"
PROFILE=sno; CADVISOR_TLS=1; STORMD_API_TLS=0; STORMD_STATIC="$W/stormd"
. "$W/fns.sh"
SRC="$PWD/deploy/stormcert"; TPL="$PWD/deploy/static-pods"

# 1.
A="$W/rustkube-apiserver"; mkdir -p "$A/usr/bin"; : > "$A/usr/bin/kube-apiserver"
lay_cert_plane "$A" "$SRC" > "$W/log"
grep -q 'CLUSTER_VIP' "$A/etc/stormd/stormcert.toml" || fail "no CLUSTER_VIP in the apiserver's SANs (#362)"
stormd_log_limits "$A"
lay_root_cert_plane "$W/root/usr/share/stormcos/stormcert" "$SRC" >> "$W/log"
R="$W/root/usr/share/stormcos/stormcert"
root_form() { sed -e 's|"/etc/stormcert-server.toml"|"/etc/stormd/stormcert-server.toml"|' \
    -e 's|^command = "/usr/bin/stormcert|command = "/pallets/stormcert/usr/bin/stormcert|' "$1"; }
diff <(root_form "$A/etc/stormd/stormcert.toml") "$R/stormcert.toml" \
    || fail "the root's stormcert.toml is not the apiserver image's"
cmp "$A/etc/stormcert-server.toml" "$R/stormcert-server.toml" || fail "stormcert-server.toml differs"
[ "$(ls "$R" | tr '\n' ' ')" = "stormcert-server.toml stormcert.toml " ] || fail "the root carries $(ls "$R")"
grep -q '^max_runs = 3$' "$R/stormcert.toml" || fail "no log limits in the root's stormcert.toml (#1842)"
echo "   [ok] the root's cert plane is the apiserver image's: $(grep -c '^\[\[process\]\]' "$R/stormcert.toml") processes"

# 2.
python3 "$TPL/gen-static-pod.py" "$A" apiserver "$TPL/kube-apiserver.yaml" > /dev/null
mkdir -p "$W/in/rustkube-apiserver"; cp -a "$A/etc" "$A/usr" "$W/in/rustkube-apiserver/"
rm -rf "$W/in/rustkube-apiserver/etc/kubernetes"
lay_control_plane_pods "$W/in" "$TPL" "$W/old" > "$W/log2"
cmp "$A/etc/kubernetes/static/kube-apiserver.json" "$W/old/kube-apiserver.json" || fail "the pod from this recipe's image differs"
# rustkube's own: the same flags with no policy, its build-image.sh's words.
sed -i -e '/^  "--cadvisor-/d' -e 's|, "--dev-anonymous-admin", "true"||' "$W/in/rustkube-apiserver/etc/stormd/config.toml"
! grep -qE '"--(cadvisor-|dev-anonymous)' "$W/in/rustkube-apiserver/etc/stormd/config.toml" || fail "the slim config still has policy flags"
chmod -R a-w "$W/in"
lay_control_plane_pods "$W/in" "$TPL" "$W/slim" >> "$W/log2"
chmod -R u+w "$W/in"
diff "$W/old/kube-apiserver.json" "$W/slim/kube-apiserver.json" || fail "the pod from rustkube's own image differs"
for f in --dev-anonymous-admin --cadvisor-scheme --cadvisor-ca-file --cadvisor-token-file; do
    [ "$(grep -c -- "\"$f\"" "$W/slim/kube-apiserver.json")" = 1 ] || fail "$f is not in the pod once"
done
PROFILE=other; lay_control_plane_pods "$W/in" "$TPL" "$W/other" > /dev/null; PROFILE=sno
! grep -q -- --dev-anonymous-admin "$W/other/kube-apiserver.json" || fail "anonymous admin outside sno"
echo "   [ok] kube-apiserver's pod is the same from both images, each policy flag once; no anonymous admin outside sno"

# 3.
[ "$(ls "$W/slim" | tr '\n' ' ')" = "kube-apiserver.env kube-apiserver.json " ] || fail "a pod with no input: $(ls "$W/slim")"
grep -q 'no $STAGE_IN/rustkube-scheduler' "$W/log2" || fail "a missing input is not said"
lay_control_plane_pods /nonexistent "$TPL" "$W/none" > /dev/null || fail "no inputs at all is a failure"
[ ! -e "$W/none" ] || fail "no inputs, yet something was written"
echo "   [ok] an input not mounted writes nothing and is said"

# 4.
grep -qx 'volume  stormcertcfg /usr/share/stormcos/stormcert' "$B" || fail "no stormcertcfg volume"
awk '/^spec    stormcert$/{f=1} f&&/^  argv/{print; exit} f' "$B" > "$W/unit"
grep -qx '  mount     stormcertcfg /etc/stormd ro' "$W/unit" && grep -qx '  argv      /stormd --config /etc/stormd/stormcert.toml' "$W/unit" \
    || fail "the stormcert unit does not run the root's config"

# 5.
if [ -n "${1:-}" ]; then
    A=$1/rustkube-apiserver; R=$1/stormpump/usr/share/stormcos/stormcert
    if [ -d "$R" ] && [ -d "$A" ]; then
        diff <(root_form "$A/etc/stormd/stormcert.toml") "$R/stormcert.toml" \
            || fail "the staged root's stormcert.toml is not the staged apiserver's"
        cmp "$A/etc/stormcert-server.toml" "$R/stormcert-server.toml" || fail "the staged stormcert-server.toml differ"
        echo "   [ok] staged: the root's cert plane is the apiserver golden's"
    fi
    [ -d "$A/etc/stormd" ] || fail "no /etc/stormd in the apiserver golden for the unit's bind"
    lay_control_plane_pods "$1" "$TPL" "$W/real" > /dev/null || fail "the pods from the staged goldens"
    n=0
    for c in apiserver controller-manager scheduler; do
        [ -d "$1/rustkube-$c" ] || continue
        for x in json env; do
            cmp "$1/rustkube-$c/etc/kubernetes/static/kube-$c.$x" "$W/real/kube-$c.$x" || fail "kube-$c.$x from the staged golden differs from its own"
        done
        n=$((n + 1))
    done
    echo "   [ok] staged: $n kube-* pods from the images' configs are their own, byte for byte"
fi
echo "PASS: cert-plane"
