#!/usr/bin/env bash
# stormoptions' role against a real rustkube (#638, #346, stormcos-options#15).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/stormoptions-rbac.sh
#
# stormoptions applies a catalog entry's objects itself, as storm-options/stormoptions:
# Namespace, CRD, ServiceAccount, (Cluster)Role, (Cluster)RoleBinding, ConfigMap,
# Secret, PersistentVolumeClaim, Service, Deployment (its README). Every kind it
# may apply must be one the shipped role lets it get, create and patch, or the
# option goes Failed on a 403. stormgit's claim is the case this was written for.
# It also creates stormgit's objects as stormoptions, and may not delete a claim.
# And stormblock-csi's entry (stormcos-options#16, #933): a DaemonSet, a
# CSIDriver, a StorageClass, a MutatingWebhookConfiguration and a
# VolumeSnapshotClass (on the snapshot CRDs stormcos ships), made as stormoptions.
# And it binds what it grants (#935): a ClusterRole and a Role with a rule it
# does not hold itself, and a binding to each, all made as stormoptions, as
# nextnfs' entry does (`bind` is checked on the role, not on the binding).
set -euo pipefail
cd "$(dirname "$0")/../.."
# MANIFEST= another copy of the role, for a negative control (#935).
MANIFEST=${MANIFEST:-deploy/manifests/98-stormoptions.yaml}
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/sorbac.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: stormoptions-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
tok() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }
admin=$(tok) so=$(tok)
{ printf '%s,admin,admin,"system:masters"\n' "$admin"
  printf '%s,system:serviceaccount:storm-options:stormoptions,stormoptions,"system:serviceaccounts"\n' "$so"; } > "$W/tokens.csv"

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
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(str(o).lower() if isinstance(o,bool) else o)" "$1"; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
# The projects the node-service identities live in (#1240), as manifests.d makes them first.
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

python3 - "$MANIFEST" "$W" << 'PY' || fail "cannot split the manifest"
import json, sys, yaml
P = {"ServiceAccount": "/api/v1/namespaces/{ns}/serviceaccounts",
     "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
     "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings"}
with open(f"{sys.argv[2]}/paths", "w") as out:
    for i, d in enumerate(o for o in yaml.safe_load_all(open(sys.argv[1])) if o):
        json.dump(d, open(f"{sys.argv[2]}/o{i}.json", "w")); print(i, P[d["kind"]].format(ns=d["metadata"].get("namespace", "")), file=out)  # its own project (#1240)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

