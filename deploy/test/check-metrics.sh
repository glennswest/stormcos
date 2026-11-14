#!/usr/bin/env bash
# Metrics at every level (#64): every endpoint a node should serve, probed
# from off the node, the way stormcentral's install checks run.
#
#   NODE=192.168.30.2 deploy/test/check-metrics.sh
#   SC_BUILD_NO_ISSUE=1 sc-build 'NODE=192.168.30.2 deploy/test/check-metrics.sh'
#
# SC_BUILD_NO_ISSUE=1 because this is a report on a node, not a build: it exits
# 1 while any gap is open, and each gap already has its issue (named on its
# line). Plain sc-build files that exit as a build failure on stormcos (#281).
#
# ok       answered 200 with at least one Prometheus sample
# guarded  answered 401/403: served, behind a token this check does not hold
#          (give it KUBELET_TOKEN / ENGINE_TOKEN / STORAGE_TOKEN / KUBE_TOKEN and it
#          reads them instead)
# MISSING  anything else; the line names the issue that owns the gap
#
# Exit 1 while anything is MISSING. docs/METRICS.md is the same table in prose.
#
# EXPECT_MTU=9000 also requires a NIC at that MTU in cadvisor's
# machine_nic_mtu_bytes (#637, cadvisor#29): the site's jumbo frames applied.
# LEVELS=<regex> probes only the levels whose name matches.
set -uo pipefail
NODE="${NODE:?set NODE to the address of the node}"

# level | url | auth (open, kubelet, engine) | owner of the gap
ENDPOINTS="
drives (stormdrive)            | https://$NODE:9092/metrics               | storage | https since #352 (12.06 still serves plain: stormdrive#19)
volumes, slabs, IO (stormblock)| http://$NODE:9090/metrics                | engine  | stormblock#197
workloads per container        | http://$NODE:9096/metrics                | cadvisor| cadvisor#3
node (kubelet)                 | https://$NODE:10250/metrics              | kubelet | rustkube-node#36
containers (kubelet cadvisor)  | https://$NODE:10250/metrics/cadvisor     | kubelet | rustkube-node#21
apiserver                      | https://$NODE:6443/metrics               | kube    | rustkube#90
controller-manager             | https://$NODE:10257/metrics              | kube    | rustkube#90
scheduler                      | https://$NODE:10259/metrics              | kube    | rustkube#90
datastore (fastetcd)           | http://$NODE:2381/metrics                | open    | stormcos#242
host ports (stormport)         | http://$NODE:9112/metrics                | open    | loopback only (stormport --listen 127.0.0.1): the node scraper reads it, #960
VMs (stormvm)                  | http://$NODE:9095/metrics                | open    | loopback only (stormvm --addr): the node scraper reads it, stormcentral#90
network: cilium agent          | http://$NODE:9962/metrics                | open    | loopback only since #482
network: cilium operator       | https://$NODE:9963/metrics               | open    | mTLS since #482; Secrets + client pair = #327
network: hubble                | https://$NODE:9965/metrics               | open    | mTLS since #482; Secrets + client pair = #327
network: stormlb               | http://$NODE:9104/metrics                | open    | stormlb#12, #367
console (stormconsole)         | http://$NODE:9094/metrics                | open    | stormconsole#41
stormd: stormdrive             | http://$NODE:9192/metrics                | open    | -
stormd: stormstorage           | http://$NODE:9193/metrics                | open    | -
stormd: stormconsole           | http://$NODE:9194/metrics                | open    | -
stormd: stormvm                | http://$NODE:9195/metrics                | open    | -
stormd: cadvisor               | http://$NODE:9196/metrics                | open    | -
stormd: vmimages               | http://$NODE:9199/metrics                | open    | -
stormd: stormlb                | http://$NODE:180/metrics                 | open    | -
stormd: stormimds              | http://$NODE:8269/metrics                | open    | -
stormd: stormipmi              | http://$NODE:9197/metrics                | open    | every SNO since #269
stormd: stormrdp               | http://$NODE:9201/metrics                | open    | stormcentral#86
stormd: stormcluster           | http://$NODE:9202/metrics                | open    | stormcentral#86
"

