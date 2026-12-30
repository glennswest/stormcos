#!/usr/bin/env bash
# Metrics at every level (#64): every endpoint a node should serve, probed
# from off the node, the way stormcentral's install checks run.
#
#   NODE=192.168.30.2 [FLAVOUR=cilium|flowsdn] deploy/test/check-metrics.sh
#   SC_BUILD_NO_ISSUE=1 sc-build 'NODE=192.168.30.2 deploy/test/check-metrics.sh'
#
# SC_BUILD_NO_ISSUE=1 because this is a report on a node, not a build: it exits
# 1 while any gap is open, and each gap already has its issue (named on its
# line). Plain sc-build files that exit as a build failure on stormcos (#281).
#
# ok       answered 200 with at least one Prometheus sample, or (loopback
#          only, or guarded) its job is up in the node's ironprom (:9091)
# guarded  answered 401/403 and the node scraper has no job for it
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

# level | url | auth | the node scraper's job | owner of the gap
#
# url "-": served on the node's loopback only, so only the node's ironprom
# (:9091, #1019) reads it; the level is judged by its `up` there. A guarded
# level (401/403 with no token given) or one that does not answer off the node
# is judged the same way when it names a job: the node's scraper holds the
# tokens and the client pair, so `up == 1` there is the level served and read.
# "cilium" and "flowsdn" levels are checked only on a node of that flavour
# (FLAVOUR=cilium|flowsdn, or found from cadvisor's NICs: cilium_host).
ENDPOINTS="
node scraper (ironprom)        | http://$NODE:9091/metrics                | open    | ironprom           | #1019
drives (stormdrive)            | -                                        | -       | stormdrive         | loopback since #352: the node scraper reads it (stormdrive#19)
volumes, slabs, IO (stormblock)| https://$NODE:9090/metrics               | engine  | stormblock         | stormblock#197
workloads per container        | https://$NODE:9096/metrics               | cadvisor| cadvisor           | cadvisor#3
node (kubelet)                 | https://$NODE:10250/metrics              | kubelet | kubelet            | rustkube-node#36
containers (kubelet cadvisor)  | https://$NODE:10250/metrics/cadvisor     | kubelet | kubelet-cadvisor   | rustkube-node#21
apiserver                      | https://$NODE:6443/metrics               | kube    | apiserver          | rustkube#90
controller-manager             | https://$NODE:10257/metrics              | kube    | controller-manager | rustkube#90
scheduler                      | https://$NODE:10259/metrics              | kube    | scheduler          | rustkube#90
datastore (fastetcd)           | http://$NODE:2381/metrics                | open    | fastetcd           | stormcos#242
cluster DNS (coredns)          | -                                        | -       | coredns            | the node scraper reads it at the cluster DNS address
host ports (stormport)         | -                                        | -       | stormport          | loopback only (stormport --listen 127.0.0.1), #960
RAID integrity (stormraid)     | -                                        | -       | stormraid          | loopback only (stormraid --http 127.0.0.1:9470), #1466
VMs (stormvm)                  | -                                        | -       | stormvm            | loopback only (stormvm --addr), stormcentral#90
network: cilium agent          | -                                        | cilium  | cilium-agent       | loopback only since #482
network: cilium operator       | -                                        | cilium  | cilium-operator    | mTLS since #482, the scraper's client pair (#327)
network: hubble                | -                                        | cilium  | hubble             | mTLS since #482, the scraper's client pair (#327)
network: flowsdn agent         | -                                        | flowsdn | cilium-agent       | flowsdn#420: the agent on 127.0.0.1:9962, the network job's target (#1045)
network: stormlb               | http://$NODE:9111/metrics                | open    | stormlb            | stormlb#12, #367 (9111 since stormlb#30)
console (stormconsole)         | https://$NODE:9094/metrics               | console | -                  | stormconsole#41
stormd: stormdrive             | http://$NODE:9192/metrics                | open    | -                  | -
stormd: stormstorage           | http://$NODE:9193/metrics                | open    | -                  | -
stormd: stormconsole           | http://$NODE:9194/metrics                | open    | -                  | -
stormd: stormvm                | http://$NODE:9195/metrics                | open    | -                  | -
stormd: cadvisor               | http://$NODE:9196/metrics                | open    | -                  | -
stormd: vmimages               | http://$NODE:9199/metrics                | open    | -                  | -
stormd: stormlb                | http://$NODE:180/metrics                 | open    | -                  | -
stormd: stormimds              | http://$NODE:8269/metrics                | open    | -                  | -
stormd: stormipmi              | http://$NODE:9197/metrics                | open    | -                  | every SNO since #269
stormd: stormrdp               | http://$NODE:9201/metrics                | open    | -                  | stormcentral#86
stormd: stormcluster           | http://$NODE:9202/metrics                | open    | -                  | stormcentral#86
"

