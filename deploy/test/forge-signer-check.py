#!/usr/bin/env python3
"""What the forge server needs from the image (#490, stormcert#78/#81).

    forge-signer-check.py <84-forge-signer.yaml>     its roles
    forge-signer-check.py --users <89-storm-users.yaml>   (#802) storm-users/admin
    forge-signer-check.py --config <toml> <tier-0>   its [forge] section
"""
import sys
import tomllib

import yaml

if sys.argv[1] == "--config":
    f = tomllib.load(open(sys.argv[2], "rb"))["forge"]
    t = sys.argv[3]
    want = {"signer": "forge", "engine-url": "https://127.0.0.1:9090", "engine-ca-file": t + "/ca.crt",
            "engine-token-file": t + "/stormcert-forge.token", "apiserver-ca-file": t + "/ca.crt"}
    assert f == want, f
    sys.exit(0)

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
assert t == [{"apiGroups": ["storage.storm.io"], "resources": ["forge"], "verbs": ["get", "settrust"]}], t
