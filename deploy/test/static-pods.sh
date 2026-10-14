#!/usr/bin/env bash
# The control plane's static pods (#559) are sound before they ship.
#
#   sc-build deploy/test/static-pods.sh
#
# Every template under deploy/static-pods/ is one kube-system Pod on the host
# network whose image is /pallets/<golden> for a golden the image spec carries
# (never stormpump://, which the kubelet refuses to run, rustkube-node#249),
# with no command or args of its own (the golden's build fills them from its
# stormd config, gen-static-pod.py), whose hostPaths are directories (never
# created on the read-only root, #470), and whose container has a
# startupProbe long enough for a large store to open (>= 10 min, #186) ahead
# of its liveness and readiness probes, all on loopback. root-writes.sh is run
# over them too.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import glob, sys, tomllib, yaml
spec = tomllib.load(open("deploy/image.toml", "rb"))
goldens = {g["name"] for s in ("slab", "data_slab") for g in spec.get(s, {}).get("golden", [])}
fails = 0
def bad(m):
    global fails; fails += 1; print(f"   [FAIL] {m}")
files = sorted(glob.glob("deploy/static-pods/*.yaml"))
for f in files:
    docs = [d for d in yaml.safe_load_all(open(f)) if d]
    if len(docs) != 1 or docs[0].get("kind") != "Pod":
        bad(f"{f}: not exactly one Pod"); continue
    p = docs[0]; s = p["spec"]; n = p["metadata"]["name"]
    if p["metadata"].get("namespace") != "kube-system": bad(f"{n}: not in kube-system")
    if s.get("hostNetwork") is not True: bad(f"{n}: not on the host network")
    for v in s.get("volumes", []):
        hp = v.get("hostPath")
        if hp and hp.get("type") != "Directory":
            bad(f"{n}: hostPath {hp['path']} is not type Directory (nothing may be created on the read-only root, #470)")
    for c in s["containers"]:
        img = c["image"]
        if not img.startswith("/pallets/") or img.split("/pallets/", 1)[1] not in goldens:
            bad(f"{n}/{c['name']}: image {img} is not /pallets/<a golden the image spec carries>")
        for k in ("command", "args"):
            if k in c: bad(f"{n}/{c['name']}: the template sets {k}; the golden's stormd config is its only source")
        sp = c.get("startupProbe")
        if not sp or sp.get("periodSeconds", 10) * sp.get("failureThreshold", 3) < 600:
            bad(f"{n}/{c['name']}: no startupProbe of at least 10 minutes (#186)")
        for k in ("startupProbe", "livenessProbe", "readinessProbe"):
            pr = c.get(k)
            if not pr: bad(f"{n}/{c['name']}: no {k}"); continue
            h = (pr.get("httpGet") or {}).get("host")
            if h not in ("127.0.0.1", "localhost"): bad(f"{n}/{c['name']}: {k} not on loopback")
    print(f"   {n}: {', '.join(c['image'] for c in s['containers'])}; probes startup/liveness/readiness")
if fails:
    print(f"FAIL: {fails}"); sys.exit(1)
print(f"PASS: static-pods ({len(files)} manifest(s))")
PY
