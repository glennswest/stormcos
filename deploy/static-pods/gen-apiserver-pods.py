#!/usr/bin/env python3
"""The apiserver golden's static pods, from its own stormd config (#559).

    gen-apiserver-pods.py <stage>     # reads <stage>/etc/stormd/config.toml

Writes, inside the golden:
  usr/libexec/stormcos/stormcert-mint   every stormcert one-shot, in the order
                                        stormd runs them (each dependency
                                        before what needs it), failures noted
                                        and passed over as on_failure = ignore
  etc/kubernetes/static/stormcert.yaml      init: the mint; containers: the
                                            server, renew, cilium-secrets
  etc/kubernetes/static/kube-apiserver.yaml init: wait for its tier-0 files;
                                            container: the apiserver

Generated from the config the golden ships, so the static pods carry exactly
the processes, flags and order the stormd units do: nothing is copied by
hand. ${NODE_IP} and ${NODE_NAME} come from the downward API. Not installed
in the kubelet's manifest dir until the switch release (#559 phase 5).
"""
import json, os, re, sys, tomllib

stage = sys.argv[1]
cfg = tomllib.load(open(os.path.join(stage, "etc/stormd/config.toml"), "rb"))
procs = cfg["process"]
by = {p["name"]: p for p in procs}

def k8s_args(args):  # stormd's ${VAR} -> Kubernetes' $(VAR)
    return [re.sub(r"\$\{([A-Z_]+)\}", r"$(\1)", a) for a in args]

def sh_word(a):  # one double-quoted shell word, ${NODE_IP}/${NODE_NAME} still expanded
    a = a.replace("\\", "\\\\").replace('"', '\\"').replace("`", "\\`").replace("$", "\\$")
    a = a.replace("\\${NODE_IP}", "${NODE_IP}").replace("\\${NODE_NAME}", "${NODE_NAME}")
    return f'"{a}"'

ONE_SHOT = lambda p: p.get("on_exit") == "stop"
mints = [p for p in procs if ONE_SHOT(p) and not p["name"].startswith("cilium-secret-")]
secrets = [p for p in procs if ONE_SHOT(p) and p["name"].startswith("cilium-secret-")]
pos = {p["name"]: i for i, p in enumerate(mints)}
for p in mints:
    for d in p.get("depends_on", []):
        assert d in pos and pos[d] < pos[p["name"]], f"{p['name']} needs {d} first"

lines = ["#!/bin/sh",
         "# Generated from the apiserver golden's stormd config (#559): every stormcert",
         "# one-shot, in stormd's order. A failure is said and passed over, as",
         "# on_failure = ignore did; stormcert-init and stormcert-sa must succeed.",
         'run() { n=$1; shift; "$@" || { echo "stormcert-mint: $n failed (exit $?)"; '
         'case "$n" in stormcert-init|stormcert-sa) exit 1 ;; esac; }; }']
for p in mints:
    lines.append("run " + p["name"] + " " + " ".join(sh_word(w) for w in [p["command"]] + p.get("args", [])))
lines.append('echo "stormcert-mint: done"')
mint = os.path.join(stage, "usr/libexec/stormcos/stormcert-mint")
os.makedirs(os.path.dirname(mint), exist_ok=True)
open(mint, "w").write("\n".join(lines) + "\n")
os.chmod(mint, 0o755)

env = [{"name": "NODE_IP", "valueFrom": {"fieldRef": {"fieldPath": "status.hostIP"}}},
       {"name": "NODE_NAME", "valueFrom": {"fieldRef": {"fieldPath": "spec.nodeName"}}}]
tier0 = {"name": "stormcert", "hostPath": {"path": "/data/stormcert", "type": "Directory"}}
pallets = {"name": "pallets", "hostPath": {"path": "/pallets", "type": "Directory"}}
state = {"name": "state", "hostPath": {"path": "/state", "type": "Directory"}}
def mounts(rw=False, extra=()):
    m = [{"name": "stormcert", "mountPath": "/data/stormcert", "readOnly": not rw}]
    return m + list(extra)
