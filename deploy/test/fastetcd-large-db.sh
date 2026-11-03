#!/usr/bin/env bash
# fastetcd-large-db.sh — give a node a large fastetcd database, for the
# reboot test of #523 (and #186/#192): "a node with an existing large fastetcd
# database (>= 300 MB) reboots, and fastetcd is never killed while it opens it".
#
#   fastetcd-large-db.sh fill  <node> [MB]   ConfigMaps until the store holds MB (default 320) in use
#   fastetcd-large-db.sh size  <node>        the store's size and in-use bytes, from fastetcd's :2381/metrics
#   fastetcd-large-db.sh clean <node>        delete the namespace (the space comes back at the next defrag)
#
# Everything goes through the node's own APIs, from off the node: the
# apiserver (KUBE_API, default https://<node>:6443; KUBE_TOKEN optional — an
# sno node's apiserver answers without one) and fastetcd's metrics (ETCD_METRICS,
# default http://<node>:2381/metrics, open off the node since #242). No ssh.
#
# The data are ConfigMaps of ~900 KiB of random base64 each (incompressible,
# under the 1 MiB object limit) in namespace $NS. They are live keys, so a
# defrag (auto at 80 % of the 1 GiB fastetcd-data volume) cannot reclaim them:
# the store stays this size across the reboot.
#
# What follows is the machine's reboot (the master's: `testhost power reboot`
# or an install's reboot from its own disk), then the check: in the reboot's
# fastetcd log one `fastetcd starting`, its `startup: listening` with each
# phase's time, and no second start; in the kubelet's, startup-probe failures
# well under 600 and no kill of the etcd pod.
set -euo pipefail

cmd="${1:-}"; node="${2:-}"
[ -n "$cmd" ] && [ -n "$node" ] || { echo "usage: $0 fill|size|clean <node> [MB]" >&2; exit 2; }
MB="${3:-320}"
NS="${NS:-fastetcd-large-523}"
API="${KUBE_API:-https://$node:6443}"
METRICS="${ETCD_METRICS:-http://$node:2381/metrics}"
CM_KIB="${CM_KIB:-900}"

kube() { # METHOD PATH [BODY-FILE] → body on stdout, HTTP code in $code
    local auth=() data=()
    [ -n "${KUBE_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $KUBE_TOKEN")
    [ -n "${3:-}" ] && data=(--data-binary "@$3")
    local out; out=$(curl -sk --max-time 60 "${auth[@]}" -X "$1" -H 'Content-Type: application/json' \
        "${data[@]}" -w '\n%{http_code}' "$API$2") || { code=000; return 0; }
    code="${out##*$'\n'}"; printf '%s' "${out%$'\n'*}"
}

metric() { # NAME → its value (an integer), or empty
    curl -s --max-time 20 "$METRICS" | awk -v n="$1" '$1==n {printf "%d\n", $2; exit}'
}

size() {
    local total inuse
    total=$(metric etcd_mvcc_db_total_size_in_bytes); inuse=$(metric etcd_mvcc_db_total_size_in_use_in_bytes)
    [ -n "$inuse" ] || { echo "no fastetcd metrics at $METRICS" >&2; return 1; }
    echo "fastetcd at $node: db ${total:-?} bytes, in use $inuse bytes ($((inuse / 1048576)) MiB)"
    INUSE=$inuse
}

case "$cmd" in
fill)
    work=$(mktemp -d "${TMPDIR:-/tmp}/fe523.XXXXXX"); trap 'rm -rf "$work"' EXIT
    printf '{"apiVersion":"v1","kind":"Namespace","metadata":{"name":"%s","labels":{"storm.io/test":"fastetcd-large-db"}}}' "$NS" > "$work/ns.json"
    kube POST /api/v1/namespaces "$work/ns.json" >/dev/null
    case "$code" in 201|409) ;; *) echo "namespace $NS: HTTP $code from $API" >&2; exit 1 ;; esac
    size; i=0; made=0; name="(none)"
    while [ "$INUSE" -lt $((MB * 1048576)) ]; do
        i=$((i + 1)); name=$(printf 'blob-%05d' "$i")
        [ "$i" -le 4096 ] || { echo "4096 ConfigMaps and still under $MB MiB: is the store compacting them away?" >&2; exit 1; }
        { printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"%s","namespace":"%s"},"data":{"blob":"' "$name" "$NS"
          head -c $((CM_KIB * 768)) /dev/urandom | base64 -w0
          printf '"}}'; } > "$work/cm.json"
        kube POST "/api/v1/namespaces/$NS/configmaps" "$work/cm.json" >/dev/null
        case "$code" in
            201) made=$((made + 1)) ;;
            409) ;;   # there from an earlier fill
            *) echo "configmap $name: HTTP $code" >&2; exit 1 ;;
        esac
        # The store's own number, every 16 objects: what counts is what fastetcd holds.
        [ $((i % 16)) -eq 0 ] && size >/dev/null
    done
    size
    echo "filled: $made new ConfigMaps in $NS (last tried: $name); the store holds >= $MB MiB in use"
    ;;
size) size ;;
clean)
    kube DELETE "/api/v1/namespaces/$NS" >/dev/null
    case "$code" in 200|202|404) echo "namespace $NS deleted (HTTP $code)" ;; *) echo "delete $NS: HTTP $code" >&2; exit 1 ;; esac
    ;;
*) echo "usage: $0 fill|size|clean <node> [MB]" >&2; exit 2 ;;
esac
