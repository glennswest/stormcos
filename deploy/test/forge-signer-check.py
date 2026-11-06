#!/usr/bin/env python3
"""What the forge server needs from the image (#490, stormcert#78/#81).

    forge-signer-check.py <84-forge-signer.yaml>     its roles
    forge-signer-check.py --users <89-storm-users.yaml>   (#802) storm-users/admin
"""
import sys

import yaml

if sys.argv[1] == "--users":
    objs = list(yaml.safe_load_all(open(sys.argv[2])))
    binds = [o for o in objs if "Binding" in o["kind"]]
    assert len(binds) == 1 and binds[0]["roleRef"]["name"] == "cluster-admin", binds
    assert binds[0]["subjects"] == [{"kind": "ServiceAccount", "name": "admin", "namespace": "storm-users"}], binds
    assert {o["kind"] for o in objs} == {"Namespace", "ServiceAccount", "ClusterRoleBinding"}, objs
    sys.exit(0)

d = {(o["kind"], o["metadata"]["name"]): o for o in yaml.safe_load_all(open(sys.argv[1]))}
b = d[("ClusterRoleBinding", "stormcos:forge-node-signer")]
assert b["roleRef"]["name"] == "system:storm:forge-node-signer", b
assert b["subjects"][0]["name"] == "stormcert:csr-signer", b
c = d[("ClusterRole", "stormcos:forge-client-signer")]["rules"]
assert c[0]["resourceNames"] == ["storm.io/forge-client"], c
r = d[("Role", "stormcos:forge-bootstrap-tokens")]
assert r["metadata"]["namespace"] == "kube-system" and r["rules"][0]["verbs"] == ["create"], r
t = d[("ClusterRole", "stormcos:forge-trust")]["rules"]
assert t == [{"apiGroups": ["storage.storm.io"], "resources": ["forge"], "verbs": ["get", "update"]}], t
