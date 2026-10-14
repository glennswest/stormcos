#!/bin/sh
# Place one control-plane static pod for the kubelet, and take it away on stop
# (#559, owner #556 (C)).
#
#   static-pod <pallet> <pod>     (busybox sh; a boot.d task, 30-kube)
#
# The pod's manifest comes from its own golden,
# /pallets/<pallet>/etc/kubernetes/static/<pod>.json, generated at build from
# that golden's stormd config. This copies it into the kubelet's manifest dir
# (/run/kubernetes/manifests, a tmpfs) and stays, so the boot.d spec keeps
# what the stormd unit had:
#
#   - roles=: the start line runs only on sno and master nodes, and when
#     stormcluster changes the node's role, stormpump stops the task, which
#     removes the manifest, and the kubelet stops the pod (stormpump#88).
#   - env.d (#282): stormpump hands /state/config/env.d/<spec> to the task as
#     its environment and restarts it on a change. Each @@VAR@@ in the
#     manifest, listed with its default in <pod>.env, takes $VAR when set,
#     else the default, as stormd's env_default did.
#
# A golden from before the switch has no manifest: that is said, and the task
# fails, rather than a node coming up with no control plane and no reason.
# The goldens and this stormpump ship together.
#
# Test hooks: STATIC_POD_PALLETS, STATIC_POD_DIR, STATIC_POD_ONCE=1 (place,
# then exit without waiting).
set -u
pallet=${1:?usage: static-pod <pallet> <pod>}
pod=${2:?usage: static-pod <pallet> <pod>}
pallets=${STATIC_POD_PALLETS:-/pallets}
dir=${STATIC_POD_DIR:-/run/kubernetes/manifests}
src=$pallets/$pallet/etc/kubernetes/static/$pod.json
defaults=$pallets/$pallet/etc/kubernetes/static/$pod.env
dst=$dir/$pod.json

say() { echo "static-pod $pod: $*"; }

if [ ! -s "$src" ]; then
    say "ERROR: $src is missing: the $pallet image predates static pods (stormcos#559); the release must carry its golden with this stormpump"
    exit 1
fi
mkdir -p "$dir" || { say "ERROR: cannot make $dir"; exit 1; }

script=""
if [ -f "$defaults" ]; then
    while IFS='=' read -r var def || [ -n "$var" ]; do
        [ -n "$var" ] || continue
        case $var in *[!A-Z0-9_]*|[0-9]*) say "ERROR: bad variable name '$var' in $defaults"; exit 1 ;; esac
        eval "val=\${$var:-}"
        from="env.d"
        [ -n "$val" ] || { val=$def; from="default"; }
        # A value goes into a JSON string through sed: refuse what could break
        # out of either rather than escape it.
        case $val in *[!A-Za-z0-9_./:,=@+-]*|"") say "ERROR: $var='$val' ($from) has a character a manifest value may not"; exit 1 ;; esac
        say "$var=$val ($from)"
        script="$script s|@@$var@@|$val|g;"
    done < "$defaults"
fi

tmp=$dir/.$pod.json.tmp
if [ -n "$script" ]; then
    sed "$script" "$src" > "$tmp" || { say "ERROR: cannot write $tmp"; exit 1; }
else
    cat "$src" > "$tmp" || { say "ERROR: cannot write $tmp"; exit 1; }
fi
if grep -q '@@[A-Z0-9_]*@@' "$tmp"; then
    say "ERROR: $(grep -o '@@[A-Z0-9_]*@@' "$tmp" | sort -u | tr '\n' ' ')left in the manifest: not listed in $defaults"
    rm -f "$tmp"; exit 1
fi
# The kubelet reads .json/.yaml/.yml only, so the temporary name is never a
# half-written pod; the rename is atomic.
mv -f "$tmp" "$dst" || { say "ERROR: cannot place $dst"; rm -f "$tmp"; exit 1; }
say "placed $dst from $pallet"

[ "${STATIC_POD_ONCE:-}" = 1 ] && exit 0

# Stopped (a role change, a stormpump stop): the pod goes with the task.
trap 'kill $! 2>/dev/null; rm -f "$dst"; say "removed $dst"; exit 0' TERM INT HUP
while :; do
    sleep 3600 &
    wait $!
done
