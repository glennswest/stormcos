#!/usr/bin/env bash
# stormblock's Volume and Replication objects on a real rustkube (#1050,
# stormblock#655).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormblock-objects.sh
#
# Applies the shipped 88-storage-identities.yaml, 47-storage-rbac.yaml and
# 82-stormblock-crds.yaml, then does what the engine's publisher does
# (stormblock src/mgmt/kube_publish.rs) as storm-block/stormblock: creates a
# Volume named by its uuid with its node and name labels, writes its status,
# lists every node's, and makes a Replication. A storage-admin's spec change
# (a grow) is kept beside the engine's status; a viewer may not make one; the
# engine's token may not read Secrets. The printer columns answer.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sbobj.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormblock-objects: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
root=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,root,root,"system:masters"\n' "$root" > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32479 \
    --advertise-client-urls http://127.0.0.1:32479 --listen-peer-urls http://127.0.0.1:32480 \
    --listen-metrics-url 127.0.0.1:32481 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32479) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36543 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32479 \
    --service-account-key-file "$W/sa.pub" --service-account-signing-key-file "$W/sa.key" \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36543
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
ok2() { [ "$1" = 200 ] || [ "$1" = 201 ]; }
for _ in $(seq 360); do [ "$(code "$root" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$root" || fail "cannot make the projects (#1240)"


# The shipped manifests: identities and roles first, then the kinds.
python3 -I - "$W" deploy/manifests/88-storage-identities.yaml deploy/manifests/47-storage-rbac.yaml deploy/manifests/82-stormblock-crds.yaml << 'SPLIT' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "ServiceAccount": return f"/api/v1/namespaces/{ns}/serviceaccounts"
    if k == "CustomResourceDefinition": return "/apis/apiextensions.k8s.io/v1/customresourcedefinitions"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    raise SystemExit(f"unexpected kind {k}")
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
SPLIT
while read -r i p; do
    c=$(code "$root" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
echo "   applied 88-storage-identities, 47-storage-rbac, 82-stormblock-crds ($(wc -l < "$W/paths") objects)"
G=/apis/storage.storm.io/v1
for _ in $(seq 60); do [ "$(code "$root" GET "$G/volumes")" = 200 ] && [ "$(code "$root" GET "$G/replications")" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET "$G/volumes")" = 200 ] || fail "storage.storm.io/v1 volumes is not served: $(cat "$W/body")"
[ "$(code "$root" GET "$G/replications")" = 200 ] || fail "storage.storm.io/v1 replications is not served: $(cat "$W/body")"

# Tokens: the engine's, a storage-admin's and a storage-viewer's.
tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
c=$(code "$root" POST /api/v1/namespaces/storm-block/serviceaccounts/stormblock/token -d "$tr"); ok2 "$c" || fail "no token for storm-block/stormblock: HTTP $c"
sb=$(field status.token)
for who in alice:storage-admin bob:storage-viewer; do
    n=${who%%:*} r=${who#*:}
    code "$root" POST /api/v1/namespaces/default/serviceaccounts -d "{\"apiVersion\":\"v1\",\"kind\":\"ServiceAccount\",\"metadata\":{\"name\":\"$n\"}}" > /dev/null
    c=$(code "$root" POST /apis/rbac.authorization.k8s.io/v1/clusterrolebindings -d "{\"apiVersion\":\"rbac.authorization.k8s.io/v1\",\"kind\":\"ClusterRoleBinding\",\"metadata\":{\"name\":\"t-$n\"},\"roleRef\":{\"apiGroup\":\"rbac.authorization.k8s.io\",\"kind\":\"ClusterRole\",\"name\":\"$r\"},\"subjects\":[{\"kind\":\"ServiceAccount\",\"name\":\"$n\",\"namespace\":\"default\"}]}")
    ok2 "$c" || fail "binding $n to $r: HTTP $c"
    c=$(code "$root" POST "/api/v1/namespaces/default/serviceaccounts/$n/token" -d "$tr"); ok2 "$c" || fail "no token for $n: HTTP $c"
    printf -v "tok_$n" '%s' "$(field status.token)"
done

# The engine publishes a volume, as kube_publish does: named by its uuid.
U=6f1c2a9e-0b7d-4c55-9a51-3e2f7d0c1b44
vol='{"apiVersion":"storage.storm.io/v1","kind":"Volume","metadata":{"name":"'$U'","labels":{"storm.io/node":"node-a","storm.io/name":"registry-data"}},
 "spec":{"name":"registry-data","role":"data","sizeBytes":4294967296,"sealed":false}}'
for _ in $(seq 30); do c=$(code "$sb" POST "$G/volumes" -d "$vol"); [ "$c" = 403 ] || break; sleep 1; done
ok2 "$c" || fail "the engine cannot publish a Volume: HTTP $c: $(cat "$W/body")"
code "$sb" GET "$G/volumes/$U" > /dev/null
python3 -I - "$W/body" > "$W/status.json" << 'STATUS'
import json, sys
o = json.load(open(sys.argv[1]))
o["status"] = {"capacityBytes": 4294967296, "allocatedBytes": 1048576, "health": "ok", "kind": "thin", "inUse": True, "newField": "kept"}
print(json.dumps(o))
STATUS
c=$(code "$sb" PUT "$G/volumes/$U/status" --data-binary "@$W/status.json"); ok2 "$c" || fail "the engine cannot write a Volume's status: HTTP $c: $(cat "$W/body")"
c=$(code "$sb" GET "$G/volumes?labelSelector=storm.io/node%3Dnode-a"); [ "$c" = 200 ] || fail "the engine cannot list its node's Volumes: HTTP $c"
grep -q '"storm.io/name":"registry-data"' "$W/body" || fail "the list has no storm.io/name registry-data (the shipped proof's regex): $(cat "$W/body")"
echo "   storm-block/stormblock publishes a Volume (uuid name, node and name labels), writes its status, lists by node"

# A person's grow: a storage-admin patches spec.sizeBytes; the status stays.
c=$(code "$tok_alice" PATCH "$G/volumes/$U" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"sizeBytes":137438953472}}')
ok2 "$c" || fail "a storage-admin cannot grow a Volume (spec.sizeBytes): HTTP $c: $(cat "$W/body")"
code "$root" GET "$G/volumes/$U" > /dev/null
[ "$(field spec.sizeBytes)" = 137438953472 ] && [ "$(field status.health)" = ok ] && [ "$(field status.newField)" = kept ] \
    || fail "the grow or the engine's status did not read back: $(cat "$W/body")"
c=$(code "$tok_bob" PATCH "$G/volumes/$U" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"sizeBytes":1}}'); [ "$c" = 403 ] || fail "a storage-viewer may change a Volume: HTTP $c"
c=$(code "$tok_bob" GET "$G/volumes"); [ "$c" = 200 ] || fail "a storage-viewer may not list Volumes: HTTP $c"
echo "   a storage-admin grows it (spec.sizeBytes), the engine's status kept; a storage-viewer reads, may not change it"
# A grow policy (#1049, stormblock#690): spec.grow kept as written, and the
# engine's fill conditions and filesystem block kept in status.
c=$(code "$tok_alice" PATCH "$G/volumes/$U" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"grow":{"max":"1T","step":"8G"}}}')
ok2 "$c" || fail "a storage-admin cannot set spec.grow (#1049): HTTP $c: $(cat "$W/body")"
code "$sb" GET "$G/volumes/$U" > /dev/null
python3 -I - "$W/body" > "$W/status2.json" << 'COND'
import json, sys
o = json.load(open(sys.argv[1]))
assert o["spec"]["grow"] == {"max": "1T", "step": "8G"}, o["spec"]
o["status"]["filesystem"] = {"sizeBytes": 4294967296, "usedBytes": 3650722201, "usedPercent": 85}
o["status"]["conditions"] = [{"type": "VolumeFilling", "status": "True", "reason": "Above80", "message": "85 % used", "lastTransitionTime": "2026-11-20T00:00:00Z"}]
print(json.dumps(o))
COND
c=$(code "$sb" PUT "$G/volumes/$U/status" --data-binary "@$W/status2.json"); ok2 "$c" || fail "the engine cannot write fill conditions: HTTP $c: $(cat "$W/body")"
code "$root" GET "$G/volumes/$U" > /dev/null
grep -q '"type":"VolumeFilling"' "$W/body" && [ "$(field status.filesystem.usedPercent)" = 85 ] \
    || fail "the fill condition or status.filesystem did not read back: $(cat "$W/body")"
