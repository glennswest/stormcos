#!/usr/bin/env bash
# The builder role's project and stormcentral's build identity on a real
# rustkube (#1029, docs/BUILDER.md).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/builder-rbac.sh
#
# Applies the shipped 97-storm-build.yaml, then asks the apiserver, as a user in
# group stormcentral:builds (what stormcentral's forge-CA certificate carries),
# what it may do: build VMs, their claims, secrets and config maps in
# storm-build, and reading Nodes. Nothing in another project, no RBAC, no
# Node writes. A user outside the group may do none of it.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/bldr.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: builder-rbac: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
tok() { head -c 24 /dev/urandom | base64 | tr -d '/+='; }
admin=$(tok) bld=$(tok) other=$(tok) scl=$(tok)
{ printf '%s,admin,admin,"system:masters"\n' "$admin"
  printf '%s,system:serviceaccount:kube-system:stormcluster,stormcluster,"system:serviceaccounts"\n' "$scl"
  printf '%s,stormcentral,stormcentral,"stormcentral:builds"\n' "$bld"
  printf '%s,nobody,nobody\n' "$other"; } > "$W/tokens.csv"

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

python3 - "$W" deploy/manifests/97-storm-build.yaml deploy/manifests/87-stormcluster.yaml << 'PY' || fail "cannot split the manifest"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d["metadata"].get("namespace")
    if k == "Namespace": return "/api/v1/namespaces"
    if k in ("ClusterRole", "ClusterRoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/{k.lower()}s"
    if k in ("Role", "RoleBinding"): return f"/apis/rbac.authorization.k8s.io/v1/namespaces/{ns}/{k.lower()}s"
    raise SystemExit(f"unexpected kind {k}")
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d and d["kind"] in ("Namespace", "Role", "RoleBinding", "ClusterRole", "ClusterRoleBinding")]
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); [ "$c" = 201 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"

# May <token> <verb> <group> <resource> [<namespace>]? As the apiserver answers it.
may() { local t="$1" v="$2" g="$3" r="$4" ns="${5:-}" ra
    ra="{\"verb\":\"$v\",\"group\":\"$g\",\"resource\":\"$r\"${ns:+,\"namespace\":\"$ns\"}}"
    code "$t" POST /apis/authorization.k8s.io/v1/selfsubjectaccessreviews \
        -d "{\"apiVersion\":\"authorization.k8s.io/v1\",\"kind\":\"SelfSubjectAccessReview\",\"spec\":{\"resourceAttributes\":$ra}}" > /dev/null
    python3 -I -c "import json; print(str(json.load(open('$W/body'))['status'].get('allowed', False)).lower())"; }
for _ in $(seq 30); do [ "$(may "$bld" create kubevirt.io virtualmachines storm-build)" = true ] && break; sleep 1; done
for want in "create kubevirt.io virtualmachines" "delete kubevirt.io virtualmachines" "watch kubevirt.io virtualmachineinstances" \
            "delete kubevirt.io virtualmachineinstances" "create '' persistentvolumeclaims" "delete '' persistentvolumeclaims" \
            "create '' secrets" "create '' configmaps" "list '' events"; do
    eval "set -- $want"
    [ "$(may "$bld" "$1" "$2" "$3" storm-build)" = true ] || fail "stormcentral:builds may not $1 $3 in storm-build"
done
[ "$(may "$bld" list '' nodes)" = true ] || fail "stormcentral:builds may not list nodes"
echo "   stormcentral:builds: build VMs, instances, claims, secrets, config maps in storm-build; reads Nodes"
for no in "create kubevirt.io virtualmachines default" "get '' secrets kube-system" "create '' secrets default" \
          "create '' persistentvolumeclaims default" "patch '' nodes ''" "create rbac.authorization.k8s.io rolebindings storm-build" \
          "create '' pods storm-build" "delete '' namespaces ''"; do
    eval "set -- $no"
    [ "$(may "$bld" "$1" "$2" "$3" "$4")" != true ] || fail "stormcentral:builds may $1 $3 in ${4:-the cluster}"
done
echo "   and nothing else: no VMs, claims or secrets in other projects, no Node writes, no RBAC, no pods, no namespaces"
[ "$(may "$other" create kubevirt.io virtualmachines storm-build)" != true ] || fail "a user outside stormcentral:builds may make build VMs"
c=$(code "$admin" GET /api/v1/namespaces/storm-build); [ "$c" = 200 ] || fail "no storm-build namespace: HTTP $c"
# The role's controller (stormcluster#115, #1030): stormcluster reads every VMI
# to count the build slots, and may not change one.
[ "$(may "$scl" list kubevirt.io virtualmachineinstances)" = true ] || fail "stormcluster may not list VMIs (#1030)"
[ "$(may "$scl" get kubevirt.io virtualmachineinstances storm-build)" = true ] || fail "stormcluster may not get a build VMI (#1030)"
[ "$(may "$scl" delete kubevirt.io virtualmachineinstances storm-build)" != true ] || fail "stormcluster may delete a VMI (#1030)"
[ "$(may "$scl" patch '' nodes)" = true ] || fail "stormcluster may not patch nodes (the storm.io/builder annotation)"
echo "   stormcluster: lists and gets VMIs cluster-wide, patches Nodes; may not delete a VMI (#1030)"
echo "builder-rbac: PASS"
