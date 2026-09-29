#!/bin/bash
# Build goldens the way stormcentral's builder does (stormcos#58), and check
# what comes out.
#
#   deploy/test/stage-build.sh                      # ONLY below, each at main
#   ONLY="stormpump" deploy/test/stage-build.sh
#   PIN="rustkube=eea726b sc=e269386" deploy/test/stage-build.sh
#
# Every component is fetched at one commit into a scratch tree (never /root),
# built as the calling user, and staged under $WORK/stage; the whole of $WORK
# is deleted at the end, pass or fail. Runs as a user with a subuid range
# (build-goldens.sh re-execs under `podman unshare`).
set -euo pipefail
cd "$(dirname "$0")/../.."
ONLY="${ONLY:-stormpump fedora rustkube-apiserver rustkube-controller-manager rustkube-scheduler}"
# sno is what stormcentral stages; PROFILE=storage checks the appliance (#77),
# PROFILE=bastion the fleet manager (#90).
PROFILE="${PROFILE:-sno}"
# Outside the checkout: stormcos is a Cargo workspace, and a single-package
# repo fetched inside it is taken for an unlisted member and refused.
WORK="${WORK:-$HOME/work/stage-build.$$}"
# Some staged files belong to subuids; only the namespace can remove them.
trap 'podman unshare rm -rf "$WORK" 2>/dev/null || rm -rf "$WORK"' EXIT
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
stormcert stormcert STORMCERT_SRC"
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
ONLY="$ONLY" STAGE_DIR="$STAGE" SSH_PUBKEY_FILE="$WORK/keys" \
    KERNEL=keep EDITION=cilium PROFILE="$PROFILE" deploy/build-goldens.sh

fail() { echo "FAIL: $*"; exit 1; }
listing() { tar -tvf "$STAGE/$1.tar"; }
echo "== checks =="
for g in $ONLY; do
    [ -s "$STAGE/$g.tar" ] || fail "$g.tar missing"
    grep -qE '^[0-9]+[KMG]$' "$STAGE/$g.size" || fail "$g.size is '$(cat "$STAGE/$g.size")'"
    prov=$(awk -F'\t' -v g="$g" '$1=="golden" && $2==g {print $5}' "$STAGE/manifest.tsv")
    [ -n "$prov" ] || fail "no manifest row for $g"
    # Whose binary is in it, not only which bytes: a component and a commit.
    # The shape compose-release.py reads components from. fedora is an image
    # plus CLIs, and says so in its own form.
    if [ "$g" != fedora ] && ! grep -qE '^[A-Za-z0-9_.-]+@[0-9a-f]{7,40}\b' <<< "$prov"; then
        fail "$g: provenance is not <component>@<commit>: '$prov'"
    fi
    sum=$(awk -F'\t' -v g="$g" '$1=="golden" && $2==g {print $3}' "$STAGE/manifest.tsv")
    [ "$sum" = "$(sha256sum "$STAGE/$g.tar" | cut -d' ' -f1)" ] || fail "$g: manifest digest is not the tar's"
    echo "   $g: $(cat "$STAGE/$g.size") $(cat "$STAGE/$g.kind")  $prov"
