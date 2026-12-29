#!/usr/bin/env python3
"""A Deployment that elects a leader has one replica (#1687).

    python3 -I deploy/test/leader-replicas.py [<manifests.d>]

A pod's hostname is its node's (rustkube-node#320), and client-go programs take
it as their leader identity, so two replicas on one node both lead and end each
other. Remove this test with the `replicas: 1` once #320 is in a release.
The snapshot-controller's lease times must also outlast a slow write, in the
order client-go demands: duration > deadline > 1.2 x retry.
"""
import glob, os, re, sys
import yaml

d = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), "../manifests")
seen, bad = {}, []
for f in sorted(glob.glob(os.path.join(d, "*.yaml"))):
    if not os.path.exists(f):   # a pod network's link into another image
        continue
    for o in yaml.safe_load_all(open(f)):
        if not o or o.get("kind") != "Deployment":
            continue
        args = [a for c in o["spec"]["template"]["spec"]["containers"] for a in (c.get("command") or []) + (c.get("args") or [])]
        if not any(re.match(r"--(leader-election|leader-elect|enable-leader-election)(=true)?$", a) for a in args):
            continue
        name = o["metadata"]["name"]
        seen[name] = args
        if o["spec"].get("replicas", 1) != 1:
            bad.append(f"{os.path.basename(f)}: {name} elects a leader with {o['spec']['replicas']} replicas")
if "snapshot-controller" not in seen:
    bad.append("no snapshot-controller with leader election found")
else:
    t = {k: int(v) for a in seen["snapshot-controller"] for k, v in re.findall(r"--leader-election-(lease-duration|renew-deadline|retry-period)=(\d+)s$", a)}
    if len(t) != 3 or not t["lease-duration"] > t["renew-deadline"] > 1.2 * t["retry-period"] or t["renew-deadline"] < 60:
        bad.append(f"snapshot-controller's lease times: {t}")
if bad:
    sys.exit("FAIL: leader-replicas: " + "; ".join(bad))
print(f"PASS: leader-replicas ({', '.join(sorted(seen))}: one replica each)")
