#!/usr/bin/env bash
# Every cluster-system workload stormcos ships tolerates the storage taint (#316).
#
# stormcluster taints a storage member's Node node-role.kubernetes.io/storage:
# NoSchedule (stormcluster#25). In a pure storage cluster every node has it, so
# a Deployment or DaemonSet in the release that does not tolerate it has
# nowhere to run. A toleration with `operator: Exists` and no key covers it.
#
# Known exceptions are listed with the issue that fixes them, and the test says
# so; anything else that does not tolerate the taint fails.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import glob, sys, yaml
KNOWN = {  # file -> the issue that fixes it (generated elsewhere)
    "deploy/manifests/70-cilium-operator.yaml": "stormcos-cilium#21",
    "deploy/manifests/75-hubble-relay.yaml": "stormcos-cilium#21",
}
KEY = "node-role.kubernetes.io/storage"
def tolerates(tols):
    for t in tols or []:
        if t.get("operator") == "Exists" and not t.get("key") and t.get("effect") in (None, "NoSchedule"):
            return True
        if t.get("key") == KEY and t.get("effect") in (None, "NoSchedule"):
            return True
    return False
bad, known, ok = [], [], 0
for f in sorted(glob.glob("deploy/manifests/*.yaml") + glob.glob("deploy/manifests/*/*.yaml")):
    for d in yaml.safe_load_all(open(f)):
        if not d or d.get("kind") not in ("Deployment", "DaemonSet", "StatefulSet"):
            continue
        name = f"{f}: {d['kind']} {d['metadata']['name']}"
        if tolerates(d["spec"]["template"]["spec"].get("tolerations")):
            ok += 1
        elif f in KNOWN:
            known.append(f"{name} (known, {KNOWN[f]})")
        else:
            bad.append(name)
for k in known:
    print(f"   {k}")
if bad:
    print("FAIL: does not tolerate the storage taint (#316):\n  " + "\n  ".join(bad))
    sys.exit(1)
print(f"PASS: storage-tolerations ({ok} workloads tolerate it, {len(known)} known exceptions)")
PY
