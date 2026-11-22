#!/usr/bin/env bash
# stormdrive's CRDs and controller role against a real rustkube (#683, #1005).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormdrive-crds.sh
#
# Applies the shipped 82-stormdrive-crds.yaml and 83-stormdrive.yaml (and
# 84-drivepolicy-ssd-fast.yaml's policy, #1039). Then
# kube-system/stormdrive (a token-file user here, as its minted token reviews on
# a node) creates a Shelf and patches its status with bays, as stormdrive#152
# reports one. The apiserver must serve shelves in storage.storm.io, keep the
# bays and Drive's status.pages and status.link, and accept a DriveOperation
# with op: details. stormdrive may not create a DriveOperation (storage-admin's).
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sdcrd.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormdrive-crds: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
tok() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }
admin=$(tok) sd=$(tok)
{ printf '%s,admin,admin,"system:masters"\n' "$admin"
  printf '%s,system:serviceaccount:kube-system:stormdrive,stormdrive,"system:serviceaccounts"\n' "$sd"; } > "$W/tokens.csv"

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
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

python3 - "$W" deploy/manifests/82-stormdrive-crds.yaml deploy/manifests/83-stormdrive.yaml << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
P = {"CustomResourceDefinition": "/apis/apiextensions.k8s.io/v1/customresourcedefinitions",
     "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
     "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d]
assert all(d["kind"] in P for d in docs), [d["kind"] for d in docs]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, P[d["kind"]], file=out)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

G=/apis/storage.storm.io/v1
for _ in $(seq 60); do code "$admin" GET "$G" > /dev/null; grep -q '"shelves"' "$W/body" && break; sleep 1; done
python3 -I -c "
import json; r={x['name'] for x in json.load(open('$W/body'))['resources']}
want={'drives','driveoperations','drivepolicies','shelves','shelves/status','hostbusadapters','hostbusadapters/status','cardoperations','cardoperations/status'}
assert want <= r, sorted(r)" || fail "storage.storm.io/v1 does not serve every kind: $(cat "$W/body")"
echo "   storage.storm.io/v1 serves drives, driveoperations, drivepolicies, shelves, hostbusadapters, cardoperations (+status)"