# One Prometheus sample line: a name, optional labels, a value.
SAMPLE='^[a-zA-Z_:][a-zA-Z0-9_:]*(\{.*\})? [-+0-9.eEaINnf]+( [0-9]+)?$'
missing=0
body=$(mktemp -p "${TMPDIR:-$PWD}")
trap 'rm -f "$body"' EXIT
while IFS='|' read -r level url auth owner; do
    level=$(echo $level); url=$(echo $url); auth=$(echo $auth); owner=$(echo $owner)
    [ -n "$url" ] || continue
    [ -z "${LEVELS:-}" ] || [[ "$level" =~ $LEVELS ]] || continue
    hdr=()
    case "$auth" in
        kubelet) [ -n "${KUBELET_TOKEN:-}" ] && hdr=(-H "Authorization: Bearer $KUBELET_TOKEN") ;;
        engine)  [ -n "${ENGINE_TOKEN:-}" ]  && hdr=(-H "Authorization: Bearer $ENGINE_TOKEN") ;;
        # stormdrive (#352): a bearer whose user may get storage.storm.io
        # (storage-viewer), or the node's admin token.
        storage) [ -n "${STORAGE_TOKEN:-}" ] && hdr=(-H "Authorization: Bearer $STORAGE_TOKEN") ;;
        # The control plane's /metrics (#384, rustkube#90): a bearer the
        # apiserver authorises for get /metrics (system:monitoring, e.g. the
        # node's ironprom.token), or the node's admin token.
        kube)    [ -n "${KUBE_TOKEN:-}" ]    && hdr=(-H "Authorization: Bearer $KUBE_TOKEN") ;;
    esac
    code=$(curl -sk -m 8 "${hdr[@]}" -o "$body" -w '%{http_code}' "$url" 2>/dev/null)
    code=${code:-000}
    if [ "$code" = 200 ] && grep -qE "$SAMPLE" "$body"; then
        n=$(grep -cE "$SAMPLE" "$body")
        printf 'ok       %-32s %-42s %s samples\n' "$level" "$url" "$n"
    elif [ "$auth" = cadvisor ] && [ "$code" = 200 ]; then
        : # handled below
    elif { [ "$code" = 401 ] || [ "$code" = 403 ]; } && [ "$auth" != open ] && [ ${#hdr[@]} -eq 0 ]; then
        printf 'guarded  %-32s %-42s %s (no token given)\n' "$level" "$url" "$code"
    else
        why="$code"; [ "$code" = 000 ] && why="no answer"
        if [ "$code" = 200 ]; then
            first=$(head -c 40 "$body" | tr -d '\n')
            why="200 without a single sample: $first"
        fi
        printf 'MISSING  %-32s %-42s %s  [%s]\n' "$level" "$url" "$why" "$owner"
        missing=$((missing + 1))
    fi
    # Per-container workload series: cadvisor answers, but a series for
    # nothing but the root cgroup is not "every workload".
    if [ "$auth" = cadvisor ]; then
        ids=$(grep -E '^container_cpu_user_seconds_total\{' "$body" 2>/dev/null | grep -o 'id="[^"]*"' | grep -vc 'id="/"\|id=""' || true)
        if [ "$code" = 200 ] && [ "${ids:-0}" -gt 2 ]; then
            printf 'ok       %-32s %-42s %s containers\n' "$level" "$url" "$ids"
        else
            printf 'MISSING  %-32s %-42s %s  [%s]\n' "$level" "$url" "no per-container series (${ids:-0} besides the root)" "$owner"
            missing=$((missing + 1))
        fi
        # Each NIC's MTU and speed (#637, cadvisor#29): one series per device.
        nics=$(grep -E '^machine_nic_mtu_bytes\{' "$body" 2>/dev/null | sed -E 's/.*device="([^"]*)".* ([0-9]+)$/\1=\2/' | sort | tr '\n' ' ')
        if [ -z "$nics" ]; then
            printf 'MISSING  %-32s %-42s %s  [%s]\n' "NIC MTU (cadvisor)" "$url" "no machine_nic_mtu_bytes" "cadvisor#29"
            missing=$((missing + 1))
        elif [ -n "${EXPECT_MTU:-}" ] && ! grep -qE "=${EXPECT_MTU}( |$)" <<< "$nics"; then
            printf 'MISSING  %-32s %-42s %s  [%s]\n' "NIC MTU (cadvisor)" "$url" "no NIC at MTU $EXPECT_MTU: $nics" "#637: the lease's MTU (stormpump#184) or the reservation"
            missing=$((missing + 1))
        else
            printf 'ok       %-32s %-42s %s\n' "NIC MTU (cadvisor)" "$url" "$nics"
        fi
    fi
done <<< "$ENDPOINTS"
echo "== $missing missing"
[ "$missing" -eq 0 ]
