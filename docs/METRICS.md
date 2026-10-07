# Metrics on a node

Every level of a node serves Prometheus metrics, under upstream's names where
an upstream exists (#64). This page lists what a node serves, where, and who
owns each gap. `deploy/test/check-metrics.sh` checks the same list:

```bash
NODE=192.168.30.2 deploy/test/check-metrics.sh      # exit 1 while anything is missing
SC_BUILD_NO_ISSUE=1 sc-build 'NODE=192.168.30.2 deploy/test/check-metrics.sh'   # from dev; no build-failure issue (#281)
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
| controller-manager, scheduler | `:10257`, `:10259` (HTTPS, node-CA pairs; `/metrics` needs a bearer with `get /metrics`, ironprom's own `kube-system/ironprom` token bound to `system:monitoring`, #384) | ok, thin | rustkube#90 |
| datastore | fastetcd `:2381` (plain HTTP, `/metrics` only) | loopback only on 11.50; every address from #242 (not in a release yet) | #242 |
| VMs | stormvm | **missing** (nothing on `:9095`) | stormvm#48 |
| network | cilium `:9962`, operator `:9963`, hubble `:9965` | ok | — |
| network: L7 router | stormlb | **missing** (404 on `:80`) | stormlb#12 |
| cluster DNS | CoreDNS `:9153` on the pod network | not reachable off the node | — |
| console | stormconsole `:9094/metrics` | **200 with HTML** | stormconsole#41 |
| every service's supervisor | stormd, port+100 (`:9192` …, stormlb `:180`, stormimds `:8269`) | ok | — |
| stormd: stormrdp, stormcluster | `:9201`, `:9202` | not in a release yet (their goldens wait on compose reading a current spec) | stormcentral#86 |
| stormd: stormstorage, stormipmi | `:9193`, `:9197` | stormstorage ok (11.80, after stormpump#54); stormipmi only on a bastion (`PROFILE=bastion`) | — |

kube-proxy has no level: Cilium replaces it (`kube-proxy-replacement: 'true'`).

## Collected on the node (owner, 2026-09-27)

Each node scrapes itself. Its scraper is **ironprom**, the Prometheus-compatible
server in Rust, on the host network at `:9091` (its stormd at `:9191`), with
the config in `deploy/metrics/ironprom-node.yml`:

- Every target is reached over loopback. fastetcd's metrics are on
  `127.0.0.1:2381` too; since #242 they also answer on the node's address,
  read-only, for stormcentral's probes. CoreDNS is reached through its ClusterIP.
- The guarded targets use tokens that never leave the node. The engine's
  token comes from `/run/stormblock/engine/api_token` (#104). The kubelet and
  apiserver get the node-admin token and CA from `/data/stormcert`, read-only,
  as the fedora login has them (#60).
- A target that does not serve yet shows as `up == 0`, so every gap in the
  table above is visible in the same place as the data.
- stormconsole shows it, and stormcentral or anything else federates from
  ironprom's `/federate` or queries `/api/v1`.

`deploy/test/ironprom-node.sh` builds ironprom on dev and starts it on this
config, which proves the config parses. With `NODE` set, it aims the jobs at
the node and reads each job's health back from `/api/v1/targets`.

**Not on the node yet.** ironprom needs a stormcentral component (it has no
session or golden), image members and mounts. Those wait on stormcentral#86,
because composing cannot add an image member today. Until then the node has
no scraper, and `check-metrics.sh` remains the check.