# A Shelf as stormdrive reports a backplane behind an HBA (stormdrive#152).
shelf='{"apiVersion":"storage.storm.io/v1","kind":"Shelf","metadata":{"name":"sas-500605b00000aa00"},"spec":{"identify":false}}'
for _ in $(seq 60); do c=$(code "$sd" POST "$G/shelves" -d "$shelf"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "stormdrive could not create a Shelf: HTTP $c: $(cat "$W/body")"
st='{"status":{"bays":[{"bay":0,"state":"occupied","drive":"n1-sda","phy":4,"linkRateMbps":12000},{"bay":1,"state":"empty","phy":5}]}}'
c=$(code "$sd" PATCH "$G/shelves/sas-500605b00000aa00/status" -H 'Content-Type: application/merge-patch+json' -d "$st")
[ "$c" = 200 ] || fail "stormdrive could not patch a Shelf's status: HTTP $c: $(cat "$W/body")"
c=$(code "$admin" GET "$G/shelves/sas-500605b00000aa00"); [ "$c" = 200 ] || fail "reading the Shelf back: HTTP $c"
python3 -I -c "
import json; b=json.load(open('$W/body'))['status']['bays']
assert b[0]['phy']==4 and b[0]['linkRateMbps']==12000 and b[1]['state']=='empty', b" || fail "the Shelf's bays did not come back: $(cat "$W/body")"
code "$admin" GET "$G/shelves" > /dev/null; grep -q sas-500605b00000aa00 "$W/body" || fail "the Shelf is not listed"
echo "   stormdrive creates a Shelf and patches its bays (phy, linkRateMbps, empty); kept and listed"

# A Drive with pages and link (#147, #149), and a details operation (#147).
drv='{"apiVersion":"storage.storm.io/v1","kind":"Drive","metadata":{"name":"n1-sda"},"spec":{"identify":false}}'
c=$(code "$sd" POST "$G/drives" -d "$drv"); [ "$c" = 201 ] || fail "stormdrive could not create a Drive: HTTP $c: $(cat "$W/body")"
st='{"status":{"pages":{"vpd":{"0x80":"serial"}},"link":{"level":"ok","maximum":"12"}}}'
c=$(code "$sd" PATCH "$G/drives/n1-sda/status" -H 'Content-Type: application/merge-patch+json' -d "$st")
[ "$c" = 200 ] || fail "stormdrive could not patch a Drive's status: HTTP $c: $(cat "$W/body")"
c=$(code "$admin" GET "$G/drives/n1-sda"); [ "$c" = 200 ] || fail "reading the Drive back: HTTP $c"
python3 -I -c "
import json; s=json.load(open('$W/body'))['status']
assert s['link']['level']=='ok' and s['pages']['vpd']['0x80']=='serial', s" || fail "Drive status.pages/link not kept: $(cat "$W/body")"
op='{"apiVersion":"storage.storm.io/v1","kind":"DriveOperation","metadata":{"name":"d1"},"spec":{"node":"n1","select":{"drives":["n1-sda"]},"steps":[{"op":"details"}]}}'
c=$(code "$sd" POST "$G/driveoperations" -d "$op"); [ "$c" = 403 ] || fail "stormdrive may create a DriveOperation (HTTP $c)"
c=$(code "$admin" POST "$G/driveoperations" -d "$op"); [ "$c" = 201 ] || fail "a DriveOperation with op: details was refused: HTTP $c: $(cat "$W/body")"
bad=${op//details/bogus}; bad=${bad//\"d1\"/\"d2\"}
c=$(code "$admin" POST "$G/driveoperations" -d "$bad"); [ "$c" = 422 ] || [ "$c" = 400 ] || fail "a step op outside the enum was accepted (HTTP $c), so the schema is not the one applied"
echo "   Drive status.pages and status.link kept; op: details accepted; stormdrive may not create a DriveOperation (403)"
# stormdrive v0.58.0's copy (#1545): Drive spec.spreadSpectrum is an enum
# (stormdrive#164), status.link.ssc and status.firmwareAvailable, what the
# release's firmware manifest offers the drive (stormdrive#80), come back.
c=$(code "$admin" PATCH "$G/drives/n1-sda" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"spreadSpectrum":"off"}}')
[ "$c" = 200 ] || fail "spec.spreadSpectrum off refused: HTTP $c: $(cat "$W/body") (#1545)"
c=$(code "$admin" PATCH "$G/drives/n1-sda" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"spreadSpectrum":"sometimes"}}')
[ "$c" = 422 ] || [ "$c" = 400 ] || fail "spec.spreadSpectrum outside its enum was accepted (HTTP $c): the v0.58.0 schema is not the one applied (#1545)"
fw='{"status":{"link":{"level":"ok","ssc":{"drive":"off","negotiated":"off"}},"firmwareAvailable":{"version":"N005","file":"ST1200MM0098-N005.lod","sha256":"'$(printf '0%.0s' $(seq 64))'","source":"https://example.invalid/fw"}}}'
c=$(code "$sd" PATCH "$G/drives/n1-sda/status" -H 'Content-Type: application/merge-patch+json' -d "$fw")
[ "$c" = 200 ] || fail "stormdrive could not write firmwareAvailable/link.ssc: HTTP $c: $(cat "$W/body") (#1545)"
c=$(code "$admin" GET "$G/drives/n1-sda"); [ "$c" = 200 ] || fail "reading the Drive back: HTTP $c"
python3 -I -c "
import json; o=json.load(open('$W/body')); s=o['status']
assert o['spec'].get('spreadSpectrum')=='off', ('spec.spreadSpectrum pruned', o['spec'])
assert (s['link'].get('ssc') or {}).get('negotiated')=='off', ('status.link.ssc pruned', s['link'])
assert (s.get('firmwareAvailable') or {}).get('version')=='N005', ('status.firmwareAvailable pruned', s)
" || fail "spreadSpectrum, link.ssc or firmwareAvailable did not come back: $(cat "$W/body") (#1545)"
echo "   Drive spec.spreadSpectrum kept (enum enforced), status.link.ssc and status.firmwareAvailable kept (#1545)"
# A SAS card as the node reports it, and a flash of it (#1242, stormdrive#166):
# stormdrive writes the HostBusAdapter and its status, and reads a CardOperation
# but may not make one; that is storage-admin's.
hba='{"apiVersion":"storage.storm.io/v1","kind":"HostBusAdapter","metadata":{"name":"n1-0000-01-00-0","labels":{"storm.io/node":"n1"}},"spec":{}}'
c=$(code "$sd" POST "$G/hostbusadapters" -d "$hba"); [ "$c" = 201 ] || fail "stormdrive could not create a HostBusAdapter: HTTP $c: $(cat "$W/body")"
c=$(code "$sd" PATCH "$G/hostbusadapters/n1-0000-01-00-0/status" -H 'Content-Type: application/merge-patch+json' -d '{"status":{"node":"n1","present":true,"pci":"0000:01:00.0"}}')
[ "$c" = 200 ] || fail "stormdrive could not patch a HostBusAdapter's status: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/hostbusadapters/n1-0000-01-00-0" > /dev/null
python3 -I -c "import json; s=json.load(open('$W/body'))['status']; assert s['pci']=='0000:01:00.0' and s['present'] is True, s" \
    || fail "HostBusAdapter status not kept: $(cat "$W/body")"
cop='{"apiVersion":"storage.storm.io/v1","kind":"CardOperation","metadata":{"name":"fw1"},"spec":{"node":"n1","card":"n1-0000-01-00-0","op":"flash","region":"firmware","image":{"name":"fw.bin","sha256":"'$(printf 0%.0s $(seq 64))'","source":"https://example.invalid/fw.bin"},"dryRun":true}}'
c=$(code "$sd" POST "$G/cardoperations" -d "$cop"); [ "$c" = 403 ] || fail "stormdrive may create a CardOperation (HTTP $c)"
c=$(code "$admin" POST "$G/cardoperations" -d "$cop"); [ "$c" = 201 ] || fail "a storage-admin's CardOperation was refused: HTTP $c: $(cat "$W/body")"
c=$(code "$sd" GET "$G/cardoperations/fw1"); [ "$c" = 200 ] || fail "stormdrive may not read a CardOperation: HTTP $c"
c=$(code "$sd" PATCH "$G/cardoperations/fw1/status" -H 'Content-Type: application/merge-patch+json' -d '{"status":{"phase":"Running"}}')
[ "$c" = 200 ] || fail "stormdrive could not write a CardOperation's status: HTTP $c: $(cat "$W/body")"
bad=${cop//\"fw1\"/\"fw3\"}; bad=${bad//\"flash\"/\"bogus\"}
c=$(code "$admin" POST "$G/cardoperations" -d "$bad"); [ "$c" = 422 ] || [ "$c" = 400 ] || fail "a CardOperation op outside the enum was accepted (HTTP $c)"
echo "   HostBusAdapter and its status written by stormdrive; a CardOperation is storage-admin's (stormdrive 403), its status stormdrive's; a bad op refused (#1242)"
# The blades' policy shape (#1039, stormdrive#157): an SSD beside a rotating
# system drive enrolled as an empty fast data slab. tier fast and
# drives.systemDrive are in the copied CRD; a tier outside the enum is refused.
pol='{"apiVersion":"storage.storm.io/v1","kind":"DrivePolicy","metadata":{"name":"ssd-fast"},"spec":{"nodeSelector":{"matchLabels":{"storm.io/x":"y"}},"drives":{"kinds":["sata_ssd","sas_ssd","nvme_ssd"],"systemDrive":"rotating"},"enroll":{"role":"data","tier":"fast"}}}'
c=$(code "$admin" POST "$G/drivepolicies" -d "$pol"); [ "$c" = 201 ] || fail "a DrivePolicy with tier fast and systemDrive rotating was refused (stormdrive#157's CRD): HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/drivepolicies/ssd-fast" > /dev/null
python3 -I -c "import json; o=json.load(open('$W/body'))['spec']
assert o['enroll']['tier']=='fast' and o['drives']['systemDrive']=='rotating', o" || fail "the DrivePolicy did not read back whole: $(cat "$W/body")"
bad=${pol//\"fast\"/\"turbo\"}; bad=${bad//ssd-fast/ssd-turbo}
c=$(code "$admin" POST "$G/drivepolicies" -d "$bad"); [ "$c" = 422 ] || [ "$c" = 400 ] || fail "a DrivePolicy tier outside the enum was accepted (HTTP $c)"
echo "   DrivePolicy: tier fast + drives.systemDrive rotating kept; tier turbo refused (#1039)"
# The shipped policy (84-drivepolicy-ssd-fast.yaml): no node named, scoped by
# its drives alone (stormdrive#162), and the apiserver keeps it whole.
python3 -I -c "import json,yaml; d=[x for x in yaml.safe_load_all(open('deploy/manifests/84-drivepolicy-ssd-fast.yaml')) if x]
assert len(d)==1 and d[0]['kind']=='DrivePolicy', d
s=d[0]['spec']; assert 'nodes' not in s and 'nodeSelector' not in s, s
assert s['drives']['systemDrive']=='rotating' and s['drives']['kinds'] and s['enroll']=={'role':'data','tier':'fast'}, s
json.dump(d[0], open('$W/shipped-policy.json','w'))" || fail "84-drivepolicy-ssd-fast.yaml is not the drive-scoped fast policy"
c=$(code "$admin" POST "$G/drivepolicies" --data-binary "@$W/shipped-policy.json"); [ "$c" = 201 ] || fail "the shipped DrivePolicy was refused: HTTP $c: $(cat "$W/body")"
code "$admin" GET "$G/drivepolicies/ssd-fast-beside-rotating-system" > /dev/null
python3 -I -c "import json; o=json.load(open('$W/body'))
assert o['spec']['drives']=={'kinds':['sata_ssd','sas_ssd','nvme_ssd'],'systemDrive':'rotating'}, o['spec']
assert o['metadata']['labels']['addonmanager.kubernetes.io/mode']=='EnsureExists', o['metadata']" \
    || fail "the shipped DrivePolicy did not read back whole: $(cat "$W/body")"
echo "   84-drivepolicy-ssd-fast: no node named, drives-scoped, kept whole, EnsureExists (#1039, stormdrive#162)"
echo "stormdrive-crds: PASS"
