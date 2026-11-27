#!/usr/bin/env python3
"""A golden's static pod, from its own stormd config (#559).

    gen-static-pod.py <stage> <process> <template.yaml> [<out dir>]

Reads <stage>/etc/stormd/config.toml, takes the [[process]] named <process>,
and writes, inside the golden (or into <out dir>: the stormpump root, from a
member golden mounted read-only in $STAGE_IN, #1659):

  etc/kubernetes/static/<pod>.json   the template with its container's
                                     command and args set to the process's,
                                     ${VAR} turned into $(VAR)
  etc/kubernetes/static/<pod>.env    VAR=default for each env_default key
                                     (#282): the manifest carries @@VAR@@,
                                     which the placer (deploy/node/
                                     static-pod.sh) fills from env.d or the
                                     default

The template (deploy/static-pods/<pod>.yaml) holds what the config does not:
the image (/pallets/<golden>), probes, volumes, extra env. So the program and
its flags are exactly the stormd unit's, copied by nothing. ${NODE_IP} and
${NODE_NAME} come from the downward API.
"""
import json, os, re, sys, tomllib

try:
    import yaml
except ImportError:
    sys.exit("gen-static-pod: python3-yaml is needed to read the template")

stage, pname, template = sys.argv[1:4]
out = sys.argv[4] if len(sys.argv) > 4 else os.path.join(stage, "etc/kubernetes/static")
cfg = tomllib.load(open(os.path.join(stage, "etc/stormd/config.toml"), "rb"))
procs = [p for p in cfg.get("process", []) if p["name"] == pname]
if len(procs) != 1:
    sys.exit(f"gen-static-pod: {len(procs)} [[process]] named {pname!r} in the config")
proc = procs[0]
pod = yaml.safe_load(open(template))
name = pod["metadata"]["name"]
c = pod["spec"]["containers"][0]

img = c.get("image", "")
if not re.fullmatch(r"/pallets/[a-z0-9][a-z0-9-]*", img):
    # rustkube-node never runs a stormpump:// image (#249, 01b4c1c); a pallet
    # path is a clone of the golden per container (container_roots.rs).
    sys.exit(f"gen-static-pod: {name}: image {img!r} is not /pallets/<golden>")
binary = proc["command"]
if not os.path.isfile(os.path.join(stage, binary.lstrip("/"))):
    sys.exit(f"gen-static-pod: {name}: {binary} is not in the golden")

defaults = dict(proc.get("env_default", {}))
downward = {"NODE_IP": "status.hostIP", "NODE_NAME": "spec.nodeName"}

def k8s(a):  # stormd's ${VAR} -> Kubernetes' $(VAR)
    for v in re.findall(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", a):
        if v not in downward and v not in defaults:
            sys.exit(f"gen-static-pod: {name}: ${{{v}}} is neither the downward API nor an env_default")
    return re.sub(r"\$\{([A-Za-z_][A-Za-z0-9_]*)\}", r"$(\1)", a)

c["command"] = [binary]
c["args"] = [k8s(a) for a in proc.get("args", [])]
env = c.setdefault("env", [])
have = {e["name"] for e in env}
used = " ".join(c["args"])
for var, field in downward.items():
    if f"$({var})" in used and var not in have:
        env.insert(0, {"name": var, "valueFrom": {"fieldRef": {"fieldPath": field}}})
for var, val in proc.get("env", {}).items():
    if var not in have:
        env.append({"name": var, "value": str(val)})
for var in defaults:
    if var in have:
        sys.exit(f"gen-static-pod: {name}: the template sets {var}, an env_default of the config")
    env.append({"name": var, "value": f"@@{var}@@"})

os.makedirs(out, exist_ok=True)
# JSON is YAML; the kubelet reads either.
open(os.path.join(out, f"{name}.json"), "w").write(json.dumps(pod, indent=2) + "\n")
open(os.path.join(out, f"{name}.env"), "w").write("".join(f"{k}={v}\n" for k, v in defaults.items()))
print(f"   static pod {name}: {binary}, {len(c['args'])} args from [[process]] {pname}"
      + (f", env.d may set {' '.join(defaults)}" if defaults else ""))
