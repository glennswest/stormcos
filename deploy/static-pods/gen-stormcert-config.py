#!/usr/bin/env python3
"""The apiserver golden's stormcert-only stormd config (#559).

    gen-stormcert-config.py <stage>

Writes <stage>/etc/stormd/stormcert.toml: the golden's config.toml without the
`apiserver` process, which runs as a kubelet static pod instead. What stays
is every stormcert one-shot (tier-0 and every pair and token), the stormcert
server, the Cilium Secret writers and the renew loop: the kubelet waits for
its own credentials before it runs any pod (rustkube-node, 60 s, then exits),
so the mints cannot be a pod the kubelet starts.

config.toml itself is left whole, so a stormpump from before the switch (its
unit runs `/stormd`, the apiserver included) still boots this golden.

The control plane's APIs are reported here, never acted on: the kubelet's
probes judge them now, and stormd only reports (#559, #458).
"""
import os, re, sys, tomllib

stage = sys.argv[1]
src = os.path.join(stage, "etc/stormd/config.toml")
text = open(src).read()

# Blocks at each [[process]] header; [[process.api]] belongs to the one above.
lines = text.splitlines(keepends=True)
starts = [i for i, l in enumerate(lines) if l.strip() == "[[process]]"]
head, blocks = lines[:starts[0]], [lines[a:b] for a, b in zip(starts, starts[1:] + [len(lines)])]

def pname(block):
    for l in block:
        m = re.match(r'name = "([^"]+)"', l)
        if m:
            return m.group(1)
    sys.exit("gen-stormcert-config: a [[process]] with no name")

kept = [b for b in blocks if pname(b) != "apiserver"]
if len(kept) != len(blocks) - 1:
    sys.exit("gen-stormcert-config: no single apiserver process in the config")

REPORT = '''
# The control plane's APIs, reported and never acted on (#559): they run as
# kubelet static pods, whose probes restart them. stormd only reports, so
# PID 1's node summary still shows them (#458). No restart_after_stalled_secs.
[[process.api]]
name = "fastetcd-readyz"
# The plain metrics port (fastetcd#133), as the kubelet's probe: a client
# pair named here must exist when stormd starts, or the probe is never set up
# (12.29: "API probe cannot be set up", the pair is minted after, #582).
url = "http://127.0.0.1:2381/readyz"
p99_ms = 50
timeout_secs = 5

[[process.api]]
name = "apiserver-namespace-default"
url = "https://127.0.0.1:6443/api/v1/namespaces/default"
p99_ms = 200
timeout_secs = 10
token_file = "/data/stormcert/node-admin.token"

[[process.api]]
name = "controller-manager-healthz"
url = "https://127.0.0.1:10257/healthz"
p99_ms = 100
timeout_secs = 5

[[process.api]]
name = "scheduler-healthz"
url = "https://127.0.0.1:10259/healthz"
p99_ms = 100
timeout_secs = 5
'''
out = []
for b in kept:
    out += b
    if pname(b) == "stormcert":
        # Its own [[process.api]] tables follow its header, so these attach to
        # the stormcert server too.
        out.append(REPORT)

head = "".join(head)
head = head.replace('name = "rustkube-apiserver"', 'name = "stormcert"', 1)
head = head.replace("health.d/rustkube-apiserver.json", "health.d/stormcert.json", 1)
new = head + "".join(out)
cfg = tomllib.loads(new)
names = [p["name"] for p in cfg["process"]]
assert "apiserver" not in names and len(names) == len(set(names)), names
for p in cfg["process"]:
    for d in p.get("depends_on", []):
        assert d in names, f"{p['name']} depends on {d}, which is not in stormcert.toml"
assert cfg["general"]["name"] == "stormcert", cfg["general"]
tail = names[names.index("stormcert-renew") + 1:]
# Writers to the apiserver that mint nothing may follow it: the Cilium Secret
# writers, their gate, and the APIServices' caBundle injector (#1637).
assert all(n in ("apiserver-listening", "apiservice-cabundle", "stormgit-secret") or n.startswith("cilium-secret-") for n in tail), \
    f"only the Cilium writers, the caBundle injector and their gate may follow stormcert-renew (#119, #582, #1637): {tail}"
open(os.path.join(stage, "etc/stormd/stormcert.toml"), "w").write(new)
print(f"   stormcert.toml: {len(names)} processes (no apiserver), 4 control-plane APIs reported")