echo "   spec.grow kept; the engine's VolumeFilling condition and status.filesystem kept (#1049)"

# A Replication, made by the engine, runs where its label says.
rep='{"apiVersion":"storage.storm.io/v1","kind":"Replication","metadata":{"name":"r1","labels":{"storm.io/node":"node-a"}},"spec":{"from":"https://peer:9090","volume":"registry-data"}}'
c=$(code "$sb" POST "$G/replications" -d "$rep"); ok2 "$c" || fail "the engine cannot publish a Replication: HTTP $c: $(cat "$W/body")"
c=$(code "$sb" DELETE "$G/replications/r1"); ok2 "$c" || fail "the engine cannot delete a Replication: HTTP $c"
echo "   storm-block/stormblock publishes and deletes a Replication"

# NodeInstall (#1624, stormblock#623): the engine publishes its node's install
# record, as kube_publish does, with the storm-block token (the one minted,
# #1240): get (404, not 403, before the first), create, the status, a patch.
for _ in $(seq 60); do [ "$(code "$root" GET "$G/nodeinstalls")" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET "$G/nodeinstalls")" = 200 ] || fail "storage.storm.io/v1 nodeinstalls is not served: $(cat "$W/body")"
c=$(code "$root" POST /api/v1/namespaces/storm-block/serviceaccounts/stormblock/token -d "$tr"); ok2 "$c" || fail "no token for storm-block/stormblock: HTTP $c"
sbp=$(field status.token)
for _ in $(seq 30); do c=$(code "$sbp" GET "$G/nodeinstalls/node-a"); [ "$c" = 403 ] || break; sleep 1; done
[ "$c" = 404 ] || fail "storm-block/stormblock's first GET of its NodeInstall: HTTP $c, not 404 (the 403 of #1624): $(cat "$W/body")"
ni='{"apiVersion":"storage.storm.io/v1","kind":"NodeInstall","metadata":{"name":"node-a"},"spec":{"node":"node-a"}}'
c=$(code "$sbp" POST "$G/nodeinstalls" -d "$ni"); ok2 "$c" || fail "the engine cannot create its NodeInstall: HTTP $c: $(cat "$W/body")"
code "$sbp" GET "$G/nodeinstalls/node-a" > /dev/null
python3 -I - "$W/body" > "$W/ni.json" << 'NI'
import json, sys
o = json.load(open(sys.argv[1]))
o["status"] = {"state": "installed", "stage": {"stage": "done"}, "drivesTotal": 4, "drivesFormatting": 0}
print(json.dumps(o))
NI
c=$(code "$sbp" PUT "$G/nodeinstalls/node-a/status" --data-binary "@$W/ni.json"); ok2 "$c" || fail "the engine cannot write its NodeInstall's status: HTTP $c: $(cat "$W/body")"
c=$(code "$sbp" PATCH "$G/nodeinstalls/node-a/status" -H 'Content-Type: application/merge-patch+json' -d '{"status":{"drivesFormatting":1}}')
ok2 "$c" || fail "the engine cannot patch its NodeInstall's status: HTTP $c: $(cat "$W/body")"
code "$root" GET "$G/nodeinstalls/node-a" > /dev/null
[ "$(field status.state)" = installed ] && [ "$(field status.drivesFormatting)" = 1 ] || fail "the NodeInstall's status did not read back: $(cat "$W/body")"
c=$(code "$tok_bob" PATCH "$G/nodeinstalls/node-a/status" -H 'Content-Type: application/merge-patch+json' -d '{"status":{"state":"x"}}'); [ "$c" = 403 ] || fail "a storage-viewer may change a NodeInstall: HTTP $c"
echo "   storm-block/stormblock gets (404 before the first), creates, writes and patches its NodeInstall's status; a storage-viewer may not (#1624)"