done
# Nothing but the named goldens, and no directories left behind.
extra=$(cd "$STAGE" && ls | grep -vE '\.(tar|size|kind)$|^manifest\.tsv$|^tmp$' || true)
[ -z "$extra" ] || fail "left in the stage: $extra"
case " $ONLY " in *" stormpump "*)
    listing stormpump | grep -q ' ./sbin/init$' || fail "stormpump: no /sbin/init"
    tar -xOf "$STAGE/stormpump.tar" ./etc/stormpump/boot.d/15-stormcert | grep -q '^volume  stormcertdata' \
        || fail "stormpump: no 15-stormcert unit"
    # boot-ok (#130): the unit, and the script it runs, in PID 1's root.
    tar -xOf "$STAGE/stormpump.tar" ./etc/stormpump/boot.d/90-boot-ok | grep -q '^start   boot-ok$' \
        || fail "stormpump: no 90-boot-ok unit"
    listing stormpump | grep -q '^-rwxr-xr-x .* ./usr/libexec/stormcos/boot-ok$' \
        || fail "stormpump: /usr/libexec/stormcos/boot-ok missing or not executable"
    tar -xOf "$STAGE/stormpump.tar" ./etc/stormpump/boot.d/40-services | grep -q '^start   stormdrive' \
        || fail "stormpump: services not started — *_BUILT read as 'built this run'"
    grep -qP '^binary\tstormpump\t' "$STAGE/manifest.tsv" || fail "no stormpump binary row"
    # Every caller of the engine can read its token (#104).
    reg=$(tar -xOf "$STAGE/stormpump.tar" ./etc/stormpump/boot.d/10-registry)
    grep -q '^  mount     sbrun /run/stormblock ro$' <<< "$reg" || fail "registry: no read-only /run/stormblock"
    grep -q '^  env       SBREGISTRY_STORMBLOCK_TOKEN_PATH=/run/stormblock/engine/api_token$' <<< "$reg" \
        || fail "registry: not told where the engine token is"
    n=$(tar -xOf "$STAGE/stormpump.tar" --wildcards './etc/stormpump/boot.d/*' \
        | grep -c '^  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token$' || true)
    [ "$n" -ge 8 ] || fail "only $n unit(s) set STORMBLOCK_TOKEN_FILE; want registry, kubelet, stormdrive, stormstorage, stormconsole, stormvm, vmimages, stormipmi"
    # vmimages places cloud images through the engine (#147): the bind and the token.
    svc=$(tar -xOf "$STAGE/stormpump.tar" ./etc/stormpump/boot.d/40-services)
    awk '/^spec    vmimages/{f=1} f&&/^  argv/{exit} f' <<< "$svc" | grep -q '^  mount     sbrun /run/stormblock ro$' \
        || fail "vmimages: no read-only /run/stormblock (#147)"
    awk '/^spec    vmimages/{f=1} f&&/^  argv/{exit} f' <<< "$svc" | grep -q '^  env       STORMBLOCK_TOKEN_FILE=/run/stormblock/engine/api_token$' \
        || fail "vmimages: no STORMBLOCK_TOKEN_FILE (#147)"
    # stormrdp (#69): the host's /run (for /run/stormvm) and tier-0, read-only.
    grep -q '^spec    stormrdp$' <<< "$svc" || fail "stormrdp: no unit — not in the ONLY carried list? (#69)"
    if true; then
        rdp=$(awk '/^spec    stormrdp/{f=1} f&&/^  argv/{exit} f' <<< "$svc")
        grep -q '^  mount     hostrun /run$' <<< "$rdp" || fail "stormrdp: no host /run (#69)"
        grep -q '^  mount     stormcertdata /data/stormcert ro$' <<< "$rdp" || fail "stormrdp: no tier-0 (#69)"
        [ "$PROFILE" != sno ] || grep -q '^start   stormrdp$' <<< "$svc" || fail "stormrdp: not started on sno (#69)"
    fi
    # A bastion (#90): control plane, tainted, and the fleet services only.
    if [ "$PROFILE" = bastion ]; then
        kube=$(tar -xOf "$STAGE/stormpump.tar" ./etc/stormpump/boot.d/30-kube)
        grep -q '^start   rustkube-apiserver$' <<< "$kube" || fail "bastion: no control plane"
        grep -q 'REGISTER_WITH_TAINTS=storm.io/dedicated=bastion:NoSchedule' <<< "$kube" || fail "bastion: not tainted"
        for want in stormdrive stormconsole stormipmi; do
            grep -q "^start   $want\$" <<< "$svc" || fail "bastion: $want not started"
        done
        for never in stormvm vmimages stormstorage; do
            ! grep -q "^start   $never\$" <<< "$svc" || fail "bastion: $never started"
        done
        awk '/^spec    stormipmi/{f=1} f&&/^  argv/{exit} f' <<< "$svc" | grep -q '^  mount     sbrun /run/stormblock ro$' \
            || fail "bastion: stormipmi cannot read the engine token"
    fi
    # Every start line names goldens this profile's image mounts (#77).
    spec=deploy/image.toml; [ "$PROFILE" = storage ] && spec=deploy/image-storage.toml
    mkdir -p "$WORK/bootd"
    tar -xf "$STAGE/stormpump.tar" -C "$WORK/bootd" ./etc/stormpump/boot.d
    python3 deploy/test/check-boot-starts.py "$WORK/bootd/etc/stormpump/boot.d" "$spec" \
        || fail "stormpump ($PROFILE): a start line names a golden $spec does not carry"
