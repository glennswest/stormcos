# The control plane as kubelet static pods (#559)

**Owner, 2026-10-13 (#556):** "static pods please". fastetcd, kube-apiserver,
kube-controller-manager and kube-scheduler run under the kubelet as static
pods, so startup, liveness and readiness are Kubernetes probes, as for every
other workload ("liveness from stormd is obsolete", 10-10). In the release
that switches, their boot.d units and stormd's stalled-API restarts
(`[[process.api]] restart_after_stalled_secs`) go.

## What exists

- The kubelet (rustkube-node) runs static pods from `--pod-manifest-path`
  with no apiserver. stormcos passes `/etc/kubernetes/manifests`, the
  stormpump golden's, bound in read-only (phase 1, a64bfb0; empty so far).
- `stormpump://<golden>` images run in static pods (rustkube-node#124), each
  in its own clone of the golden. The downward API (`status.hostIP`) and
  `startupProbe` (which holds liveness and readiness until it passes) are
  supported.
- The kubelet already starts before the apiserver: its `ready_probe` only
  gates its stormd's dependents.

## The manifests (`deploy/static-pods/`, checked by `deploy/test/static-pods.sh`)

| pod | image | probes | status |
|---|---|---|---|
| `fastetcd` | `stormpump://fastetcd` | startup `:2381/livez` 60 × 10 s, liveness `:2381/livez`, readiness `:2381/readyz` | drafted |
| `kube-controller-manager` | `stormpump://rustkube-controller-manager` | HTTPS `:10257/healthz` (startup 10 min, liveness, readiness) | drafted |
| `kube-scheduler` | `stormpump://rustkube-scheduler` | HTTPS `:10259/healthz` | drafted |
| `stormcert` | `stormpump://rustkube-apiserver` | the server's `:9098/readyz` | generated in the apiserver golden |
| `kube-apiserver` | `stormpump://rustkube-apiserver` | HTTPS `:6443/healthz` | generated in the apiserver golden |

Every hostPath is `type: Directory`: nothing is created on the read-only
root (#470). Every probe is on loopback.

## The apiserver golden, split (phases 3 and 4)

Today one stormd in the apiserver golden runs about 50 processes: about 45
stormcert one-shots (init, the SA key, every serving/client/peer pair,
every ServiceAccount token, the four Cilium Secret writers), the stormcert
server (:9098), the renew loop and the apiserver. As pods:

- **`stormcert` pod:**
  - an **init container** runs every one-shot, in the order stormd runs them
    today. The script is generated at build time from the same config, so the
    list can't drift;
  - a **`stormcert` container** runs the server, with probes on `:9098/readyz`;
  - a **`renew` container** runs `stormcert-agent renew` in a loop;
  - a **`cilium-secrets` container** writes the four Secrets once the apiserver
    answers. It is cilium-gated as now, and then sleeps; renew refreshes them.
- **`kube-apiserver` pod:** an init container waits for its tier-0 files (CA,
  SA key, serving pair, etcd client pair), then the apiserver runs with the
  same args. Probes: `/livez`, `/readyz` on `:6443` over HTTPS.

**Generated, not copied** (`deploy/static-pods/gen-apiserver-pods.py`, run as
the apiserver golden is built): it reads the golden's own stormd config and
writes `etc/kubernetes/static/{stormcert,kube-apiserver}.yaml` and
`usr/libexec/stormcos/stormcert-mint`, so the pods carry exactly the
processes, flags and order the units do. The kubelet already mounts
`/pallets`, so at the switch the stormpump golden's manifest dir links to
`/pallets/rustkube-apiserver/etc/kubernetes/static/*.yaml`, as manifests.d
links the network's manifests.

## The switch (phase 5)

One release: the manifests go into the stormpump golden's
`/etc/kubernetes/manifests`, the four boot.d units go, and the goldens' stormd
configs lose the processes that moved. Rolled back as a release, like any
other. The live check (phase 6): an install, then a reboot with a fastetcd
database of at least 300 MB that the startup probe lets open (#186), every
workload ready, and a power cut.

## Open, decided in the work

stormcluster's per-node overrides (`env.d/<spec>`, #282: fastetcd's data dir,
the kubelet's apiserver) apply to boot.d specs; a static pod's args are its
manifest's. They need a home before the switch, for example a manifest
variant chosen per role.


Whether the goldens keep stormd at all once nothing in them needs it. How
stormupdate replaces static manifests on an update (it swaps the stormpump
golden, which carries them).
