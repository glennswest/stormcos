#!/usr/bin/env python3
"""flavour-prune.py <deploy/manifests> [<network golden's manifests dir> ...] (#668).

A flavour switch over kept data removes the old flavour by rustkube's prune
(rustkube#236): the applier deletes what it applied in Reconcile mode and no
file names any more. An object with no mode is EnsureExists and stays for ever,
so a workload left behind sits in ImagePullBackOff on the other flavour (its
image is not on the node) and the install's settle never ends. So: every object
applied only in one flavour says Reconcile, as a label or an annotation.

Kept on purpose: CustomResourceDefinitions (56-cilium-lb-crds). Pruning one
deletes every instance, and a stopped CRD runs nothing.
"""
import fnmatch, os, sys, yaml

KEY = "addonmanager.kubernetes.io/mode"
# Mirrors build-goldens.sh: what it links through /pallets/cilium, and flowsdn's.
GATED = ("*-cilium-*.yaml", "75-hubble-relay.yaml")


def check(path):
    bad = n = 0
    for doc in yaml.safe_load_all(open(path)):
        if not doc or doc.get("kind") == "CustomResourceDefinition":
            continue
        n += 1
        m = doc.get("metadata") or {}
        mode = (m.get("labels") or {}).get(KEY) or (m.get("annotations") or {}).get(KEY)
        if mode != "Reconcile":
            print(f"FAIL: {path}: {doc.get('kind')} {m.get('name')}: mode is {mode!r}, not Reconcile: "
                  "a flavour switch never removes it (#668)")
            bad += 1
    return n, bad


root, extra = sys.argv[1], sys.argv[2:]
files = [os.path.join(root, f) for f in sorted(os.listdir(root))
         if any(fnmatch.fnmatch(f, g) for g in GATED)]
for d in [os.path.join(root, "network-flowsdn"), *extra]:
    files += [os.path.join(d, f) for f in sorted(os.listdir(d)) if f.endswith(".yaml")]
if not any(f.endswith("75-hubble-relay.yaml") for f in files):
    sys.exit("FAIL: 75-hubble-relay.yaml not found: is this deploy/manifests?")
total = bad = 0
for f in files:
    n, b = check(f)
    total += n
    bad += b
if bad:
    sys.exit(1)
print(f"flavour-prune: PASS ({total} flavour-only objects in {len(files)} files say Reconcile; CRDs kept)")
