# Security on a node

**The rule (owner, 2026-09-25, #81).** Every listening API on a node is TLS
with a stormcert-issued certificate. Every client verifies it against the
node CA and authenticates, with a client certificate or a token. Nothing
answers anonymously except health probes on a separate port.

`deploy/test/check-security.sh` checks the rule from off the node and exits 1
on any listener that breaks it:

```bash
NODE=192.168.30.2 deploy/test/check-security.sh
```

## Latest run: C2NR0Q2 on 11.51, 2026-09-27

`check-security.sh`: 36 open ports, 35 break the rule (only 22 passes).
Changes since the 11.50 table below:

- **5100 (registry), 9093 and 9193 (stormstorage) are back.** All three are
  plaintext, and the registry serves `/metrics` and stormstorage serves `/`
  anonymously.
- **4245 (hubble-relay, gRPC) is new.** It is plaintext, and hostNetwork by
  design (`75-hubble-relay.yaml`).
- **4222 is open and unidentified.** It answers no HTTP, and nothing in the
  platform's repos names the port. It is listed as a gap until its owner is
  found.

## Inventory: C2NR0Q2 on 11.50, 2026-09-27

Measured from stormcentral.g8.lo with a TCP connect scan of every port, then
an anonymous request to each open one: TLS handshake, `GET /`, `GET /metrics`,
and for stormd `GET /api/v1/processes` and `/api/v1/logs`.

| port | what | TLS | anonymous gets | who calls it | gap |
|---|---|---|---|---|---|
| 22 | sshd (fedora login container) | ssh | nothing (key only) | people, stormcentral | — |
| 6443 | apiserver | yes, node CA (`CN=<node>.cluster.local`) | `/metrics`, and on `sno` everything (anonymous is cluster-admin) | control plane, kubelet, services, sc | #76, rustkube#90 |
| 2379 | fastetcd client | **no** | the whole datastore, every Secret included, on the node's address | the apiserver (over loopback) | #81: mTLS needs rustkube etcd TLS flags and the CA minted before fastetcd starts |
| 2380 | fastetcd peer | **no** | raft, on the node's address | other members | #81 (same) |
| 9090 | storage engine | **no** | nothing (401, bearer required) | registry, kubelet, stormstorage, console, stormdrive, stormvm | stormblock#107 (token done; TLS open) |
| 10250 | kubelet | yes, **self-signed** (`rcgen`), not the node CA | nothing (401) | apiserver, metrics | fixed in source (#81): the apiserver golden mints `kubelet-serving` from the node CA and the kubelet serves it; not yet in a release. A first boot can still race to the fallback (rustkube-node#89, stormd#31) |
| 10257, 10259 | controller-manager, scheduler metrics | **no** | `/metrics` | scrapers | rustkube#90 |
| 9098 | stormcert cluster tier | **no** | `/metrics` | nodes asking for certificates | #81 |
| 9081–9085 | stormd of fastetcd, apiserver, controller-manager, scheduler, kubelet | **no** | **`/api/v1/processes`, `/api/v1/logs`**, and the unauthenticated POST start/stop/restart of every process | stormconsole, people | #81: stormd auth is off, and only takes an inline token |
| 9192, 9194–9196, 9199, 180, 8269 | stormd of stormdrive, stormconsole, stormvm, cadvisor, vmimages, stormlb, stormimds | **no** | the same: processes, logs, start/stop/restart | stormconsole, people | #81 (same) |
| 9092 | stormdrive | **no** | the UI and drive API | stormconsole, people | #81 |
| 9094 | stormconsole | **no** | the whole console, including its actions (pod delete) | people | #81 |
| 9096 | cadvisor | **no** | `/metrics` | scrapers | cadvisor#4, #143 |
| 9099 | vmimages | **no** | its API | the kubelet, people | #81 |
| 80 | stormlb router | **no** | routed hosts | anyone (ingress) | TLS termination is stormlb's job: #81 |
| 9962, 9963, 9965 | Cilium agent, operator, Hubble metrics | **no** | `/metrics` | scrapers | #81 (Cilium config) |
| 4240, 4244 | Cilium health, Hubble peer | **no** | health / Hubble API | Cilium | #81 (Cilium config: Hubble TLS) |
| 5100 | registry | — | not listening (#135) | nodes, test runner | #81 once it is back |
| 9093, 9097 | stormstorage, stormipmi | — | not listening (#139) | — | stormstorage#6 when back |

stormimds (8169) answers only on the link-local address VMs use, by design.
The ironprom scraper (#64, `:9091`) is not on the node yet.

## What an attacker on the node's network gets today

- **The datastore:** fastetcd on `:2379`, plaintext and unauthenticated. Every
  Secret and ServiceAccount token, readable and writable.
- **Every process:** each stormd API stops, starts and restarts its processes,
  the apiserver's included, and serves their logs.
- **Cluster-admin:** on `sno` (every release today, as stormcentral stages
  `PROFILE=sno`), the apiserver treats anonymous requests as cluster-admin (#76).
- **The console,** with its actions.

These four are the priority; the others are read-only exposure.