# Every kind stormoptions' README says it applies: get, create and patch.
sar() { code "$admin" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SubjectAccessReview\",\"spec\":{\"user\":\"system:serviceaccount:storm-options:stormoptions\",\"groups\":[\"system:serviceaccounts\",\"system:serviceaccounts:storm-options\"],\"resourceAttributes\":{\"group\":\"$1\",\"resource\":\"$2\",\"namespace\":\"stormgit\",\"verb\":\"$3\"}}}" > /dev/null; field status.allowed; }
for gr in :namespaces apiextensions.k8s.io:customresourcedefinitions :serviceaccounts \
          rbac.authorization.k8s.io:clusterroles rbac.authorization.k8s.io:roles \
          rbac.authorization.k8s.io:clusterrolebindings rbac.authorization.k8s.io:rolebindings \
          :configmaps :secrets :persistentvolumeclaims :services apps:deployments \
          apps:daemonsets storage.k8s.io:csidrivers storage.k8s.io:storageclasses \
          admissionregistration.k8s.io:mutatingwebhookconfigurations snapshot.storage.k8s.io:volumesnapshotclasses; do
    for v in get create patch; do
        [ "$(sar "${gr%%:*}" "${gr#*:}" "$v")" = true ] || fail "stormoptions may not $v ${gr#*:}: an option applying one goes Failed"
    done
done
echo "   stormoptions may get, create and patch every kind it applies (17 = stormcos-options' KINDS, persistentvolumeclaims and stormblock-csi's included)"
[ "$(sar "" persistentvolumeclaims delete)" != true ] || fail "stormoptions may delete a claim: an option's data must outlive it"
echo "   and may not delete a claim"

# stormgit's entry as stormoptions applies it: Namespace, first-run Secret, claim, Service, Deployment.
c=$(code "$so" POST /api/v1/namespaces -d '{"apiVersion":"v1","kind":"Namespace","metadata":{"name":"stormgit"}}'); [ "$c" = 201 ] || fail "Namespace stormgit: HTTP $c: $(cat "$W/body")"
N=/api/v1/namespaces/stormgit
c=$(code "$so" POST "$N/secrets" -d '{"apiVersion":"v1","kind":"Secret","metadata":{"name":"stormgit-admin"},"stringData":{"password":"x"}}'); [ "$c" = 201 ] || fail "Secret stormgit-admin: HTTP $c: $(cat "$W/body")"
c=$(code "$so" POST "$N/persistentvolumeclaims" -d '{"apiVersion":"v1","kind":"PersistentVolumeClaim","metadata":{"name":"stormgit-data"},"spec":{"accessModes":["ReadWriteOnce"],"storageClassName":"stormblock","resources":{"requests":{"storage":"20Gi"}}}}')
[ "$c" = 201 ] || fail "the claim stormgit-data: HTTP $c: $(cat "$W/body")"
c=$(code "$so" POST "$N/services" -d '{"apiVersion":"v1","kind":"Service","metadata":{"name":"stormgit"},"spec":{"selector":{"app":"stormgit"},"ports":[{"name":"http","port":80,"targetPort":3000}]}}'); [ "$c" = 201 ] || fail "Service stormgit: HTTP $c: $(cat "$W/body")"
c=$(code "$so" POST /apis/apps/v1/namespaces/stormgit/deployments -d '{"apiVersion":"apps/v1","kind":"Deployment","metadata":{"name":"stormgit"},"spec":{"replicas":1,"selector":{"matchLabels":{"app":"stormgit"}},"template":{"metadata":{"labels":{"app":"stormgit"}},"spec":{"containers":[{"name":"stormgit","image":"stormgit","command":["/usr/sbin/stormgit"]}]}}}}')
[ "$c" = 201 ] || fail "Deployment stormgit: HTTP $c: $(cat "$W/body")"
c=$(code "$so" DELETE "$N/persistentvolumeclaims/stormgit-data"); [ "$c" = 403 ] || fail "stormoptions deleted the claim: HTTP $c, want 403"
echo "   stormgit's objects made as stormoptions (Namespace, stormgit-admin, the 20Gi claim, Service, Deployment); its claim's delete refused"
# A catalog operator's grants (#935): rules stormoptions does not hold, and bindings to them.
held=$(sar nextnfs.storm.io nfsservers get)
[ "$held" != true ] || fail "stormoptions already holds nfsservers get: the escalation case below proves nothing"
c=$(code "$so" POST /apis/rbac.authorization.k8s.io/v1/clusterroles -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRole","metadata":{"name":"nfsop"},"rules":[{"apiGroups":["nextnfs.storm.io"],"resources":["nfsservers"],"verbs":["get","list","watch","patch"]}]}')
[ "$c" = 201 ] || fail "ClusterRole nfsop (rules it does not hold, escalate): HTTP $c: $(cat "$W/body")"
c=$(code "$so" POST /apis/rbac.authorization.k8s.io/v1/clusterrolebindings -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"nfsop"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"nfsop"},"subjects":[{"kind":"ServiceAccount","name":"nfsop","namespace":"stormgit"}]}')
[ "$c" = 201 ] || fail "ClusterRoleBinding nfsop (bind): HTTP $c: $(cat "$W/body")"
c=$(code "$so" POST /apis/rbac.authorization.k8s.io/v1/namespaces/stormgit/roles -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"Role","metadata":{"name":"nfsop"},"rules":[{"apiGroups":["nextnfs.storm.io"],"resources":["nfsexports"],"verbs":["get","create"]}]}')
[ "$c" = 201 ] || fail "Role nfsop (rules it does not hold): HTTP $c: $(cat "$W/body")"
c=$(code "$so" POST /apis/rbac.authorization.k8s.io/v1/namespaces/stormgit/rolebindings -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"RoleBinding","metadata":{"name":"nfsop"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"Role","name":"nfsop"},"subjects":[{"kind":"ServiceAccount","name":"nfsop","namespace":"stormgit"}]}')
[ "$c" = 201 ] || fail "RoleBinding nfsop (bind): HTTP $c: $(cat "$W/body")"
echo "   a ClusterRole and a Role with rules stormoptions does not hold, and a binding to each, made as stormoptions"
# stormblock-csi's kinds (#933), as stormoptions applies them; the snapshot CRDs are stormcos's own (91).
python3 - deploy/manifests/91-volumesnapshot-crds.yaml "$W" << 'PY2' || fail "cannot split the snapshot CRDs"
import json, sys, yaml
n = 0
for d in (o for o in yaml.safe_load_all(open(sys.argv[1])) if o):
    json.dump(d, open(f"{sys.argv[2]}/crd{n}.json", "w")); n += 1
print(n, file=open(f"{sys.argv[2]}/crds", "w"))
PY2
for i in $(seq 0 $(( $(cat "$W/crds") - 1 ))); do
    c=$(code "$admin" POST /apis/apiextensions.k8s.io/v1/customresourcedefinitions --data-binary "@$W/crd$i.json"); [ "$c" = 201 ] || fail "snapshot CRD $i: HTTP $c: $(cat "$W/body")"
done
for _ in $(seq 60); do [ "$(code "$admin" GET /apis/snapshot.storage.k8s.io/v1/volumesnapshotclasses)" = 200 ] && break; sleep 1; done
mk() { local what="$1" p="$2" body="$3"
    c=$(code "$so" POST "$p" -d "$body"); [ "$c" = 201 ] || fail "$what as stormoptions: HTTP $c: $(cat "$W/body")"
    c=$(code "$so" GET "$p/$(python3 -I -c 'import json,sys; print(json.loads(sys.argv[1])["metadata"]["name"])' "$body")"); [ "$c" = 200 ] || fail "reading $what back as stormoptions: HTTP $c"; }
mk DaemonSet /apis/apps/v1/namespaces/stormgit/daemonsets '{"apiVersion":"apps/v1","kind":"DaemonSet","metadata":{"name":"stormblock-csi-node"},"spec":{"selector":{"matchLabels":{"app":"csi-node"}},"template":{"metadata":{"labels":{"app":"csi-node"}},"spec":{"containers":[{"name":"node","image":"stormblock-csi","command":["/usr/sbin/stormblock-csi"]}]}}}}'
mk CSIDriver /apis/storage.k8s.io/v1/csidrivers '{"apiVersion":"storage.k8s.io/v1","kind":"CSIDriver","metadata":{"name":"csi.stormblock.storm.io"},"spec":{"attachRequired":false,"podInfoOnMount":true}}'
mk StorageClass /apis/storage.k8s.io/v1/storageclasses '{"apiVersion":"storage.k8s.io/v1","kind":"StorageClass","metadata":{"name":"stormblock-csi"},"provisioner":"csi.stormblock.storm.io","volumeBindingMode":"WaitForFirstConsumer"}'
mk VolumeSnapshotClass /apis/snapshot.storage.k8s.io/v1/volumesnapshotclasses '{"apiVersion":"snapshot.storage.k8s.io/v1","kind":"VolumeSnapshotClass","metadata":{"name":"stormblock-csi"},"driver":"csi.stormblock.storm.io","deletionPolicy":"Delete"}'
# Last, and selecting nothing that exists, so it never sits in this apiserver's way.
mk MutatingWebhookConfiguration /apis/admissionregistration.k8s.io/v1/mutatingwebhookconfigurations '{"apiVersion":"admissionregistration.k8s.io/v1","kind":"MutatingWebhookConfiguration","metadata":{"name":"stormblock-csi"},"webhooks":[{"name":"pods.csi.stormblock.storm.io","admissionReviewVersions":["v1"],"sideEffects":"None","failurePolicy":"Ignore","clientConfig":{"service":{"namespace":"stormgit","name":"stormgit","path":"/mutate"}},"objectSelector":{"matchLabels":{"stormoptions-rbac-test":"none"}},"rules":[{"apiGroups":[""],"apiVersions":["v1"],"operations":["CREATE"],"resources":["pods"]}]}]}'
echo "   stormblock-csi's DaemonSet, CSIDriver, StorageClass, VolumeSnapshotClass and MutatingWebhookConfiguration made and read back as stormoptions"
echo "stormoptions-rbac: PASS"
