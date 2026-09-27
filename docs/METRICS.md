# Metrics on a node

Every level of a node serves Prometheus metrics, under upstream's names where
an upstream exists (#64). This page lists what a node serves, where, and who
owns each gap. `deploy/test/check-metrics.sh` checks the same list:

```bash
NODE=192.168.30.2 deploy/test/check-metrics.sh      # exit 1 while anything is missing
```

It probes from off the node, the way stormcentral's install checks do. An
endpoint behind a token counts as **guarded**; given `KUBELET_TOKEN` or
`ENGINE_TOKEN`, the check reads it instead.

## The map, measured on 11.50 (C2NR0Q2, 2026-09-27)

| level | endpoint | state | owner |
|---|---|---|---|
| drives: SMART, temperature, wear, errors | stormdrive `:9092/metrics` | **missing** (404) | stormdrive#18 |
| volumes, slabs, IO | stormblock `:9090/metrics` | guarded (engine token) | stormblock#197 (one gauge never set) |
| workloads per container | cadvisor `:9096/metrics` | serves; **root cgroup only** | cadvisor#3 |
| node and containers | kubelet `:10250/metrics`, `/metrics/cadvisor` | guarded (bearer) | rustkube-node#36 (done), #21 |
| apiserver | `:6443/metrics` | ok, but unauthenticated | rustkube#90 |
| controller-manager, scheduler | `:10257`, `:10259` (plain HTTP) | ok, thin | rustkube#90 |
| datastore | fastetcd `127.0.0.1:2381` | **loopback only** | #64 (see below) |
| VMs | stormvm | **missing** (nothing on `:9095`) | stormvm#48 |
| network | cilium `:9962`, operator `:9963`, hubble `:9965` | ok | — |
| network: L7 router | stormlb | **missing** (404 on `:80`) | stormlb#12 |
| cluster DNS | CoreDNS `:9153` on the pod network | not reachable off the node | — |
| console | stormconsole `:9094/metrics` | **200 with HTML** | stormconsole#41 |
| every service's supervisor | stormd, port+100 (`:9192` …, stormlb `:180`, stormimds `:8269`) | ok | — |
| stormd: stormstorage, stormipmi | `:9193`, `:9197` | **no answer** | #139 |

kube-proxy has no level: Cilium replaces it (`kube-proxy-replacement: 'true'`).

## Not decided: where the metrics are collected and viewed

#64 asks for a scraper, either on the node or central, and a page in
stormconsole. That choice decides how the endpoints above are reached:

- **On the node**, a host-network scraper reads loopback (fastetcd `:2381`),
  the pod network (CoreDNS), and the engine and kubelet tokens, all without
  leaving the node.
- **Central**, the scraper needs each endpoint on the node's address and a
  credential for each guarded one. fastetcd's metrics would have to leave
  loopback.

Until that is decided, fastetcd's bind and the check's treatment of guarded
endpoints stay as they are.
