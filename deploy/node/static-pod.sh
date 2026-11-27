#!/bin/sh
# Place one control-plane static pod for the kubelet, and take it away on stop
# (#559, owner #556 (C)).
#
#   static-pod <pallet> <pod>     (busybox sh; a boot.d task, 30-kube)
#
# The pod's manifest is this root's own /etc/kubernetes/static/<pod>.json when
# the stormpump root carries it (#1659, option A: stormcos's content lives in
# its root, generated at stage from the member golden's stormd config), else
# the member golden's /pallets/<pallet>/etc/kubernetes/static/<pod>.json (a
# golden from before its recipe moved to its own repo still carries it). This copies it into the kubelet's manifest dir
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
# Test hooks: STATIC_POD_PALLETS, STATIC_POD_ROOT (this root, default /),
# STATIC_POD_DIR, STATIC_POD_ONCE=1 (place, then exit without waiting).
set -u
# Every tool through busybox by name (#587): PID 1's root has busybox and no
# applet links, so a bare `mkdir` is "not found" there (12.28), as it was for
# boot-ok and timesync before. Shell builtins (echo, read, eval, kill, wait,
# trap, [) need none.
bb=${STATIC_POD_BUSYBOX:-/usr/bin/busybox}
[ -x "$bb" ] || bb=busybox
pallet=${1:?usage: static-pod <pallet> <pod>}
pod=${2:?usage: static-pod <pallet> <pod>}
pallets=${STATIC_POD_PALLETS:-/pallets}
dir=${STATIC_POD_DIR:-/run/kubernetes/manifests}
own=${STATIC_POD_ROOT:-}/etc/kubernetes/static
if [ -s "$own/$pod.json" ]; then
    src=$own/$pod.json
    defaults=$own/$pod.env
else
    src=$pallets/$pallet/etc/kubernetes/static/$pod.json
    defaults=$pallets/$pallet/etc/kubernetes/static/$pod.env
fi
dst=$dir/$pod.json

say() { echo "static-pod $pod: $*"; }

if [ ! -s "$src" ]; then
    say "ERROR: $src is missing: the $pallet image predates static pods (stormcos#559); the release must carry its golden with this stormpump"
    exit 1
fi
$bb mkdir -p "$dir" || { say "ERROR: cannot make $dir"; exit 1; }

script=""
if [ -f "$defaults" ]; then
    while IFS='=' read -r var def || [ -n "$var" ]; do
        [ -n "$var" ] || continue
        case $var in *[!A-Z0-9_]*|[0-9]*) say "ERROR: bad variable name '$var' in $defaults"; exit 1 ;; esac
        eval "val=\${$var:-}"
        from="env.d"
        [ -n "$val" ] || { val=$def; from="default"; }
        # A value goes into a JSON string through sed: refuse what could break
        # out of either rather than escape it. [ ] for an IPv6 peer URL
        # (#635): ] first and [ inside the bracket are literal in POSIX sh,
        # and neither is special in a sed replacement or in JSON.
        case $val in *[!][A-Za-z0-9_./:,=@+-]*) say "ERROR: $var='$val' ($from) has a character a manifest value may not"; exit 1 ;; esac
        # Empty only where the default is: FASTETCD_INITIAL_CLUSTER's is (a
        # cluster of one, #635). A variable with a value by default (the data
        # dir) is never left empty.
        if [ -z "$val" ] && [ -n "$def" ]; then say "ERROR: $var is empty"; exit 1; fi
        say "$var=$val ($from)"
        script="$script s|@@$var@@|$val|g;"
    done < "$defaults"
fi

tmp=$dir/.$pod.json.tmp
if [ -n "$script" ]; then
    $bb sed "$script" "$src" > "$tmp" || { say "ERROR: cannot write $tmp"; exit 1; }
else
    $bb cat "$src" > "$tmp" || { say "ERROR: cannot write $tmp"; exit 1; }
fi
if $bb grep -q '@@[A-Z0-9_]*@@' "$tmp"; then
    say "ERROR: $($bb grep -o '@@[A-Z0-9_]*@@' "$tmp" | $bb sort -u | $bb tr '\n' ' ')left in the manifest: not listed in $defaults"
    $bb rm -f "$tmp"; exit 1
fi
# The kubelet reads .json/.yaml/.yml only, so the temporary name is never a
# half-written pod; the rename is atomic.
$bb mv -f "$tmp" "$dst" || { say "ERROR: cannot place $dst"; $bb rm -f "$tmp"; exit 1; }
say "placed $dst from $src"

[ "${STATIC_POD_ONCE:-}" = 1 ] && exit 0

# Stopped (a role change, a stormpump stop): the pod goes with the task. It stays
# a moment after removing the manifest: a restart (an in-place update, #803) starts
# this task again at once, and the same text back before the kubelet has read the
# directory would leave the pod running on the old image.
stop_wait=${STATIC_POD_STOP_WAIT:-5}
trap 'kill $! 2>/dev/null; $bb rm -f "$dst"; say "removed $dst"; $bb sleep "$stop_wait"; exit 0' TERM INT HUP
while :; do
    $bb sleep 3600 &
    wait $!
done
