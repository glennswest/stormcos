#!/usr/bin/env bash
# Every node service has a project, and the shipped Namespaces are exactly them
# (#1020).
#
#   sc-build deploy/test/projects.sh
#
# deploy/node/projects.py applies deploy/node/projects.toml's rule (storm- plus
# the name without a leading storm) to every `spec` build-goldens.sh runs.
# 08-projects.yaml must hold one Namespace per project it gives, no more, each
# Reconcile and storm.io/system; kube-system is never shipped as one; the
# control plane maps to kube-system and stormblock to storm-block.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 -I - << 'PY'
import json, subprocess, sys, yaml
m = json.loads(subprocess.check_output([sys.executable, "-I", "deploy/node/projects.py", "map"]))
import tomllib
extra = tomllib.load(open("deploy/node/projects.toml", "rb")).get("extra", {}).get("namespaces", [])
want = sorted((set(m.values()) | set(extra)) - {"kube-system"})
docs = [d for d in yaml.safe_load_all(open("deploy/manifests/08-projects.yaml")) if d]
got = sorted(d["metadata"]["name"] for d in docs)
bad = []
if any(d["kind"] != "Namespace" for d in docs): bad.append("08-projects.yaml holds something other than Namespaces")
if got != want: bad.append(f"08-projects.yaml {got} != projects.py's {want}: regenerate it")
for d in docs:
    l = d["metadata"].get("labels", {})
    if l.get("addonmanager.kubernetes.io/mode") != "Reconcile" or l.get("storm.io/system") != "true":
        bad.append(f"{d['metadata']['name']}: labels {l}")
for a, ns in {"stormblock": "storm-block", "cadvisor": "storm-cadvisor", "stormconsole": "storm-console",
              "rustkube-apiserver": "kube-system", "fastetcd": "kube-system", "sshd": "storm-control"}.items():
    if m.get(a) != ns: bad.append(f"{a} maps to {m.get(a)!r}, want {ns}")
if bad:
    print("FAIL: projects:\n  " + "\n  ".join(bad), file=sys.stderr); sys.exit(1)
print(f"projects: PASS ({len(m)} node services in {len(want)} projects + kube-system)")
PY