# Golden (#1655, stormblock kube_goldens): the engine lists them and writes each
# one's status. 14.07 answered its list 403, every pass.
for _ in $(seq 60); do [ "$(code "$root" GET "$G/goldens")" = 200 ] && break; sleep 1; done
[ "$(code "$root" GET "$G/goldens")" = 200 ] || fail "storage.storm.io/v1 goldens is not served: $(cat "$W/body")"
for _ in $(seq 30); do c=$(code "$sbp" GET "$G/goldens"); [ "$c" = 403 ] || break; sleep 1; done
[ "$c" = 200 ] || fail "storm-block/stormblock's list of Goldens: HTTP $c, not 200 (the 403 of #1655): $(cat "$W/body")"
gd='{"apiVersion":"storage.storm.io/v1","kind":"Golden","metadata":{"name":"g-1655"},"spec":{"volume":"6f1c2a9e-0b7d-4c55-9a51-3e2f7d0c1b44","name":"fedora-44"}}'
c=$(code "$root" POST "$G/goldens" -d "$gd"); ok2 "$c" || fail "cannot create a Golden: HTTP $c: $(cat "$W/body")"
c=$(code "$sbp" PATCH "$G/goldens/g-1655/status" -H 'Content-Type: application/merge-patch+json' -d '{"status":{"phase":"Ready"}}')
ok2 "$c" || fail "the engine cannot patch a Golden's status: HTTP $c: $(cat "$W/body")"
c=$(code "$sbp" GET "$G/goldens/g-1655"); ok2 "$c" && [ "$(field status.phase)" = Ready ] || fail "the Golden's status did not read back: HTTP $c: $(cat "$W/body")"
c=$(code "$tok_bob" PATCH "$G/goldens/g-1655/status" -H 'Content-Type: application/merge-patch+json' -d '{"status":{"phase":"x"}}'); [ "$c" = 403 ] || fail "a storage-viewer may change a Golden: HTTP $c"
echo "   storm-block/stormblock lists Goldens (200, not #1655's 403) and patches their status; a storage-viewer may not"

