#!/bin/bash
# flavour-cleanup — the other pod network's objects off a node whose flavour
# changed under kept data (#1652).
#
# An install lays the system half and keeps the data half (the datastore).
# A node that ran the cilium flavour and is installed with flowsdn keeps
# Cilium's DaemonSet, Deployments, ConfigMaps and RBAC in fastetcd. rustkube's
# applier prunes only what its inventory recorded and still says Reconcile, and
# only once every document has applied (#236, #368). Objects written by an older
# release, before the inventory or the Reconcile labels, are never pruned. The
# kubelet then pulls Cilium's images for ever (C2NR0Q2 on 14.07-flowsdn: node
# never Ready), and forge1 has the same kept data half.
#
# So on each boot of a master, once its apiserver answers, this deletes the
# objects the other flavour's manifests define. They are named, never selected,
# so nothing else is touched:
#   - on a flowsdn node (flowsdn's image mounted, Cilium's not): every object in
#     the apiserver golden's own Cilium manifests (etc/kubernetes/network/cilium,
#     the files 2x-…7x link to), workloads first. Not the CRDs (*-crds.yaml),
#     which the flavour prune keeps too (#668);
#   - on a cilium node: flowsdn's agent, operator, their config and RBAC, by
#     the names flowsdn's deploy/stormcos/manifests-kubernetes ships (its image,
#     and so its manifests, is not mounted on a cilium node).
# A node with both or neither does nothing. Deleting is idempotent
# (--ignore-not-found), so every boot after the first is quiet.
#
# Run by PID 1 as a task on the fedora root (boot.d 45-flavour-cleanup), which
# has `sc`. sc's implicit node context (no config file) is the node's apiserver
# with the node-admin token and CA from tier-0, which is bound read-only.
# Every path is a variable, so deploy/test/flavour-cleanup.sh can run it.
set -u
APISERVER="${FLC_APISERVER:-/opt}"      # the rustkube-apiserver golden's root
CILIUM="${FLC_CILIUM:-/media}"          # the cilium golden, when this flavour mounts it
FLOWSDN="${FLC_FLOWSDN:-/srv}"          # the flowsdn golden, likewise
SC="${FLC_SC:-/usr/local/bin/sc}"
WAIT="${FLC_WAIT_SECS:-600}"
say() { echo "flavour-cleanup: $*"; }

cilium_here=0; [ -d "$CILIUM/usr" ] && cilium_here=1
flowsdn_here=0; [ -e "$FLOWSDN/manifests/flowsdn.yaml" ] && flowsdn_here=1
case "$cilium_here$flowsdn_here" in
    01) other=cilium ;;
    10) other=flowsdn ;;
    *)  say "cilium image $cilium_here, flowsdn image $flowsdn_here: not one flavour, nothing to clear"; exit 0 ;;
esac

waited=0
until "$SC" get --raw /readyz > /dev/null 2>&1; do
    [ "$waited" -ge "$WAIT" ] && { say "the apiserver did not answer /readyz in ${WAIT}s; nothing cleared this boot"; exit 0; }
    sleep 5; waited=$((waited + 5))
done

failed=0
del() { # what…, one sc delete; its own lines prefixed, a failure counted
    local out
    if out=$("$SC" delete --ignore-not-found --wait=false "$@" 2>&1); then
        [ -n "$out" ] && printf '%s\n' "$out" | sed "s/^/flavour-cleanup:   /"
    else
        printf '%s\n' "$out" | sed "s/^/flavour-cleanup:   /"; failed=$((failed + 1))
    fi
    return 0
}

if [ "$other" = cilium ]; then
    dir="$APISERVER/etc/kubernetes/network/cilium"
    [ -d "$dir" ] || { say "no $dir in the apiserver image: nothing to clear"; exit 0; }
    say "this node is flowsdn: clearing Cilium's objects ($dir)"
    for f in $(ls "$dir"/*.yaml 2>/dev/null | sort -r); do
        case "$f" in *-crds.yaml) continue ;; esac
        del -f "$f"
    done
else
    say "this node is cilium: clearing flowsdn's objects"
    del -n kube-system deployment/flowsdn-operator daemonset/flowsdn configmap/flowsdn-config \
        serviceaccount/flowsdn-operator serviceaccount/flowsdn
    del clusterrolebinding/flowsdn-operator clusterrolebinding/flowsdn-crds clusterrolebinding/flowsdn \
        clusterrole/flowsdn-operator clusterrole/flowsdn-crds clusterrole/flowsdn
fi
[ "$failed" = 0 ] && say "done" || say "done, $failed delete(s) refused (above); tried again next boot"
exit 0
