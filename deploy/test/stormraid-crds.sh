#!/usr/bin/env bash
# The image's stormraid CRDs and roles against a real rustkube (#856, stormraid#71).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormraid-crds.sh
#
# What a schema does not declare is pruned as it is written, so the forge
# bring-up's two requests (a RaidSet's spec.scrubRequest, a RaidBench) and their
# answers (status.lastScrub, a bench's results) must survive this copy. And who
# may make a RaidBench, which overwrites drives: storage-admin, not the node's
# controller, which only reads it and writes its status.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/srcrd.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormraid-crds: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
tok() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }
admin=$(tok) raid=$(tok) sadmin=$(tok) nobody=$(tok)
{ printf '%s,admin,admin,"system:masters"\n' "$admin"
  printf '%s,system:serviceaccount:kube-system:stormraid,stormraid,"system:serviceaccounts"\n' "$raid"
  printf '%s,ops,ops\n' "$sadmin"
  printf '%s,nobody,nobody\n' "$nobody"; } > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32479 \
    --advertise-client-urls http://127.0.0.1:32479 --listen-peer-urls http://127.0.0.1:32480 \
    --listen-metrics-url 127.0.0.1:32481 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32479) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36543 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32479 \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36543
# Status code of a call as <token>; the body in $W/body.
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# The shipped CRDs and ClusterRoles (the ServiceAccount is the token above), and
# storage-admin bound to the person `ops`, as an operator would bind it.
python3 - "$W" deploy/manifests/94-stormraid-crds.yaml deploy/manifests/94-stormraid.yaml deploy/manifests/47-storage-rbac.yaml << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
w, n = sys.argv[1], 0
P = {"CustomResourceDefinition": "/apis/apiextensions.k8s.io/v1/customresourcedefinitions",
     "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
     "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d and d["kind"] in P]
docs.append({"apiVersion": "rbac.authorization.k8s.io/v1", "kind": "ClusterRoleBinding", "metadata": {"name": "test-ops-storage-admin"},
             "roleRef": {"apiGroup": "rbac.authorization.k8s.io", "kind": "ClusterRole", "name": "storage-admin"},
             "subjects": [{"apiGroup": "rbac.authorization.k8s.io", "kind": "User", "name": "ops"}]})
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, P[d["kind"]], file=out)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

