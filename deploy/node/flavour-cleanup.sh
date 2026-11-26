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
# objects the other flavour ships. They are named, never selected, so nothing
# else is touched:
#   - on a flowsdn node (flowsdn's image mounted, Cilium's not): every path in
#     flavour-cleanup.cilium, which the build makes from the Cilium manifests the
#     apiserver links only in the cilium flavour (flavour-cleanup-list.py),
#     workloads first and the CRDs left, as the flavour prune leaves them (#668);
#   - on a cilium node: flowsdn's agent, operator, their config and RBAC, by
#     the names flowsdn's deploy/stormcos/manifests-kubernetes ships (its image,
#     and so its manifests, is not mounted on a cilium node).
# A node with both images or neither does nothing. A path already gone is
# fine, so every boot after the first is quiet.
#
# `flavour-cleanup nodes` (an SNO only, its own start line): the Node objects
# of this machine's earlier installs. A kept data half also keeps the Node an
# earlier install registered under another hostname. flowsdn then refuses the
# overlapping pod CIDRs (server8 on 14.07-flowsdn: nodes server8b and
# storm-84ae30, both 10.115.0.0/16). On an SNO every Node but this one is such a
# leftover. It deletes them only once a Node of this machine's own name is
# there, so a name that does not match can never take the live one.
#
# Plain REST with curl, as ssh-keys-report: the node-admin token and the node
# CA from tier-0 (bound read-only), so it needs no `sc` and no YAML parser.
# Run by PID 1 as a container on the fedora root (boot.d 45-flavour-cleanup;
# a task gets none of its mounts, #1662). Every path is a variable, so
# deploy/test/flavour-cleanup.sh can run it.
#
# Its work done, or nothing to do, it sleeps rather than exits (#1662), as
# boot-ok does: stormpump restarts anything that exits, an exit 0 included, so
# an exit would be a restart loop and a pod that is never Ready. FLC_ONESHOT=1
# (the test) exits 0 instead. Every outcome is a success; what it could not do
# it says, and the next boot tries again.
set -u
LIST="${FLC_LIST:-/mnt/flavour-cleanup.cilium}"
CILIUM="${FLC_CILIUM:-/media}"          # the cilium golden, when this flavour mounts it
FLOWSDN="${FLC_FLOWSDN:-/srv}"          # the flowsdn golden, likewise
API="${FLC_API:-https://127.0.0.1:6443}"
CA="${FLC_CA:-/data/stormcert/ca.crt}"
TOKEN_FILE="${FLC_TOKEN_FILE:-/data/stormcert/node-admin.token}"
WAIT="${FLC_WAIT_SECS:-600}"
NODE="${FLC_NODE:-$(cat /proc/sys/kernel/hostname)}"
say() { echo "flavour-cleanup: $*"; }
finish() {
    rm -f "${BODY:-}"
    [ "${FLC_ONESHOT:-}" = 1 ] && exit 0
    exec sleep infinity
}

MODE="${1:-network}"
cilium_here=0; [ -d "$CILIUM/usr" ] && cilium_here=1
flowsdn_here=0; [ -e "$FLOWSDN/manifests/flowsdn.yaml" ] && flowsdn_here=1
if [ "$MODE" = network ]; then
    case "$cilium_here$flowsdn_here" in
        01) other=cilium ;;
        10) other=flowsdn ;;
        *)  say "cilium image $cilium_here, flowsdn image $flowsdn_here: not one flavour, nothing to clear"; finish ;;
    esac
fi

# A method and a path; prints the HTTP code, and keeps the body in $BODY. The
# token is read at each call and goes in a header from stdin, never on the
# command line.
BODY=$(mktemp)
trap 'rm -f "$BODY"' EXIT
req() {
    printf 'header = "Authorization: Bearer %s"\n' "$(tr -d ' \t\r\n' < "$TOKEN_FILE" 2>/dev/null)" |
        curl -s -o "$BODY" -w '%{http_code}' --max-time 15 --cacert "$CA" -K - \
             -H 'Content-Type: application/json' -X "$1" ${3:+-d "$3"} "$API$2"
}
waited=0
until [ "$(req GET /readyz)" = 200 ]; do
    [ "$waited" -ge "$WAIT" ] && { say "the apiserver did not answer /readyz in ${WAIT}s; nothing cleared this boot"; finish; }
    sleep 5; waited=$((waited + 5))
done

if [ "$MODE" = nodes ]; then
    # This node's own Node first: until the kubelet has registered it, the
    # names can't be compared, so wait for it as for the apiserver.
    while [ "$(req GET "/api/v1/nodes/$NODE")" != 200 ]; do
        [ "$waited" -ge "$WAIT" ] && { say "no Node $NODE in ${WAIT}s: earlier installs' Nodes left this boot"; finish; }
        sleep 5; waited=$((waited + 5))
    done
    [ "$(req GET /api/v1/nodes)" = 200 ] || { say "cannot list the Nodes; left this boot"; finish; }
    others=$(python3 -I -c 'import json,sys; print("\n".join(n["metadata"]["name"] for n in json.load(open(sys.argv[1])).get("items", []) if n["metadata"]["name"] != sys.argv[2]))' "$BODY" "$NODE")
    [ -z "$others" ] && { say "SNO $NODE: no earlier install's Node"; finish; }
    say "SNO $NODE: retiring earlier installs' Nodes: $(echo $others)"
    paths=$(for n in $others; do echo "/api/v1/nodes/$n"; done)
elif [ "$other" = cilium ]; then
    [ -s "$LIST" ] || { say "no $LIST: nothing to clear"; finish; }
    say "this node is flowsdn: clearing Cilium's objects ($(wc -l < "$LIST") paths)"
    paths=$(cat "$LIST")
else
    say "this node is cilium: clearing flowsdn's objects"
    paths="/apis/apps/v1/namespaces/kube-system/deployments/flowsdn-operator
/apis/apps/v1/namespaces/kube-system/daemonsets/flowsdn
/api/v1/namespaces/kube-system/configmaps/flowsdn-config
/api/v1/namespaces/kube-system/serviceaccounts/flowsdn-operator
/api/v1/namespaces/kube-system/serviceaccounts/flowsdn
/apis/rbac.authorization.k8s.io/v1/clusterrolebindings/flowsdn-operator
/apis/rbac.authorization.k8s.io/v1/clusterrolebindings/flowsdn-crds
/apis/rbac.authorization.k8s.io/v1/clusterrolebindings/flowsdn
/apis/rbac.authorization.k8s.io/v1/clusterroles/flowsdn-operator
/apis/rbac.authorization.k8s.io/v1/clusterroles/flowsdn-crds
/apis/rbac.authorization.k8s.io/v1/clusterroles/flowsdn"
fi
deleted=0 failed=0
for p in $paths; do
    # Gone, or already being deleted (a namespace Terminating while it empties):
    # nothing to do, so a second boot is quiet.
    c=$(req GET "$p")
    [ "$c" = 404 ] && continue
    [ "$c" = 200 ] && grep -q '"deletionTimestamp"' "$BODY" && continue
    c=$(req DELETE "$p" '{"kind":"DeleteOptions","apiVersion":"v1","propagationPolicy":"Background"}')
    case "$c" in
        200|202) say "  deleted $p"; deleted=$((deleted + 1)) ;;
        404) ;;
        *) say "  $p: HTTP $c, refused"; failed=$((failed + 1)) ;;
    esac
done
if [ "$failed" = 0 ]; then say "done: $deleted deleted"; else say "done: $deleted deleted, $failed refused (above); tried again next boot"; fi
finish
