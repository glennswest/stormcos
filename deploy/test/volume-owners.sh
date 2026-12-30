#!/usr/bin/env bash
# Every service's volumes name it as their owner (#1455, stormblock#670).
#
#   sc-build deploy/test/volume-owners.sh
#
# check-image-spec.py rule 9 passes the real spec and refuses a missing, wrong
# or needless owner; compose-release.py hands an owner to the engine as it is;
# add-component.py writes the one the rule wants.
set -euo pipefail
cd "$(dirname "$0")/../.."
python3 - << 'PY'
import importlib.util, json, re, subprocess, sys, tomllib
def load(name, path):
    s = importlib.util.spec_from_file_location(name, path); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); return m
chk, add = load("chk", "deploy/check-image-spec.py"), load("add", "scripts/add-component.py")
text = open("deploy/image.toml").read()
r = subprocess.run([sys.executable, "deploy/check-image-spec.py", "deploy/image.toml"], capture_output=True, text=True)
assert r.returncode == 0, r.stdout + r.stderr
proj, spec = chk.service_projects(), tomllib.loads(text)
gs = {g["name"]: g for w in ("slab", "data_slab") for g in spec[w]["golden"]}
owned = {n: g["owner"] for n, g in gs.items() if "owner" in g}
for n, ns, svc in (("cadvisor-logs", "storm-cadvisor", "cadvisor"), ("fastetcd-data", "kube-system", "fastetcd"),
                   ("stormcert-escrow", "storm-cert", "stormcert"), ("kubelet-data", "kube-system", "rustkube-node")):
    assert owned[n] == {"kind": "Service", "namespace": ns, "name": svc}, (n, owned.get(n))
for n in ("fedora", "modules", "cni-bin", "pod-logs", "stormcos-state", "pvc-ext4j-64m", "coredns", "stormpump"):
    assert n in gs and n not in owned, n
print(f"   [ok] {len(owned)} of {len(gs)} volumes owned by {len({o['name'] for o in owned.values()})} services; the shared ones by none")
good = {"kind": "Service", "namespace": "storm-lb", "name": "stormlb"}
assert chk.owner_problem("stormlb-data", good, proj) is None
for what, n, o in (("none", "stormlb-data", None), ("another project", "stormlb-data", {**good, "namespace": "kube-system"}),
                   ("another service", "stormlb-data", {**good, "name": "stormvm"}), ("another kind", "stormlb-data", {**good, "kind": "Pod"}),
                   ("an extra field", "stormlb-data", {**good, "uid": "x"}), ("one on a shared volume", "pod-logs", good)):
    assert chk.owner_problem(n, o, proj), what
    print(f"   [ok] refused: {what}")
line = add.owner_line("stormlb")
assert tomllib.loads(line)["owner"] == good, line
print("   [ok] add-component.py writes the owner the rule wants")
src = open("deploy/compose-release.py").read()
assert re.search(r'for k in \("golden_name", "clone", "size", "owner"\):', src), "compose-release.py drops the owner"
print("   [ok] compose-release.py passes it to the engine")
PY
echo "PASS: volume-owners"
