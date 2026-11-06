#!/usr/bin/env python3
"""What the forge server needs from the image (#490, stormcert#78/#81).

    forge-signer-check.py <84-forge-signer.yaml>     its roles
    forge-signer-check.py --config <toml> <tier-0>   its [forge] section
"""
import sys
import tomllib

if sys.argv[1] == "--config":
    f = tomllib.load(open(sys.argv[2], "rb"))["forge"]
    want = {"signer": "forge", "engine-url": "http://127.0.0.1:9090",
            "engine-token-file": sys.argv[3] + "/stormcert-forge.token"}
    assert f == want, f
    sys.exit(0)

import yaml  # after the config path: only the manifest needs it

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
