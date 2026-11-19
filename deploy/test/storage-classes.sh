#!/usr/bin/env bash
# The default StorageClass grows claims, and snapshots have a class (#1032,
# rustkube-node#379), on a real rustkube.
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/storage-classes.sh
#
# Applies the shipped 45-storageclass.yaml (stormblock, and stormblock-fast,
# #1039), 91-volumesnapshot-crds.yaml and
# 92-volumesnapshotclass.yaml, as manifests.d does. Then, for a bound claim of
# class `stormblock`, the apiserver admits a grow and refuses a shrink; the same
# grow on a class that does not allow expansion is refused, so the flag is what
# decides. `stormblock` is the default VolumeSnapshotClass, for its driver.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sclass.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: storage-classes: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,admin,admin,"system:masters"\n' "$admin" > "$W/tokens.csv"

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
code() { local m="$1" p="$2"; shift 2
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $admin" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
for _ in $(seq 360); do [ "$(code GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code GET /readyz)" = 200 ] || fail "the apiserver never became ready"

# The shipped manifests; a class that does not allow expansion beside it, for contrast.
python3 - "$W" << 'PY' || fail "cannot split the manifests"
import copy, json, sys, yaml
w = sys.argv[1]
docs = []
for f in ("deploy/manifests/45-storageclass.yaml", "deploy/manifests/91-volumesnapshot-crds.yaml"):
    docs += [d for d in yaml.safe_load_all(open(f)) if d]
sc = next(d for d in docs if d["kind"] == "StorageClass")
fixed = copy.deepcopy(sc); fixed["metadata"] = {"name": "fixed"}; fixed["allowVolumeExpansion"] = False
docs.append(fixed)
P = {"StorageClass": "/apis/storage.k8s.io/v1/storageclasses",
     "CustomResourceDefinition": "/apis/apiextensions.k8s.io/v1/customresourcedefinitions"}
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, P[d["kind"]], file=out)
vsc = [d for d in yaml.safe_load_all(open("deploy/manifests/92-volumesnapshotclass.yaml")) if d]
assert len(vsc) == 1 and vsc[0]["kind"] == "VolumeSnapshotClass", vsc
json.dump(vsc[0], open(f"{w}/vsc.json", "w"))
PY
while read -r i p; do
    c=$(code POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
c=$(code GET /apis/storage.k8s.io/v1/storageclasses/stormblock); [ "$c" = 200 ] || fail "no stormblock StorageClass: $c"
[ "$(field allowVolumeExpansion)" = true ] || fail "stormblock does not allow expansion: $(cat "$W/body")"
# The fast tier's class (#1039): tier fast, not the default.
c=$(code GET /apis/storage.k8s.io/v1/storageclasses/stormblock-fast); [ "$c" = 200 ] || fail "no stormblock-fast StorageClass (#1039): $c"
python3 -I -c "import json; o=json.load(open('$W/body'))
assert o['parameters']=={'tier':'fast'} and o['provisioner']=='stormblock.storm.io', o
assert o['volumeBindingMode']=='WaitForFirstConsumer' and o['allowVolumeExpansion'] is True, o
assert 'storageclass.kubernetes.io/is-default-class' not in o['metadata'].get('annotations',{}), o" \
    || fail "stormblock-fast is not tier fast, WaitForFirstConsumer, growable and non-default: $(cat "$W/body")"
echo "   stormblock-fast: tier fast, WaitForFirstConsumer, growable, not the default (#1039)"

# The snapshot class, once its CRD is served (manifests.d retries the same way).
for _ in $(seq 60); do c=$(code POST /apis/snapshot.storage.k8s.io/v1/volumesnapshotclasses --data-binary "@$W/vsc.json"); [ "$c" = 201 ] && break; sleep 1; done
[ "$c" = 201 ] || fail "applying 92-volumesnapshotclass.yaml: HTTP $c: $(cat "$W/body")"
c=$(code GET /apis/snapshot.storage.k8s.io/v1/volumesnapshotclasses/stormblock); [ "$c" = 200 ] || fail "no stormblock VolumeSnapshotClass: $c"
python3 -I -c "
import json; o=json.load(open('$W/body'))
assert o['driver']=='stormblock.storm.io' and o['deletionPolicy']=='Delete', o
assert o['metadata']['annotations']['snapshot.storage.kubernetes.io/is-default-class']=='true', o" \
    || fail "the VolumeSnapshotClass is not stormblock.storm.io's default: $(cat "$W/body")"
echo "   stormblock: StorageClass allows expansion; VolumeSnapshotClass stormblock (driver stormblock.storm.io, Delete) is the default"

# A bound claim of each class, as the kubelet's provisioner leaves one.
bound() { local name="$1" class="$2"
    c=$(code POST /api/v1/persistentvolumes -d "{\"apiVersion\":\"v1\",\"kind\":\"PersistentVolume\",\"metadata\":{\"name\":\"pv-$name\",\"annotations\":{\"pv.kubernetes.io/provisioned-by\":\"stormblock.storm.io\"}},\"spec\":{\"capacity\":{\"storage\":\"1Gi\"},\"accessModes\":[\"ReadWriteOnce\"],\"storageClassName\":\"$class\",\"persistentVolumeReclaimPolicy\":\"Delete\",\"claimRef\":{\"namespace\":\"default\",\"name\":\"$name\"},\"csi\":{\"driver\":\"stormblock.storm.io\",\"volumeHandle\":\"v-$name\"}}}")
    [ "$c" = 201 ] || fail "PV for $name: HTTP $c: $(cat "$W/body")"
    c=$(code POST /api/v1/namespaces/default/persistentvolumeclaims -d "{\"apiVersion\":\"v1\",\"kind\":\"PersistentVolumeClaim\",\"metadata\":{\"name\":\"$name\",\"annotations\":{\"pv.kubernetes.io/bind-completed\":\"yes\",\"volume.kubernetes.io/storage-provisioner\":\"stormblock.storm.io\"}},\"spec\":{\"accessModes\":[\"ReadWriteOnce\"],\"storageClassName\":\"$class\",\"volumeName\":\"pv-$name\",\"resources\":{\"requests\":{\"storage\":\"1Gi\"}}}}")
    [ "$c" = 201 ] || fail "claim $name: HTTP $c: $(cat "$W/body")"
    c=$(code PATCH "/api/v1/namespaces/default/persistentvolumeclaims/$name/status" -H 'Content-Type: application/merge-patch+json' \
        -d '{"status":{"phase":"Bound","accessModes":["ReadWriteOnce"],"capacity":{"storage":"1Gi"}}}')
    [ "$c" = 200 ] || fail "binding $name: HTTP $c: $(cat "$W/body")"; }
bound grow stormblock
bound stuck fixed
size() { code PATCH "/api/v1/namespaces/default/persistentvolumeclaims/$1" -H 'Content-Type: application/merge-patch+json' \
    -d "{\"spec\":{\"resources\":{\"requests\":{\"storage\":\"$2\"}}}}"; }
c=$(size grow 4Gi); [ "$c" = 200 ] || fail "growing a stormblock claim was refused: HTTP $c: $(cat "$W/body")"
c=$(size grow 512Mi); [ "$c" != 200 ] || fail "shrinking a stormblock claim was admitted"
c=$(size stuck 4Gi); [ "$c" != 200 ] || fail "growing a claim of a class without expansion was admitted, so the flag decides nothing"
echo "   a bound stormblock claim grows (1Gi -> 4Gi) and does not shrink; the same grow on a class without expansion is refused"
echo "storage-classes: PASS"