def probe(port, path, startup=False):
    p = {"httpGet": {"host": "127.0.0.1", "port": port, "path": path, "scheme": "HTTPS"},
         "periodSeconds": 10, "failureThreshold": 60 if startup else 3}
    return p
def container(name, p, **kw):
    c = {"name": name, "image": "stormpump://rustkube-apiserver", "command": [p["command"]],
         "args": k8s_args(p.get("args", [])), "env": env}
    c.update(kw)
    return c
def pod(name, spec):
    return {"apiVersion": "v1", "kind": "Pod",
            "metadata": {"name": name, "namespace": "kube-system",
                         "labels": {"component": name, "tier": "control-plane"}},
            "spec": {"hostNetwork": True, "priorityClassName": "system-node-critical", **spec}}

server = by["stormcert"]
renew = by["stormcert-renew"]
# NB (#875): this golden has no /bin/sh; these scripts need one added before
# the static pods ship (#559).
sec_script = "[ -d /pallets/cilium/usr ] || exec sleep infinity; " + " ; ".join(
    "until " + " ".join(sh_word(w) for w in [p["command"]] + p.get("args", [])) + "; do sleep 5; done"
    for p in secrets) + " ; exec sleep infinity"
stormcert = pod("stormcert", {
    "initContainers": [{"name": "mint", "image": "stormpump://rustkube-apiserver",
                        "command": ["/bin/sh", "/usr/libexec/stormcos/stormcert-mint"], "env": env,
                        "volumeMounts": mounts(rw=True, extra=[{"name": "pallets", "mountPath": "/pallets", "readOnly": True}])}],
    "containers": [
        container("stormcert", server, volumeMounts=mounts(rw=True),
                  startupProbe=probe(9098, "/readyz", True), livenessProbe=probe(9098, "/readyz"),
                  readinessProbe=probe(9098, "/readyz")),
        container("renew", renew, volumeMounts=mounts(rw=True)),
        {"name": "cilium-secrets", "image": "stormpump://rustkube-apiserver",
         "command": ["/bin/sh", "-c", sec_script], "env": env,
         "volumeMounts": mounts(extra=[{"name": "pallets", "mountPath": "/pallets", "readOnly": True}])},
    ],
    "volumes": [tier0, pallets],
})

api = by["apiserver"]
need = sorted({a for a in api.get("args", []) if a.startswith("/data/stormcert/")})
wait = "for f in " + " ".join(need) + '; do until [ -s "$f" ]; do sleep 1; done; done'
apiserver = pod("kube-apiserver", {
    "initContainers": [{"name": "wait-tier0", "image": "stormpump://rustkube-apiserver",
                        "command": ["/bin/sh", "-c", wait], "volumeMounts": mounts()}],
    "containers": [container("kube-apiserver", api,
                             volumeMounts=mounts(extra=[{"name": "pallets", "mountPath": "/pallets", "readOnly": True},
                                                        {"name": "state", "mountPath": "/state", "readOnly": True}]),
                             startupProbe=probe(6443, "/healthz", True), livenessProbe=probe(6443, "/healthz"),
                             readinessProbe=probe(6443, "/healthz"))],
    "volumes": [tier0, pallets, state],
})

out = os.path.join(stage, "etc/kubernetes/static")
os.makedirs(out, exist_ok=True)
for name, doc in (("stormcert", stormcert), ("kube-apiserver", apiserver)):
    # JSON is YAML; the kubelet reads either.
    open(os.path.join(out, f"{name}.yaml"), "w").write(json.dumps(doc, indent=2) + "\n")
print(f"   static pods: stormcert ({len(mints)} one-shots in its init, {len(secrets)} Secret writers), "
      f"kube-apiserver (waits for {len(need)} tier-0 files)")
