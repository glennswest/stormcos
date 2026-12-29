# The control plane as kubelet static pods (#559)

**Owner, 2026-10-13 (#556):** "static pods please". fastetcd, kube-apiserver,
kube-controller-manager and kube-scheduler run under the kubelet as static
pods, so startup, liveness and readiness are Kubernetes probes, as for every
other workload ("liveness from stormd is obsolete", 10-10). stormd's
stalled-API restarts (`[[process.api]] restart_after_stalled_secs`) no longer
apply to them: stormd only reports.

## How a node runs them

```
stormpump (PID 1), boot.d 30-kube
├── stormcert              stormd container, apiserver golden, stormcert.toml:
│                          tier-0, every pair and token, the stormcert server,
│                          renew, the Cilium Secret writers; reports the four
│                          APIs below (never acts on them)
├── fastetcd               ┐ busybox tasks (deploy/node/static-pod.sh): each
├── rustkube-apiserver     │ places its golden's manifest in
├── rustkube-controller-   │ /run/kubernetes/manifests and removes it on stop
│   manager                │
├── rustkube-scheduler     ┘
└── rustkube-node          the kubelet: --pod-manifest-path /run/kubernetes/manifests
                           (the host's /run, bound in); runs the four pods
```

- **Images are the node's own pallets**, `image: /pallets/<golden>`: the
  kubelet clones the golden per container (rustkube-node container_roots).
  Never `stormpump://`, which the kubelet refuses to run since
  rustkube-node#249 (a node service is PID 1's, never a pod).
- **Generated, not copied.** Each of the four goldens carries its pod,
  `etc/kubernetes/static/<pod>.json`, written at build by
  `deploy/static-pods/gen-static-pod.py` from the golden's own stormd config
  (the process's program and args, `${NODE_IP}` as `$(NODE_IP)` from the
  downward API) and a template, `deploy/static-pods/<pod>.yaml` (image,
  probes, volumes, extra env). So a pod's flags are exactly what the stormd
  unit ran.
- **stormcert stays a stormd container.** The kubelet waits for its own
  credentials (CA, client pair, serving pair) for 60 s and then exits, before
  it runs any pod, so the mints cannot be a pod it starts. The apiserver
  golden carries `etc/stormd/stormcert.toml`, its config.toml less the
  `apiserver` process (`gen-stormcert-config.py`); config.toml stays whole.
  Since #1665 the unit reads it from the stormpump root
  (`/usr/share/stormcos/stormcert`, bound read-only over `/etc/stormd`), with
  `stormcert-server.toml` beside it. The source is `deploy/stormcert/`; the
  apiserver image keeps the same copy until its recipe is rustkube's own.
- **Roles and env.d keep working.** The four specs keep their names and their
  `roles=sno,master` start lines: on a worker none runs, and when stormcluster
  changes the role, stormpump stops or starts the task, which removes or
  places the manifest, and the kubelet follows (stormpump#88). An
  `env_default` in the config (fastetcd's `FASTETCD_DATA_DIR`, #282, and its
  membership `FASTETCD_NAME`, `FASTETCD_INITIAL_CLUSTER`,
  `FASTETCD_INITIAL_CLUSTER_STATE`, #635) is
  `@@VAR@@` in the manifest, listed with its default in `<pod>.env`; the task
  fills it from env.d/<spec> or the default, and a change to env.d restarts
  the task, so the pod is placed again with the new value. A value may be
  empty only where its default is (`FASTETCD_INITIAL_CLUSTER`: a cluster of
  one), and may hold `[` `]` for an IPv6 peer URL.

## The pods

Named as kubeadm names them. A static pod's mirror is `<pod>-<node>`, and PID
1's asset mirror already publishes each placing task as `<spec>-<node>`
(`fastetcd-<node>` is the task, `etcd-<node>` would be the pod).

| pod | image | probes |
|---|---|---|
| `etcd` (fastetcd) | `/pallets/fastetcd` | startup `:2381/livez` every 1 s × 600 (10 min), liveness `:2381/livez` every 10 s, readiness `:2381/readyz` every 2 s |
| `kube-apiserver` | `/pallets/rustkube-apiserver` | HTTPS `:6443/healthz` (startup every 1 s up to 10 min, liveness every 10 s, readiness every 2 s) |
| `kube-controller-manager` | `/pallets/rustkube-controller-manager` | HTTPS `:10257/healthz` |
| `kube-scheduler` | `/pallets/rustkube-scheduler` | HTTPS `:10259/healthz` |

The startup probe holds liveness and readiness until a large store has opened
(#186: a 287 MB store was killed 20 s in). It probes every second, 600 times:
the same 10-minute ceiling, but a component is seen within a second of
answering. Every 10 s cost each boot one period after the component was up
(12.30, #596). Every hostPath is `type:
Directory`, nothing is created on the read-only root (#470), and every probe
is on loopback. Nothing waits on anything else: an apiserver that starts
before fastetcd answers exits and is restarted.

**The cluster manifests come from the stormpump root** (#1665, #1659 option
A). The apiserver pod mounts the root's `/usr/share/stormcos/kubernetes/manifests.d`
read-only over its image's `/etc/kubernetes/manifests.d` (`--manifest-dir`).
The pod networks' manifests are in that directory's `network/` subdirectory,
which the applier never reads as a manifest. `manifests.d`'s links into it
(`/pallets/cilium/usr/../../../etc/kubernetes/manifests.d/network/cilium/…`)
still resolve only where that network's golden is mounted. So the manifests
move with stormcos and not with the apiserver image, which rustkube#403 builds
with an empty `manifests.d`. The apiserver golden ships with
golden-stormpump-ca2ea2f50108 or later, the first root carrying them, and the
root ships with what those manifests need.

## Pairing

The release that switches carries **stormpump with all four goldens built
from the same stormcos** (or later). A stormpump from before runs the goldens'
stormd configs as it always did (config.toml is unchanged), so new goldens
with an old stormpump still boot the old way. New stormpump with a golden from
before has no manifest to place: its task fails with "the <pallet> image
predates static pods", and that control-plane component does not run.
stormcentral enforces it: the stormpump recipe prints `@@SHIPS_WITH
stormpump fastetcd@>=golden-fastetcd-1b0d074fdf66 …` (all four and
rustkube-node), and compose refuses a release that splits them.

The other way since #635: the etcd pod's `FASTETCD_INITIAL_CLUSTER` defaults
to empty (a cluster of one), and only a placer from stormcos a7ac474 on allows
an empty value; an older stormpump refuses the etcd pod. So the fastetcd recipe
prints `@@SHIPS_WITH fastetcd stormpump@>=golden-stormpump-b954ec5b4ade`.

## Checks

- `deploy/test/static-pods.sh`: every template is a kube-system Pod on the
  host network, image a carried pallet, no command or args of its own,
  Directory hostPaths, a startup probe of at least 10 minutes, loopback probes.
- `deploy/test/static-pod-placer.sh`: the task places a manifest with its
  default and with an env.d value, refuses a value that could break the JSON,
  an unlisted placeholder and a golden from before the switch, and removes the
  manifest when stopped.
- The stage (`deploy/test/stage-build.sh`): each golden's pod is its stormd
  process exactly; stormcert.toml is config.toml less the apiserver, renew
  last, the four APIs reported and never restarted; the 30-kube tasks and the
  kubelet's manifest dir; every program a pod or a stormd process names is in
  its golden.
- Live (phase 6, the master's install): the four pods Running from the
  kubelet, a reboot with a fastetcd database of at least 300 MB that the
  startup probe lets open (#186), every workload ready, and a power cut.

## Open

**An update with no kernel change** (#803, stormupdate#38): stormupdate mounts the
new clone over `/p/<c>`, and PID 1 restarts the task, which it finds by its start
line's `runs-from=`. Stopping removes the manifest and stays 5 s, so the kubelet
reads the directory with the pod gone and starts it again on the new image, even
when the text is identical. Not yet seen on a node.

**Mount propagation for in-place updates** (#803, #814). The release mount
(`/etc/stormcos/release`) is `rshared` in stormupdate's unit, and its readers
(stormcluster, stormoptions, stormcert's and the kubelet's `/pallets`, the
kubelet's `/hostroot`) are `rslave`, so a switch shows through without a
restart. `/etc/stormblock` is read-only in stormupdate. **A propagating bind
must name the real path** (`/p`, never the `/pallets` link): stormpump refuses
the unit at every start otherwise, which left 12.62 with no control plane.
`deploy/test/propagation-sources.py` fails the stage on one; note that the stage
reads unit text and cannot see propagation itself, only a node can. Whether the
three goldens other than the apiserver's still need stormd at all once no
stormpump from before is carried.
