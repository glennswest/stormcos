# API health at the OS level (#458)

**Owner, 2026-10-08:** "we need health management for every API, at the OS
level." On 10-08 the Dell's storage engine held its volume mutex through a
6+ minute template build. Every call behind it stalled, three test builds
failed, and nothing at the OS level noticed (stormblock#358).

Status: **being built.** This page is the shape and the probe each service
declares; the mechanism is in the issues named below.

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