# One Prometheus sample line: a name, optional labels, a value.
SAMPLE='^[a-zA-Z_:][a-zA-Z0-9_:]*(\{.*\})? [-+0-9.eEaINnf]+( [0-9]+)?$'
missing=0
body=$(mktemp -p "${TMPDIR:-$PWD}")
trap 'rm -f "$body"' EXIT
# One PromQL query on the node's ironprom: each result as `<label>=<value>`
# (label `device` by default), or the bare value of a single unlabelled one;
# nothing when absent.
node_query() {
    curl -s -m 10 -G "http://$NODE:9091/api/v1/query" --data-urlencode "query=$1" 2>/dev/null |
        python3 -I -c '
import json, sys
try:
    r = json.load(sys.stdin)["data"]["result"]
except Exception:
    sys.exit(1)
for x in r:
    l = x["metric"].get(sys.argv[1])
    v = x["value"][1]
    print(v if l is None else l + "=" + v)' "${2:-device}"
}
# The node's flavour, for the cilium/flowsdn levels: from the network agent's
# own series in the node scraper (the cilium-agent job is whichever agent the
# node runs, #1045). It was cadvisor's cilium_host NIC, read directly: cadvisor
# answers 401 off the node now, and 14.09's cilium nodes have no such NIC in
# it, so every node was taken for flowsdn (#64).
if [ -z "${FLAVOUR:-}" ]; then
    if node_query 'count(flowsdn_build_info)' | grep -q .; then
        FLAVOUR=flowsdn
    elif node_query 'count(cilium_controllers_failing)' | grep -q .; then
        FLAVOUR=cilium
    elif node_query 'machine_nic_mtu_bytes{device="cilium_host"}' | grep -q .; then
        # The agent is down, so its series are gone; Cilium's host device
        # stays, and the agent's line below then says MISSING.
        FLAVOUR=cilium
    else
        echo "== $NODE: cannot tell the flavour from the node scraper (neither flowsdn_build_info nor cilium_controllers_failing); set FLAVOUR"
        exit 1
    fi