esac
case " $ONLY " in *" fedora "*)
    l=$(listing fedora)
    grep -q ' ./etc/profile.d/sc.sh$' <<< "$l" || fail "fedora: no sc.sh"
    grep -q ' ./usr/local/bin/sc$' <<< "$l" || fail "fedora: no sc"
    # The image's own modes and owners survive a build with no root.
    grep -qE '^dr-xr-x--- 0/0 .* \./root/$' <<< "$l" || fail "fedora: /root is not 0550 root: $(grep ' ./root/$' <<< "$l")"
    grep -qE '^---------- 0/0 .* \./etc/shadow$' <<< "$l" || fail "fedora: /etc/shadow is not 0000 root"
    tar -xOf "$STAGE/fedora.tar" ./root/.ssh/authorized_keys | grep -q stage-test || fail "fedora: keys not baked"
    tar -xOf "$STAGE/fedora.tar" ./etc/shadow | grep -q '^root:\*:' || fail "fedora: root is still locked"
esac
case " $ONLY " in *" rustkube-apiserver "*)
    l=$(listing rustkube-apiserver)
    for b in kube-apiserver stormcert-agent stormcertctl stormcert; do
        grep -q " ./usr/bin/$b\$" <<< "$l" || fail "apiserver: no $b"
    done
    tar -xOf "$STAGE/rustkube-apiserver.tar" ./etc/stormd/config.toml | grep -q stormcert-node-admin \
        || fail "apiserver: no node-admin one-shot"
    # The control plane's client identities (#76), for real: the golden's own
    # stormcert-agent runs every one-shot its config lists, in order, against
    # a scratch tier-0, and the pairs are checked with openssl.
    T="$WORK/tier0"; B="$WORK/apibin"; mkdir -p "$T" "$B"
    tar -xf "$STAGE/rustkube-apiserver.tar" -C "$B" ./usr/bin/stormcert-agent ./etc/stormd/config.toml
    python3 - "$B" "$T" << 'PY' || fail "apiserver: a stormcert one-shot failed"
import subprocess, sys, tomllib
b, t = sys.argv[1], sys.argv[2]
c = tomllib.load(open(f"{b}/etc/stormd/config.toml", "rb"))
args = [x for x in c["process"] if x["command"] == "/usr/bin/stormcert-agent"]
assert any("client" in p["args"] for p in args), "no client one-shots"
apiserver = next(p for p in c["process"] if p["name"] == "apiserver")["args"]
assert "--client-ca-file" in apiserver, "apiserver does not ask for client certificates"
for p in args:
    a = [x.replace("/data/stormcert", t).replace("${NODE_NAME}", "stage-node")
          .replace("${NODE_IP}", "192.0.2.10") for x in p["args"]]
    r = subprocess.run([f"{b}/usr/bin/stormcert-agent", *a], capture_output=True, text=True)
    print(f"   {p['name']}: exit {r.returncode}")
    if r.returncode:
        print(r.stderr[-800:]); sys.exit(1)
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
    # The RDP gateway's token (#69): minted for kube-system/stormrdp, 0600.
    [ -s "$T/stormrdp.token" ] || fail "no stormrdp.token (#69)"
    [ "$(stat -c %a "$T/stormrdp.token")" = 600 ] || fail "stormrdp.token is not 0600"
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
esac
# Each consumer presents the pair a mint writes (#76).
for comp in controller-manager scheduler; do
    case " $ONLY " in *" rustkube-$comp "*)
        cfg=$(tar -xOf "$STAGE/rustkube-$comp.tar" ./etc/stormd/config.toml)
        grep -q "\"--client-certificate\", \"/data/stormcert/kube-$comp.crt\"" <<< "$cfg" || fail "$comp: no client certificate"
        grep -q "\"--client-key\", \"/data/stormcert/kube-$comp.key\"" <<< "$cfg" || fail "$comp: no client key"
    esac
done
case " $ONLY " in *" rustkube-node "*)
    cfg=$(tar -xOf "$STAGE/rustkube-node.tar" ./etc/stormd/config.toml)
    grep -q '"--client-certificate", "/data/stormcert/kubelet.crt"' <<< "$cfg" || fail "kubelet: no client certificate"
    grep -q '"--client-key", "/data/stormcert/kubelet.key"' <<< "$cfg" || fail "kubelet: no client key"
    grep -q '"--tls-cert-file", "/data/stormcert/kubelet-serving.crt"' <<< "$cfg" || fail "kubelet: no serving certificate (#81)"
    grep -q '"--tls-private-key-file", "/data/stormcert/kubelet-serving.key"' <<< "$cfg" || fail "kubelet: no serving key (#81)"
esac
echo "PASS: staged $(echo $ONLY | wc -w) golden(s) without root"
