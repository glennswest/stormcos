# Metrics on a node

Every level of a node serves Prometheus metrics, under upstream's names where
an upstream exists (#64). This page lists what a node serves, where, and who
owns each gap. `deploy/test/check-metrics.sh` checks the same list:

```bash
NODE=192.168.30.2 deploy/test/check-metrics.sh      # exit 1 while anything is missing
SC_BUILD_NO_ISSUE=1 sc-build 'NODE=192.168.30.2 deploy/test/check-metrics.sh'   # from dev; no build-failure issue (#281)
```

It probes from off the node, the way stormcentral's install checks do, and
since ironprom is on every node (#1019) it also asks the node's own scraper.
A level served on loopback only (stormdrive, stormport, stormraid, stormvm, coredns, the
cilium agent, operator and Hubble), or behind a token or client pair the
check does not hold (the engine, kubelet, controller-manager, scheduler), is
**ok** when its job is `up` in the node's ironprom (`:9091`, `up{job=…}`):
the scraper holds the tokens, so up there means served and read. With no such
job, or `up` 0, it is **MISSING** with its owner. Given `KUBELET_TOKEN`,
`ENGINE_TOKEN`, `STORAGE_TOKEN` (stormdrive), `KUBE_TOKEN` or `CONSOLE_TOKEN`, the check reads
the endpoint itself instead. cadvisor's per-container and NIC lines are read
from the scraper's copy when cadvisor answers 401 off the node (#64).

The network levels follow the node's flavour (`FLAVOUR=cilium|flowsdn`, else
found from the agent's own series in the scraper: `flowsdn_build_info` means
flowsdn, `cilium_controllers_failing` cilium; #64 replaced cadvisor's
`cilium_host` NIC, which 14.09's cilium nodes no longer show). On a cilium node it
also reads two values from the scraper and wants both 0:
`sum(cilium_controllers_failing)` and `sum(cilium_unreachable_nodes)`
(stormcos-cilium#8: the medium suite can no longer read the agent's loopback
metrics). On a flowsdn node the agent serves `/metrics` on the same `127.0.0.1:9962`
(flowsdn#420, from flowsdn f7097dc), so the scraper's one network job,
`cilium-agent`, reads it there under flowsdn's own names. The check wants that
job up, `flowsdn_build_info` present, and `flowsdn_controllers_failing` and
`flowsdn_unreachable_nodes` 0 (#1045). flowsdn has no operator yet
(flowsdn#337).

**Measured 2026-11-19, 12.95:** pvetest1 (cilium): 0 missing, every one of
the scraper's 29 targets up, controllers failing 0, unreachable nodes 0.
pvetest2 (flowsdn): 1 missing, flowsdn#420.

## What uses a node's CPU (#1834)

```bash
NODE=192.168.31.203 deploy/test/node-cpu.sh      # WINDOW=1h TOP=20 to look wider
```

It reads only the node's ironprom: the node's CPU, each cgroup with its pod,
the services stormd runs, and refused API calls that loop. It exits 1 when the
node was over 90% busy for 30 min, or when a cgroup under `/stormpump/pods` that
no pod claims uses CPU: a deleted pod's surviving process (stormpump#351), five
of which pegged pvetest1 for days in December 2026.

Still missing, and `check-metrics.sh` says so: names on node services' cgroups
(rustkube-node#407) and an alert (ironprom#96). stormcentral does not read any of
it yet (stormcentral#2617), nor does the console chart it (stormconsole#414).

## The map, measured on 11.50 (C2NR0Q2, 2026-09-27)

| level | endpoint | state | owner |
|---|---|---|---|
| drives: SMART, temperature, wear, errors | stormdrive `:9092/metrics` (HTTPS from its node-CA pair since #352; reads need a credential once `allow_anonymous` goes, stormconsole#49) | **missing** (404) on 11.50; served since stormdrive#18 | — |
| volumes, slabs, IO | stormblock `:9090/metrics` (https from the node CA; the node scraper reads it over TLS since #374) | guarded (engine token) | stormblock#197 (one gauge never set) |
| workloads per container | cadvisor `:9096/metrics` (https, review auth since #143; the node's ironprom reads it with `ironprom.token`) | serves every `/stormpump/w…` workload; pod labels from the kubelet's identity records (host `/run` read-only at `/hostrun`, #391, rustkube-node#84) | cadvisor#3 |
| each NIC's MTU and speed | cadvisor `:9096/metrics`: `machine_nic_mtu_bytes{device, mac}`, `machine_nic_speed_mbps` (-1: the driver reports none), refreshed every 5 min | serves (cadvisor ≥ 32b167d); `EXPECT_MTU=9000 deploy/test/check-metrics.sh` fails while no NIC runs at 9000 (#637) | cadvisor#29 (done) |
| host ports: link, speed, FEC, FEC corrected/uncorrectable blocks, rx/tx, errors, drops, pause, module temperature and power | stormport `127.0.0.1:9112/metrics` (`storm_port_*`, labelled `node`, `ifname`, `mac`; `/healthz`), loopback only: the node's ironprom reads it (`stormport` job) | new in #960; its object per port is `NetworkPort` (docs/NIC.md) | stormpump#236 |
| RAID integrity: per member checksum mismatches, blocks repaired, read/write/PI errors, last rot; per set unrecoverable rows, scrub passes and the last one | stormraid `127.0.0.1:9470/metrics` (`stormraid_member_*`, `stormraid_set_*`, `stormraid_scrub_*`, labelled `node, set, drive, bay, slot, member`), loopback only: the node's ironprom reads it (`stormraid` job) | new in #1466 (stormraid v0.27.0); ironprom#53's rules and the console's Integrity trend read it | stormraid#80 |
| node and containers | kubelet `:10250/metrics`, `/metrics/cadvisor` | guarded (bearer) | rustkube-node#36 (done), #21 |
| apiserver | `:6443/metrics` (needs a bearer with `get /metrics` since #384) | ok; unauthenticated on 11.50 | rustkube#90 |
| controller-manager, scheduler | `:10257`, `:10259` (HTTPS, node-CA pairs; `/metrics` needs a bearer with `get /metrics`, ironprom's own `kube-system/ironprom` token bound to `system:monitoring`, #384) | ok, thin | rustkube#90 |
| datastore | fastetcd `:2381` (plain HTTP, `/metrics` only) | loopback only on 11.50; every address since #242 | — |
| VMs | stormvm | **missing** (nothing on `:9095`) on 11.50; stormvm#48 is done, but stormvm listens on loopback only (`--addr 127.0.0.1:9095`), so only the node's scraper reaches it | — |
| network | cilium `:9962` (loopback since #482), operator `:9963` and hubble `:9965` (mutual TLS since #482) | the agent ok; operator and Hubble wait for their Secrets and the scraper's client pair | #327 |
| network: L7 router | stormlb `:9111/metrics` (plain, read-only, node address and loopback; `[metrics] listen = "auto:9111"` since stormlb#30, which moved it off stormblock-csi's 9104) | served since stormlb#12; scraped and checked since #367; the node scraper and check-metrics read 9111 since #64 (14.09's job still read 9104 and was down) | stormfw#20: the firewall's `metrics` rule still names 9104 |
| cluster DNS | CoreDNS `:9153` on the pod network | not reachable off the node | — |
| console | stormconsole `https://:9094/metrics` (http answers 308) | served since stormconsole#41; **guarded**: a credential when the console's authentication is on (the install apiToken, a session or a mapped client certificate). Not a job of the node scraper: check-metrics reports it `guarded`, which is not missing | — |
| every service's supervisor | stormd, port+100 (`:9192` …, stormlb `:180`, stormimds `:8269`) | ok | — |
| stormd: stormrdp, stormcluster | `:9201`, `:9202` | in the releases since stormcentral#86; not measured here | — |
| stormd: stormstorage, stormipmi | `:9193`, `:9197` | stormstorage ok (11.80, after stormpump#54); stormipmi on every SNO since #269 | — |

kube-proxy has no level: it is not run. Cilium replaces it
(`kube-proxy-replacement: 'true'`), and the flowsdn flavor handles Services
itself.

## ironprom's own volume: 90 days, grown on the node (#1021)

`ironprom-data` is 512M in the image. 90 days of a node's series is 8–18 GB
on an idle test node (about 33k series, 90–200 MB a day, measured on 12.95),
so ironprom grows its own volume, as the registry grows `registry-data`
(owner's choice B on #1021: "We need the ability to enlarge space"). With
`--storage.volume.engine-url`, every 5 minutes (ironprom#64):
- it sizes the volume for `retention.time` (90d) × its blocks' measured
  density, plus headroom;
- it PATCHes the engine's `volumes/ironprom-data` `spec.sizeBytes`, capped by
  the data slabs' room;
- it holds size retention under what the filesystem has, so the volume never
  fills.

Its unit already binds the node CA and the engine token read-only. The flags
are the component registry's (the master's): `--storage.volume.engine-url
https://127.0.0.1:9090`, `ca-file /data/stormcert/ca.crt`, `token-file
/run/stormblock/engine/api_token`, `--storage.tsdb.retention.time=90d`.
`ironprom_volume_bytes` and `ironprom_retention_effective_seconds` on `:9091`
say how big it is and how far back it goes. `IronpromRetentionShort` fires when
the room ran out before 90 days.

## Collected on the node (owner, 2026-09-27)

Each node scrapes itself. Its scraper is **ironprom**, the Prometheus-compatible
server in Rust, on the host network at `:9091` (its stormd at `:9191`), with
the config in `deploy/metrics/ironprom-node.yml`:

- Every target is reached over loopback, but CoreDNS. fastetcd's metrics are on
  `127.0.0.1:2381` too; since #242 they also answer on the node's address,
  read-only, for stormcentral's probes. CoreDNS is reached through its ClusterIP.
- The guarded targets use credentials that never leave the node, all from
  tier-0 (`/data/stormcert`, read-only) but the engine's:
  - stormblock: the engine's token, `/run/stormblock/engine/api_token` (#104);
  - the kubelet (`/metrics`, `/metrics/cadvisor`): the node-admin token and CA,
    as the fedora login has them (#60);
  - the apiserver, controller-manager and scheduler (all HTTPS): ironprom's own
    token, `ironprom.token` (`kube-system/ironprom`, bound to
    `system:monitoring`, `95-ironprom.yaml`, #384), never the node-admin token;
  - stormdrive (HTTPS): ironprom's node-CA client pair, `ironprom-client`
    (#352).
- A target that does not serve yet shows as `up == 0`, so every gap in the
  table above is visible in the same place as the data.
- stormconsole shows it, and stormcentral or anything else federates from
  ironprom's `/federate` or queries `/api/v1`.

`deploy/test/ironprom-node.sh` builds ironprom on dev and starts it on this
config, which proves the config parses. With `NODE` set, it aims the jobs at
the node and reads each job's health back from `/api/v1/targets`.

**On every node since #1019.** ironprom is a service component built by
stormcentral from its registry entry (port 9091, health `/-/ready`, its config
from this repo's `deploy/metrics/ironprom-node.yml`). The image carries
`ironprom` and `ironprom-logs` on the system slab and `ironprom-data` (512M) on
the data slab, so an install or update keeps the series. The stormpump unit
starts it on the host network with tier-0 and `/run/stormblock` read-only, and it
reports to PID 1's health like every stormd service. The console's alarm list
reads its `/api/v2/alerts` at `127.0.0.1:9091`. The data slab had 559 MiB left,
so 512M holds days of the node's series, not the 90 days asked: that needs a
bigger slab or a volume of its own.
