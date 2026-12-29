#!/usr/bin/env python3
"""Nothing of a node service is left in kube-system (#1452, #1240, docs/PROJECTS.md).

    python3 -I deploy/test/kube-system-identities.py

Every ServiceAccount the manifests make in kube-system, every `sa-token` mint
of deploy/stormcert/config.toml that names kube-system, and every binding subject in
kube-system must be one of:

  - the control plane's and the network's own (CONTROL), which stay;
  - a hand-over twin (HANDOVER): a kube-system identity stormcluster still
    issues to joining workers, because its [service_tokens] `accounts` and
    `engine_account` (the registry's config, the master's) still name bare
    names, which mean kube-system (stormcluster#120). Each must have its twin in
    its project. They go once that setting names the projects;
  - a name another component's own manifest binds (FOREIGN), with its issue.

Anything else of a node service in kube-system fails, with where it is.
"""
import glob, os, re, sys
import yaml

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
CONTROL = {
    "cilium", "cilium-operator", "cilium-certs",   # the network (Cilium flavour)
    "coredns", "snapshot-controller",              # the control plane's add-ons
    "vm-migration",                                # the kubelet's credential; the kubelet stays (#682)
}
HANDOVER = {   # name -> its project, where the twin must be
    "stormblock": "storm-block", "stormcluster": "storm-cluster", "stormdrive": "storm-drive",
    "stormstorage": "storm-storage", "vmimages": "storm-vmimages",
}
FOREIGN = {    # name -> why it is not stormcos's to move
    "stormgit-certs": "stormgit's deploy/stormgit.yaml binds kube-system/stormgit-certs (stormgit#92)",
}
ALLOWED = CONTROL | set(HANDOVER) | set(FOREIGN)

bad, sas = [], {}
for f in sorted(glob.glob(os.path.join(ROOT, "deploy/manifests/*.yaml"))):
    name = os.path.basename(f)
    for d in yaml.safe_load_all(open(f)):
        if not d:
            continue
        m = d.get("metadata") or {}
        if d.get("kind") == "ServiceAccount":
            sas.setdefault(m["name"], set()).add(m.get("namespace"))
            if m.get("namespace") == "kube-system" and m["name"] not in ALLOWED:
                bad.append(f"{name}: ServiceAccount kube-system/{m['name']}")
        for s in d.get("subjects") or []:
            if s.get("kind") == "ServiceAccount" and s.get("namespace") == "kube-system" and s["name"] not in ALLOWED:
                bad.append(f"{name}: {d['kind']} {m.get('name')} names kube-system/{s['name']}")

# The mints are deploy/stormcert/config.toml's since #1665.
goldens = "".join(open(os.path.join(ROOT, f)).read() for f in ("deploy/build-goldens.sh", "deploy/stormcert/config.toml"))
if '"--serviceaccount", "' not in goldens:
    sys.exit("FAIL: kube-system-identities: no sa-token mint found: the certificate plane's config moved again")
for sa in sorted(set(re.findall(r'"--serviceaccount", "kube-system/([\w-]+)"', goldens))):
    if sa not in ALLOWED:
        bad.append(f"deploy/stormcert/config.toml: a token minted for kube-system/{sa}")

for sa, project in HANDOVER.items():
    if project not in sas.get(sa, set()):
        bad.append(f"hand-over twin {sa}: no {project}/{sa}, the identity the setting will name")

if bad:
    print("FAIL: kube-system-identities: a node service's identity is still in kube-system (#1452):")
    for b in bad:
        print("  " + b)
    sys.exit(1)
left = sorted(n for n, ns in sas.items() if "kube-system" in ns and n in HANDOVER)
print(f"   kube-system holds the control plane's and network's ({len(CONTROL)}), "
      f"{len(left)} hand-over twins until stormcluster's [service_tokens] name projects ({', '.join(left)}), "
      f"and {', '.join(FOREIGN)} ({len(FOREIGN)}, another component's manifest)")
print("kube-system-identities: PASS")