fi
echo "== $NODE ($FLAVOUR)"
# up{job=...} on the node's ironprom: "1 of 1" or why not.
node_up() {
    curl -s -m 10 -G "http://$NODE:9091/api/v1/query" --data-urlencode "query=up{job=\"$1\"}" 2>/dev/null |
        python3 -I -c '
import json, sys
try:
    r = json.load(sys.stdin)["data"]["result"]
except Exception:
    print("the node scraper does not answer"); sys.exit(1)
if not r:
    print("not a job of the node scraper"); sys.exit(1)
up = sum(1 for x in r if x["value"][1] == "1")
print(f"node scraper: up {up} of {len(r)}"); sys.exit(0 if up == len(r) else 1)'
}
while IFS='|' read -r level url auth job owner; do
    level=$(echo $level); url=$(echo $url); auth=$(echo $auth); job=$(echo $job); owner=$(echo $owner)
    [ -n "$url" ] || continue
    [ -z "${LEVELS:-}" ] || [[ "$level" =~ $LEVELS ]] || continue
    case "$auth" in cilium|flowsdn) [ "$auth" = "$FLAVOUR" ] || continue ;; esac
    if [ "$url" = - ]; then
        if why=$(node_up "$job"); then
            printf 'ok       %-32s %-42s %s\n' "$level" "job $job" "$why"
        else
            printf 'MISSING  %-32s %-42s %s  [%s]\n' "$level" "job $job" "$why" "$owner"
            missing=$((missing + 1))
        fi
        continue
    fi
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
        # The console (stormconsole#41): /metrics takes a credential when its
        # authentication is on (the install apiToken, a session or a mapped
        # client certificate); https since stormconsole's TLS (http is a 308).
        console) [ -n "${CONSOLE_TOKEN:-}" ] && hdr=(-H "Authorization: Bearer $CONSOLE_TOKEN") ;;
    esac
    code=$(curl -sk -m 8 "${hdr[@]}" -o "$body" -w '%{http_code}' "$url" 2>/dev/null)
    code=${code:-000}
    if [ "$code" = 200 ] && grep -qE "$SAMPLE" "$body"; then
        n=$(grep -cE "$SAMPLE" "$body")
        printf 'ok       %-32s %-42s %s samples\n' "$level" "$url" "$n"
    elif [ "$auth" = cadvisor ] && [ "$code" = 200 ]; then
        : # handled below
    elif { [ "$code" = 401 ] || [ "$code" = 403 ]; } && [ "$auth" != open ] && [ ${#hdr[@]} -eq 0 ]; then
        if [ "$job" != - ] && why=$(node_up "$job"); then
            printf 'ok       %-32s %-42s %s (%s off the node)\n' "$level" "$url" "$why" "$code"
        else
            printf 'guarded  %-32s %-42s %s (no token given)\n' "$level" "$url" "$code"
        fi
    elif [ "$job" != - ] && why=$(node_up "$job"); then
        printf 'ok       %-32s %-42s %s (%s off the node)\n' "$level" "$url" "$why" "$code"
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
    # nothing but the root cgroup is not "every workload". Guarded off the
    # node (401), so then from the node scraper's copy of the same series.
    if [ "$auth" = cadvisor ]; then
        via="$url"
        if [ "$code" = 200 ]; then
            ids=$(grep -E '^container_cpu_user_seconds_total\{' "$body" 2>/dev/null | grep -o 'id="[^"]*"' | grep -vc 'id="/"\|id=""' || true)
            nics=$(grep -E '^machine_nic_mtu_bytes\{' "$body" 2>/dev/null | sed -E 's/.*device="([^"]*)"[^}]*\} ([0-9.e+]+)( [0-9]+)?$/\1=\2/' | sort | tr '\n' ' ')
        else
            via="job $job"
            ids=$(node_query "count(container_cpu_user_seconds_total{job=\"$job\",id!=\"/\",id!=\"\"})" | head -1)
            nics=$(node_query "machine_nic_mtu_bytes{job=\"$job\"}" | sort -u | tr '\n' ' ')
        fi
        if [ "${ids:-0}" -gt 2 ] 2>/dev/null; then
            printf 'ok       %-32s %-42s %s containers\n' "$level" "$via" "$ids"
        else
            printf 'MISSING  %-32s %-42s %s  [%s]\n' "$level" "$via" "no per-container series (${ids:-0} besides the root)" "$owner"
            missing=$((missing + 1))
        fi
        # Each NIC's MTU and speed (#637, cadvisor#29): one series per device.
        if [ -z "$nics" ]; then
            printf 'MISSING  %-32s %-42s %s  [%s]\n' "NIC MTU (cadvisor)" "$via" "no machine_nic_mtu_bytes" "cadvisor#29"
            missing=$((missing + 1))
        elif [ -n "${EXPECT_MTU:-}" ] && ! grep -qE "=${EXPECT_MTU}( |$)" <<< "$nics"; then
            printf 'MISSING  %-32s %-42s %s  [%s]\n' "NIC MTU (cadvisor)" "$via" "no NIC at MTU $EXPECT_MTU: $nics" "#637: the lease's MTU (stormpump#184) or the reservation"
            missing=$((missing + 1))
        else
            printf 'ok       %-32s %-42s %s\n' "NIC MTU (cadvisor)" "$via" "$nics"
        fi
    fi
done <<< "$ENDPOINTS"

# Values, not just "served" (stormcos-cilium#8): since the agent's metrics went
# to loopback (#482) the medium suite cannot read them, so the node scraper's
# copy is checked here. Each must be present and 0. The network job keeps its
# name, cilium-agent, on both flavours (the console's panels query it): on a
# flowsdn node its target, 127.0.0.1:9962, is flowsdn's agent (flowsdn#420,
# #1045), which flowsdn_build_info being there proves.
VALUES="
cilium | sum(cilium_controllers_failing) | agent controllers failing
cilium | sum(cilium_unreachable_nodes)   | nodes the agent cannot reach
flowsdn | count(flowsdn_build_info) > bool 0 == bool 0 | flowsdn's own series on :9962
flowsdn | sum(flowsdn_controllers_failing)  | agent controllers failing
flowsdn | sum(flowsdn_unreachable_nodes)    | nodes the agent cannot reach
"
while IFS='|' read -r flav query what; do
    flav=$(echo $flav); query=$(echo $query); what=$(echo $what)
    [ -n "$query" ] && [ "$flav" = "$FLAVOUR" ] || continue
    [ -z "${LEVELS:-}" ] || [[ "$what" =~ $LEVELS ]] || continue
    v=$(curl -s -m 10 -G "http://$NODE:9091/api/v1/query" --data-urlencode "query=$query" 2>/dev/null |
        python3 -I -c 'import json,sys
try: r=json.load(sys.stdin)["data"]["result"]; print(r[0]["value"][1] if r else "absent")
except Exception: print("no answer")')
    if [ "$v" = 0 ]; then
        printf 'ok       %-32s %-42s %s\n' "$what" "$query" "0"
    else
        printf 'MISSING  %-32s %-42s %s  [%s]\n' "$what" "$query" "$v" "$( [ "$flav" = flowsdn ] && echo "flowsdn#420, #1045" || echo "stormcos-cilium#8"): must be 0"
        missing=$((missing + 1))
    fi
done <<< "$VALUES"

# Whether a node that burns its CPU can be read from outside (#1834): the whole
# node's CPU, a name on every node service's cgroup, and an alert for it.
# node-cpu.sh shows who uses it. A count that must be 0, or must not be.
CPU="
node CPU              | count(container_cpu_usage_seconds_total{job=\"cadvisor\",id=\"/\"}) | some | cadvisor#3
node services named   | count(container_cpu_usage_seconds_total{job=\"cadvisor\",id=~\"/stormpump/w.+\",name=\"\"}) | none | rustkube-node#407
"
while IFS='|' read -r what query want owner; do
    what=$(echo $what); query=$(echo $query); want=$(echo $want); owner=$(echo $owner)
    [ -n "$query" ] || continue
    [ -z "${LEVELS:-}" ] || [[ "$what" =~ $LEVELS ]] || continue
    n=$(node_query "$query") || n="no answer"
    if { [ "$want" = none ] && [ -z "$n" ]; } || { [ "$want" = some ] && [ -n "$n" ] && [ "$n" != "no answer" ]; }; then
        printf 'ok       %-32s %-42s\n' "$what" "node scraper"
    else
        printf 'MISSING  %-32s %-42s %s  [%s]\n' "$what" "node scraper" "${n:-absent}$([ "$want" = none ] && [ "$n" != "no answer" ] && echo " without a name")" "$owner"
        missing=$((missing + 1))
    fi
done <<< "$CPU"
if [ -z "${LEVELS:-}" ] || [[ "node CPU alert" =~ $LEVELS ]]; then
    if curl -s -m 10 "http://$NODE:9091/api/v1/rules" 2>/dev/null | grep -q '"StormNodeCpuBusy"'; then
        printf 'ok       %-32s %-42s\n' "node CPU alert" "rule StormNodeCpuBusy"
    else
        printf 'MISSING  %-32s %-42s %s  [%s]\n' "node CPU alert" "rule StormNodeCpuBusy" "not loaded" "ironprom#96"
        missing=$((missing + 1))
    fi
fi
echo "== $missing missing"
[ "$missing" -eq 0 ]