G=/apis/storage.storm.io/v1alpha1
set_='{"apiVersion":"storage.storm.io/v1alpha1","kind":"RaidSet","metadata":{"name":"r1"},"spec":{"node":"n1","parity":2,"pi":"type1","drives":[{"path":"/dev/sdb"},{"path":"/dev/sdc"},{"path":"/dev/sdd"},{"path":"/dev/sde"}],"scrubRequest":"2026-11-07","notInTheSchema":"x"}}'
for _ in $(seq 60); do c=$(code "$admin" POST "$G/raidsets" -d "$set_"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "posting a RaidSet: HTTP $c: $(cat "$W/body")"
[ "$(code "$admin" GET "$G/raidsets/r1")" = 200 ] || fail "reading the RaidSet back: $(cat "$W/body")"
python3 -I -c "
import json
s=json.load(open('$W/body'))['spec']
assert s.get('scrubRequest')=='2026-11-07', ('scrubRequest pruned', s)
assert s.get('pi')=='type1', ('pi pruned (#598)', s)
assert 'notInTheSchema' not in s, ('pruning is off, so this test shows nothing', s)
" || fail "the RaidSet did not come back as written: $(cat "$W/body")"
# The node's controller answers through /status, as stormraid does.
python3 -I -c "
import json
o=json.load(open('$W/body')); o['status']={'phase':'Ready','lastScrub':{'request':'2026-11-07','state':'Done','stripesScanned':12,'readErrors':0}}
json.dump(o,open('$W/st.json','w'))"
c=$(code "$raid" PUT "$G/raidsets/r1/status" --data-binary "@$W/st.json"); [ "$c" = 200 ] || fail "the controller writing lastScrub: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/raidsets/r1" > /dev/null
python3 -I -c "
import json
l=json.load(open('$W/body')).get('status',{}).get('lastScrub') or {}
assert l.get('request')=='2026-11-07' and l.get('state')=='Done' and l.get('stripesScanned')==12, ('status.lastScrub pruned', l)
" || fail "status.lastScrub did not come back: $(cat "$W/body")"
echo "   RaidSet: spec.scrubRequest and spec.pi kept, status.lastScrub kept (written by the controller), an undeclared field pruned"
# stormraid v0.27.0's integrity (#1017, stormraid#80) and the write cache
# (stormraid#37): spec.scrubEvery and spec.writeCache kept, the controller's
# status.integrity (totals, per member) and members[].integrity kept, with a
# BitRot condition. A copy without them would prune them.
set2='{"apiVersion":"storage.storm.io/v1alpha1","kind":"RaidSet","metadata":{"name":"r2"},"spec":{"node":"n1","parity":1,"drives":[{"path":"/dev/sdf"},{"path":"/dev/sdg"},{"path":"/dev/sdh"}],"scrubEvery":"7d","writeCache":true}}'
c=$(code "$sadmin" POST "$G/raidsets" -d "$set2"); [ "$c" = 201 ] || fail "posting a RaidSet with scrubEvery/writeCache: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/raidsets/r2" > /dev/null
python3 -I - "$W/body" > "$W/st2.json" << 'ST2' || fail "the RaidSet's spec.scrubEvery or writeCache was pruned: $(cat "$W/body")"
import json, sys
o = json.load(open(sys.argv[1]))
assert o["spec"].get("scrubEvery") == "7d" and o["spec"].get("writeCache") is True, o["spec"]
t = {"blocksRepaired": 3, "readErrors": 1, "piErrors": 0, "unrecoverableRows": 0, "lastRepair": "2026-11-20T00:00:00Z"}
o["status"] = {"phase": "Ready", "integrity": {"scrubEvery": "7d", "scrubbing": False, "scrubPasses": 2, "nextScrub": "2026-11-27T00:00:00Z", "totals": t},
               "members": [{"path": "/dev/sdf", "role": "data", "state": "ok", "integrity": t}],
               "conditions": [{"type": "BitRot", "status": "False", "reason": "Clean", "message": "no mismatch", "lastTransitionTime": "2026-11-20T00:00:00Z"}]}
print(json.dumps(o))
ST2
c=$(code "$raid" PUT "$G/raidsets/r2/status" --data-binary "@$W/st2.json"); [ "$c" = 200 ] || fail "the controller writing integrity: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/raidsets/r2" > /dev/null
python3 -I -c "
import json; s=json.load(open('$W/body')).get('status',{})
i=s.get('integrity') or {}
assert i.get('scrubPasses')==2 and (i.get('totals') or {}).get('blocksRepaired')==3, ('status.integrity pruned', i)
m=(s.get('members') or [{}])[0]
assert (m.get('integrity') or {}).get('readErrors')==1, ('members[].integrity pruned', m)
assert any(c.get('type')=='BitRot' for c in s.get('conditions') or []), ('conditions pruned', s.get('conditions'))
" || fail "status.integrity, members[].integrity or the BitRot condition did not come back: $(cat "$W/body")"
echo "   RaidSet: spec.scrubEvery and writeCache kept; status.integrity, members[].integrity and a BitRot condition kept (#1017)"
# stormraid v0.32.0's node data set (#1488, stormraid#96): spec.role kept,
# with parity 0, which only that role allows. Pruned, stormblock's node-data
# set would be made as an ordinary one and the next boot would not find it.
set3='{"apiVersion":"storage.storm.io/v1alpha1","kind":"RaidSet","metadata":{"name":"r3"},"spec":{"node":"n1","parity":0,"role":"node-data","drives":[{"path":"/dev/sdi"},{"path":"/dev/sdj"}]}}'
c=$(code "$sadmin" POST "$G/raidsets" -d "$set3"); [ "$c" = 201 ] || fail "posting a node-data RaidSet: HTTP $c: $(cat "$W/body")"
c=$(code "$sadmin" GET "$G/raidsets/r3"); [ "$c" = 200 ] || fail "reading the node-data RaidSet back: HTTP $c"
python3 -I -c 'import json,sys; o=json.load(open(sys.argv[1])); assert o["spec"].get("role") == "node-data", o["spec"]' "$W/body" \
    || fail "the RaidSet's spec.role was pruned: $(cat "$W/body") (#1488)"
echo "   RaidSet: spec.role node-data kept, parity 0 (#1488)"

bench='{"apiVersion":"storage.storm.io/v1alpha1","kind":"RaidBench","metadata":{"name":"b1"},"spec":{"node":"n1","parity":2,"destroyData":true,"seconds":30,"drives":[{"path":"/dev/sdb"},{"path":"/dev/sdc"},{"path":"/dev/sdd"},{"path":"/dev/sde"}],"notInTheSchema":"x"}}'
c=$(code "$raid" POST "$G/raidbenches" -d "$bench"); [ "$c" = 403 ] || fail "the controller made a RaidBench: HTTP $c, want 403"
c=$(code "$nobody" POST "$G/raidbenches" -d "$bench"); [ "$c" = 403 ] || fail "an unbound user made a RaidBench: HTTP $c, want 403"
c=$(code "$sadmin" POST "$G/raidbenches" -d "$bench"); [ "$c" = 201 ] || fail "storage-admin cannot make a RaidBench: HTTP $c: $(cat "$W/body")"
[ "$(code "$raid" GET "$G/raidbenches")" = 200 ] || fail "the controller cannot list RaidBenches: $(cat "$W/body")"
[ "$(code "$raid" GET "$G/raidbenches/b1")" = 200 ] || fail "the controller cannot read a RaidBench: $(cat "$W/body")"
python3 -I -c "
import json
o=json.load(open('$W/body'))
assert o['spec'].get('destroyData') is True and o['spec'].get('seconds')==30, o['spec']
assert 'notInTheSchema' not in o['spec'], o['spec']
o['status']={'phase':'Done','results':[{'bench':'seq-write','iops':1.5,'mibS':812.5,'ops':100,'p50Us':900,'p99Us':4000,'secs':30.0}]}
json.dump(o,open('$W/bst.json','w'))" || fail "the RaidBench did not come back as written: $(cat "$W/body")"
c=$(code "$raid" PUT "$G/raidbenches/b1/status" --data-binary "@$W/bst.json"); [ "$c" = 200 ] || fail "the controller writing a bench's results: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/raidbenches/b1" > /dev/null
python3 -I -c "
import json
r=json.load(open('$W/body')).get('status',{}).get('results') or []
assert len(r)==1 and r[0]['bench']=='seq-write' and r[0]['mibS']==812.5, ('results pruned', r)
" || fail "the bench's results did not come back: $(cat "$W/body")"
c=$(code "$raid" DELETE "$G/raidbenches/b1"); [ "$c" = 403 ] || fail "the controller deleted a RaidBench: HTTP $c, want 403"
c=$(code "$sadmin" DELETE "$G/raidbenches/b1"); [ "$c" = 200 ] || fail "storage-admin cannot delete a RaidBench: HTTP $c: $(cat "$W/body")"
echo "   RaidBench: storage-admin makes and deletes it; the controller reads it and writes its results, may not make or delete one; an unbound user may not make one"
# stormraid v0.33.0's bench of a set in service (#1543, stormraid#81): a bench
# naming spec.set, with no drives, keeps set/mode/maxIoPercent/scratchDevice;
# the controller's status.set (the set as measured, each drive's link rate) and
# each result's members[] (share, MiB/s, busy %) come back. Pruned, the bench
# would be taken as a blank-drive bench with no drives and refused.
sbench='{"apiVersion":"storage.storm.io/v1alpha1","kind":"RaidBench","metadata":{"name":"b2"},"spec":{"node":"n1","set":"r1","mode":"write","maxIoPercent":10,"scratchDevice":"/dev/ublkb9","destroyData":true,"seconds":30}}'
c=$(code "$sadmin" POST "$G/raidbenches" -d "$sbench"); [ "$c" = 201 ] || fail "storage-admin cannot make a set bench (no drives): HTTP $c: $(cat "$W/body") (#1543)"
code "$raid" GET "$G/raidbenches/b2" > /dev/null
python3 -I - "$W/body" > "$W/b2st.json" << 'B2' || fail "the set bench did not come back as written: $(cat "$W/body") (#1543)"
import json, sys
o = json.load(open(sys.argv[1])); s = o["spec"]
assert s.get("set") == "r1" and s.get("mode") == "write", ("set/mode pruned", s)
assert s.get("maxIoPercent") == 10 and s.get("scratchDevice") == "/dev/ublkb9", ("maxIoPercent/scratchDevice pruned", s)
assert not s.get("drives"), ("drives should be empty", s)
m = lambda p, sh: {"path": p, "role": "data", "slot": 1, "sharePercent": sh, "readMiBS": 0.0, "writeMiBS": 210.5, "busyPercent": 41.0}
o["status"] = {"phase": "Done",
               "set": {"name": "r1", "parity": 2, "chunkKiB": 64, "pi": "type1", "journal": "none", "mode": "write", "maxIoPercent": 10, "target": "/dev/ublkb9",
                       "drives": [{"path": "/dev/sdb", "role": "data", "slot": 1, "rotational": False, "wwn": "0x5000c500a1b2c3d4", "linkRate": "12.0 Gb/s"}]},
               "results": [{"bench": "seq-write", "iops": 1.5, "mibS": 420.0, "ops": 100, "p50Us": 900, "p99Us": 4000, "secs": 3.0,
                            "members": [m("/dev/sdb", 50.0), m("/dev/sdc", 50.0)]}]}
print(json.dumps(o))
B2
c=$(code "$raid" PUT "$G/raidbenches/b2/status" --data-binary "@$W/b2st.json"); [ "$c" = 200 ] || fail "the controller writing a set bench's status: HTTP $c: $(cat "$W/body") (#1543)"
code "$admin" GET "$G/raidbenches/b2" > /dev/null
python3 -I -c "
import json
st=json.load(open('$W/body')).get('status',{})
s=st.get('set') or {}
assert s.get('name')=='r1' and s.get('chunkKiB')==64 and s.get('target')=='/dev/ublkb9', ('status.set pruned', s)
assert (s.get('drives') or [{}])[0].get('linkRate')=='12.0 Gb/s', ('status.set.drives[].linkRate pruned', s)
mem=((st.get('results') or [{}])[0].get('members')) or []
assert len(mem)==2 and mem[0].get('sharePercent')==50.0 and mem[0].get('busyPercent')==41.0 and mem[0].get('writeMiBS')==210.5, ('results[].members pruned', mem)
" || fail "status.set or results[].members did not come back: $(cat "$W/body") (#1543)"
echo "   RaidBench of a set in service: spec.set/mode/maxIoPercent/scratchDevice kept with no drives; status.set (drives' linkRate) and results[].members kept (#1543)"
echo "stormraid-crds: PASS"
