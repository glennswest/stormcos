# API health at the OS level (#458)

**Owner, 2026-10-08:** "we need health management for every API, at the OS
level." On 10-08 the Dell's storage engine held its volume mutex through a
6+ minute template build. Every call behind it stalled, three test builds
failed, and nothing at the OS level noticed (stormblock#358).

Status: **built end to end.** The mechanism is stormd#49 and stormpump#127.
stormcos's own images declare their probes (below, "In the images"), and the
service goldens' declarations come from stormcentral's registry
(stormcentral#596). Every container that runs stormd reaches PID 1's node
summary the same way:
- its stormd config names `[api_health] state_file =
  "/run/stormpump/health.d/<container>.json"` (stormd#52). stormcos writes it
  for the stage-built images, and stormcentral for service goldens with `apis`;
- its boot.d unit binds `/run/stormpump/health.d` read-write (volume
  `sphealth`).

The 16 stormd containers are: stormcert, the kubelet, and the 14 node
services. fastetcd, the apiserver, controller-manager and scheduler are
kubelet static pods since #559: their probes are the kubelet's, and stormcert's
stormd reports their APIs without acting on them. The console's node view
reads the summary (stormconsole#123): its unit binds `/run/stormpump`
read-only, so `/run/stormpump/health.json` is at its default `[health]
summary_file`, and system-data read-only at `/system-data`, so each
process's changes are at `/system-data/history/api/` (#525). The `/run/stormpump`
bind comes before the console's own read-write `health.d` bind: binds are made
in the order written, and the other way round would hide it.

## The mechanism

- **stormd** (stormd#49) probes each supervised process's declared APIs: a
  cheap *real* read, not `/healthz`, at a set rate, against a p50/p99 latency
  budget and a timeout.
- **stormpump** (stormpump#127) does the same for services it starts with no
  stormd (the storage engine first), and merges every container's state into
  one node health summary.
- **States:** `healthy`, `slow` (over the p99 budget), `stalled` (no answer within
  the timeout) and `down` (refused or erroring). Each change is logged loudly
  and kept in `system-data/history/api/` (#456).
- **Action, opt-in per API:** restart after N stalled minutes through stormd's
  restart policy, logged as such. Never silent and never by default. Callers
  still retry; health management finds a stall, and retries ride it out.
- **Seen and used:** the console's node view shows each API's state and
  latency and alerts on a stall (stormconsole#123). stormcentral's registry
  carries each component's declarations, and its test runs report
  "infrastructure: <service> API stalled since …" instead of a test failure
  (stormcentral#596).

## In the images (#458)

What stormcos's own images declare today (`deploy/build-goldens.sh`, checked
by `deploy/test/stage-build.sh`):

| image | who probes | API | request | p99 | timeout | restart after stalled |
|---|---|---|---|---|---|---|
| stormpump `00-stormblock` | PID 1 | `volumes` | `GET http://127.0.0.1:9090/api/v1/volumes?limit=1`, engine token | 200 ms | 10 s | never |
| stormpump `10-registry` | PID 1 | `catalog` | `GET http://127.0.0.1:5100/v2/_catalog?n=1`, engine token | 200 ms | 10 s | never (PID 1 does not restart) |
| stormcert (apiserver golden, stormcert.toml) | stormd | `readyz` | `GET https://127.0.0.1:9098/readyz` (its store) | 200 ms | 10 s | 600 s |
| stormcert, reporting fastetcd (#559) | stormd | `fastetcd-readyz` | `GET https://127.0.0.1:2379/readyz`, the apiserver's etcd client pair | 50 ms | 5 s | never (the kubelet's probes act) |
| stormcert, reporting the apiserver | stormd | `apiserver-namespace-default` | `GET https://127.0.0.1:6443/api/v1/namespaces/default`, node-admin token | 200 ms | 10 s | never (the kubelet's probes act) |
| stormcert, reporting controller-manager, scheduler | stormd | `controller-manager-healthz`, `scheduler-healthz` | `GET https://127.0.0.1:10257` / `10259` `/healthz` | 100 ms | 5 s | never (the kubelet's probes act) |

A stormpump from before #559 runs the four goldens' own stormd configs, which
still carry their old declarations (fastetcd `readyz` never restarted; the
apiserver's `namespace-default` and the controller-manager's and scheduler's
`healthz` restarted after 600 s).
| rustkube-node (kubelet) | stormd | `pods` | `GET https://127.0.0.1:10250/pods`, node-admin token | 300 ms | 10 s | 600 s |

The kubelet authorises the probe's bearer through the apiserver, so an
apiserver stall shows on both; the apiserver's own entry says which.

## What each service declares (draft, stormcos#458)

stormcos writes these into each image's stormd config (or its boot.d unit)
once stormd#49 and stormpump#127 take them. Budgets are starting points, to
be tuned against the history the probes keep.

| service | port | probe (a cheap real read) | p99 budget | timeout | restart after stalled |
|---|---|---|---|---|---|
| storage engine (stormblock) | 9090 | `GET /api/v1/volumes?limit=1` (engine token) | 200 ms | 10 s | no (it holds every volume) |
| sbregistry | 5100 | `GET /v2/` | 200 ms | 10 s | 10 min |
| fastetcd | 2379 | `POST /v3/kv/range` on one key (mTLS) | 50 ms | 5 s | no (the datastore) |
| apiserver | 6443 | `GET /api/v1/namespaces/default` (ironprom's token) | 200 ms | 10 s | 10 min |
| kube-controller-manager, -scheduler | 10257, 10259 | `GET /healthz` (their only cheap read) | 100 ms | 5 s | 10 min |
| kubelet | 10250 | `GET /pods` (node bearer) | 300 ms | 10 s | 10 min |
| stormcert cluster tier | 9098 | `GET /readyz` plus a trust-bundle read | 200 ms | 10 s | 10 min |
| stormdrive | 9092 | `GET /api/v1/drives` | 500 ms | 15 s | 10 min |
| stormstorage | 9093 | `GET /api/v1/health` | 300 ms | 10 s | 10 min |
| stormconsole | 9094 | `GET /api/v1/status` | 300 ms | 10 s | 10 min |
| stormvm | 127.0.0.1:9095 | `GET /api/v1/vms` | 300 ms | 10 s | no (it runs the VMs) |
| vmimages | 9099 | `GET /api/v1/images` | 300 ms | 10 s | 10 min |
| stormcluster | 9102 | `GET /api/v1/cluster` (node-CA pair) | 300 ms | 10 s | 10 min |
| stormlb | 80 | a request to its own status route | 100 ms | 5 s | 10 min |
| stormimds | 127.0.0.1:8169 | `GET /admin/health` | 100 ms | 5 s | 10 min |

The engine, fastetcd and stormvm never restart on a stall: restarting them
takes down every volume, the cluster's store, or every VM. A stall there is an
alert and a finding for its own project.