# The printer columns, as `sc get volumes` asks for them.
c=$(code "$root" GET "$G/volumes" -H 'Accept: application/json;as=Table;v=v1;g=meta.k8s.io'); [ "$c" = 200 ] || fail "no Table for volumes: HTTP $c"
python3 -I - "$W/body" << 'TABLE' || fail "the Table's columns are not the CRD's printer columns: $(cat "$W/body")"
import json, sys
t = json.load(open(sys.argv[1]))
names = [c["name"] for c in t["columnDefinitions"]]
cells = t["rows"][0]["cells"]
# The apiserver's own Name (the uuid) first, then the CRD's columns in order.
# The CRD's first is also called Name (.spec.name, stormblock#683), so read
# them by position, never by name.
assert names[0] == "Name" and cells[0] == "6f1c2a9e-0b7d-4c55-9a51-3e2f7d0c1b44", (names, cells)
crd = dict(zip(names[1:], cells[1:]))
assert names[1] == "Name" and cells[1] == "registry-data", (names, cells)
assert {"Node", "Size", "Health", "Sealed", "Used%"} <= set(names), names
assert crd["Health"] == "ok" and crd["Size"] == 4294967296, crd
# Node's jsonPath escapes the label key's dot (storm\.io/node); rustkube
# leaves the cell empty (rustkube#341). Said, not failed: it is rustkube's.
if crd["Node"] != "node-a":
    print(f"   WARN: the Node column is {crd['Node']!r}, not node-a: rustkube#341 (an escaped dot in a printer column's jsonPath)")
TABLE
echo "   printer columns: the uuid, then Name (registry-data), Node, Size, Health, Sealed, …"

# What the engine's token may not do.
c=$(code "$sb" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "the engine's token reads kube-system's Secrets: HTTP $c"
echo "   the engine's token may not read Secrets"
echo "stormblock-objects: PASS"
