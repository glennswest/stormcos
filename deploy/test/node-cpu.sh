#!/usr/bin/env bash
# What uses a node's CPU, asked from off the node (#1834).
#
#   NODE=192.168.31.203 deploy/test/node-cpu.sh          # over the last 5 min
#   NODE=… WINDOW=1h TOP=20 deploy/test/node-cpu.sh
#
# Reads only the node's ironprom (:9091). Exit 1 when the node was over 90%
# busy for the last 30 min, or a leftover uses over 0.05 core: a cgroup under
# /stormpump/pods that no pod claims, which is what a deleted pod's surviving
# process looks like (stormpump#351, five of them pegged pvetest1 for days).
# Exit 2 when the node's scraper or its cadvisor does not answer.
set -euo pipefail
: "${NODE:?NODE=<address>}"
exec python3 -I - "$NODE" "${WINDOW:-5m}" "${TOP:-15}" "${PORT:-9091}" << 'PY'
import json, re, sys, urllib.parse, urllib.request
node, win, top, port = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]

def q(expr):
    u = f"http://{node}:{port}/api/v1/query?" + urllib.parse.urlencode({"query": expr})
    try:
        with urllib.request.urlopen(u, timeout=20) as r:
            d = json.load(r)
        return [(x["metric"], float(x["value"][1])) for x in d["data"]["result"]]
    except Exception as e:
        print(f"node-cpu: {node}:{port} does not answer: {e}", file=sys.stderr)
        sys.exit(2)

CPU = 'container_cpu_usage_seconds_total{job="cadvisor"'
cores = q('max(machine_cpu_cores{job="cadvisor"})')
used = q(f'sum(rate({CPU},id="/"}}[{win}]))')
if not cores or not used:
    print(f"node-cpu: {node}: no node CPU from cadvisor in its scraper", file=sys.stderr)
    sys.exit(2)
cores, used = cores[0][1], used[0][1]
long = q(f'sum(rate({CPU},id="/"}}[30m]))')
long = 100 * long[0][1] / cores if long else 0
print(f"== {node}: {used:.2f} of {cores:.0f} cores over {win} ({100 * used / cores:.0f}%); {long:.0f}% over 30m")

rows = [(m, v) for m, v in q(f'sum by (id, name) (rate({CPU},id=~"/.+"}}[{win}]))')]
pods = {m["id"].rsplit("/", 1)[-1]: m for m, _ in q('count by (id, namespace, pod, container) (container_cpu_usage_seconds_total{job="kubelet-cadvisor"})') if m.get("id")}
ids = {m["id"] for m, _ in rows}
leaf = [(m, v) for m, v in rows if not any(i.startswith(m["id"] + "/") for i in ids)]
lost = []
for m, v in sorted(leaf, key=lambda r: -r[1]):
    p = pods.get(m.get("name", ""))
    if p:
        who = "/".join(p[k] for k in ("namespace", "pod", "container") if p.get(k))
    elif m["id"].startswith("/stormpump/pods/") and not m.get("name"):
        who = "LEFTOVER: no pod claims it (stormpump#351)"
        if v > 0.05:
            lost.append(m["id"])
    elif m.get("name"):
        who = m["name"]
    else:
        who = "node service, not named (rustkube-node#407)"
    if top > 0:
        print(f"  {v:7.2f}  {m['id']:<48} {who}")
        top -= 1

# The node services stormd supervises do have names of their own.
print("== by service (stormd)")
for m, v in sorted(q(f'topk(8, rate(stormd_process_cpu_seconds_total[{win}]))'), key=lambda r: -r[1]):
    print(f"  {v:7.2f}  {m.get('process', '?')}")
print("== refused API calls a second (a loop shows here)")
for m, v in sorted(q(f'topk(5, sum by (verb, resource, code) (rate(apiserver_request_total{{code=~"4..",code!="404"}}[{win}])) > 0.2)'), key=lambda r: -r[1]):
    print(f"  {v:7.2f}  {m.get('verb')} {m.get('resource')} {m.get('code')}")
bad = []
if long > 90:
    bad.append(f"over 90% busy for 30 min ({long:.0f}%)")
if lost:
    bad.append(f"{len(lost)} leftover cgroup(s) using CPU: {' '.join(lost)}")
print("== " + ("BUSY: " + "; ".join(bad) if bad else "ok"))
sys.exit(1 if bad else 0)
PY
