#!/usr/bin/env bash
# openshift-monitoring/prometheus-k8s on a real rustkube (#1491, sc#151).
#
#   SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd sc-build deploy/test/prometheus-route.sh
#
# The shipped 95-ironprom.yaml, 85-stormlb.yaml and 96-prometheus-k8s-route.yaml,
# then the three parties `oc adm top pvc` relies on:
#   - stormlb (its own token) lists the Route and writes status.ingress;
#   - oc reads status.ingress[0].host back;
#   - ironprom (its own token) reviews a user's bearer: TokenReview, then a
#     SubjectAccessReview for `get namespaces`, allowed for a user who may and
#     refused for one who may not.
set -euo pipefail
cd "$(dirname "$0")/../.."
: "${KUBE_APISERVER_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
: "${FASTETCD_BIN:?needs SC_TOOLS=rustkube-apiserver:kube-apiserver,fastetcd}"
W=$(mktemp -d "${TMPDIR:-/tmp}/promrt.XXXXXX")
pids=()
trap 'kill "${pids[@]}" 2>/dev/null || true; rm -rf "$W"' EXIT
fail() { echo "FAIL: prometheus-route: $*" >&2; tail -20 "$W/apiserver.log" >&2 || true; exit 1; }

openssl req -x509 -newkey rsa:2048 -nodes -keyout "$W/ca.key" -out "$W/ca.crt" -days 2 -subj /CN=ca 2>/dev/null
openssl req -newkey rsa:2048 -nodes -keyout "$W/s.key" -out "$W/s.csr" -subj /CN=localhost 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1,DNS:localhost\n' > "$W/s.ext"
openssl x509 -req -in "$W/s.csr" -CA "$W/ca.crt" -CAkey "$W/ca.key" -CAcreateserial -days 2 -extfile "$W/s.ext" -out "$W/s.crt" 2>/dev/null
openssl genrsa -out "$W/sa.key" 2048 2>/dev/null; openssl rsa -in "$W/sa.key" -pubout -out "$W/sa.pub" 2>/dev/null
admin=$(head -c 24 /dev/urandom | base64 | tr -d '/+=')
printf '%s,admin,admin,"system:masters"\n' "$admin" > "$W/tokens.csv"

"$FASTETCD_BIN" --name t --data-dir "$W/etcd" --listen-client-urls http://127.0.0.1:32779 \
    --advertise-client-urls http://127.0.0.1:32779 --listen-peer-urls http://127.0.0.1:32780 \
    --listen-metrics-url 127.0.0.1:32781 > "$W/fastetcd.log" 2>&1 &
pids+=($!)
for _ in $(seq 150); do (exec 3<>/dev/tcp/127.0.0.1/32779) 2>/dev/null && break; sleep 0.2; done
"$KUBE_APISERVER_BIN" --bind-addr 127.0.0.1 --secure-port 36843 --tls-cert-file "$W/s.crt" --tls-private-key-file "$W/s.key" \
    --client-ca-file "$W/ca.crt" --token-auth-file "$W/tokens.csv" --etcd-servers http://127.0.0.1:32779 \
    --service-account-key-file "$W/sa.pub" --service-account-signing-key-file "$W/sa.key" \
    --anonymous-auth false > "$W/apiserver.log" 2>&1 &
pids+=($!)
A=https://127.0.0.1:36843
code() { local t="$1" m="$2" p="$3"; shift 3
    curl -s -o "$W/body" -w '%{http_code}' --cacert "$W/ca.crt" -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -X "$m" "$@" "$A$p"; }
field() { python3 -I -c "import json,sys; o=json.load(open('$W/body'))
for k in sys.argv[1].split('.'): o=o.get(k,{}) if isinstance(o,dict) else {}
print(o)" "$1"; }
ok2() { case "$1" in 200|201) return 0 ;; *) return 1 ;; esac; }
for _ in $(seq 360); do [ "$(code "$admin" GET /readyz)" = 200 ] && break; sleep 1; done
[ "$(code "$admin" GET /readyz)" = 200 ] || fail "the apiserver never became ready"
python3 -I deploy/test/projects-ns.py "$A" "$W/ca.crt" "$admin" || fail "cannot make the projects (#1240)"

# The shipped files, as the applier takes them.
python3 - "$W" deploy/manifests/95-ironprom.yaml deploy/manifests/85-stormlb.yaml deploy/manifests/96-prometheus-k8s-route.yaml << 'PY' || fail "cannot split the manifests"
import json, sys, yaml
w = sys.argv[1]
def path(d):
    k, ns = d["kind"], d.get("metadata", {}).get("namespace", "default")
    return {"ServiceAccount": f"/api/v1/namespaces/{ns}/serviceaccounts",
            "Namespace": "/api/v1/namespaces",
            "ClusterRole": "/apis/rbac.authorization.k8s.io/v1/clusterroles",
            "ClusterRoleBinding": "/apis/rbac.authorization.k8s.io/v1/clusterrolebindings",
            "Route": f"/apis/route.openshift.io/v1/namespaces/{ns}/routes"}[k]
docs = [d for f in sys.argv[2:] for d in yaml.safe_load_all(open(f)) if d]
docs.sort(key=lambda d: d["kind"] != "Namespace")   # the namespace before what lives in it
with open(f"{w}/paths", "w") as out:
    for i, d in enumerate(docs):
        json.dump(d, open(f"{w}/o{i}.json", "w")); print(i, path(d), file=out)
PY
while read -r i p; do
    c=$(code "$admin" POST "$p" --data-binary "@$W/o$i.json"); ok2 "$c" || [ "$c" = 409 ] || fail "applying $p: HTTP $c: $(cat "$W/body")"
done < "$W/paths"
echo "   applied 95-ironprom, 85-stormlb, 96-prometheus-k8s-route ($(wc -l < "$W/paths") objects)"
R=/apis/route.openshift.io/v1/namespaces/openshift-monitoring/routes
[ "$(code "$admin" GET "$R/prometheus-k8s")" = 200 ] || fail "no Route openshift-monitoring/prometheus-k8s: $(cat "$W/body")"
python3 -I -c "import json,sys; o=json.load(open('$W/body')); a=o['metadata']['annotations']['storm.io/backend']; t=o['spec']['tls']['termination']
assert a=='127.0.0.1:9108' and t=='edge' and not o['spec'].get('host'), (a,t,o['spec'])" || fail "the Route is not as shipped: $(cat "$W/body")"

tr='{"apiVersion":"authentication.k8s.io/v1","kind":"TokenRequest","spec":{"expirationSeconds":3600}}'
tok() { local c; c=$(code "$admin" POST "/api/v1/namespaces/$1/serviceaccounts/$2/token" -d "$tr"); ok2 "$c" || fail "no token for $1/$2: HTTP $c"; field status.token; }
lb=$(tok storm-lb stormlb); ip=$(tok storm-ironprom ironprom)

# stormlb: list the Routes, write the one's status.ingress, as stormlb#48 does.
for _ in $(seq 30); do c=$(code "$lb" GET /apis/route.openshift.io/v1/routes); [ "$c" = 403 ] || break; sleep 1; done
[ "$c" = 200 ] || fail "stormlb cannot list Routes: HTTP $c: $(cat "$W/body")"
grep -q '"name":"prometheus-k8s"' "$W/body" || fail "stormlb's list has no prometheus-k8s: $(cat "$W/body")"
H=prometheus-k8s-openshift-monitoring.storm1.example.lo
st='{"status":{"ingress":[{"host":"'$H'","routerName":"stormlb","wildcardPolicy":"None","conditions":[{"type":"Admitted","status":"True"}]}]}}'
c=$(code "$lb" PATCH "$R/prometheus-k8s/status" -H 'Content-Type: application/merge-patch+json' -d "$st")
ok2 "$c" || fail "stormlb cannot write the Route's status: HTTP $c: $(cat "$W/body")"
c=$(code "$lb" PATCH "$R/prometheus-k8s" -H 'Content-Type: application/merge-patch+json' -d '{"spec":{"host":"x"}}'); [ "$c" = 403 ] || fail "stormlb may change a Route's spec: HTTP $c"
# oc: the host it will query.
code "$admin" GET "$R/prometheus-k8s" > /dev/null
python3 -I -c "import json; o=json.load(open('$W/body')); h=o['status']['ingress'][0]['host']; assert h=='$H', h; print('   oc reads status.ingress[0].host:', h)" || fail "status.ingress[0].host did not read back: $(cat "$W/body")"
echo "   storm-lb/stormlb lists the Route and writes status.ingress (not its spec)"

# ironprom: review a user's bearer, then may they get namespaces.
code "$admin" POST /api/v1/namespaces/default/serviceaccounts -d '{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"viewer"}}' > /dev/null
code "$admin" POST /api/v1/namespaces/default/serviceaccounts -d '{"apiVersion":"v1","kind":"ServiceAccount","metadata":{"name":"nobody"}}' > /dev/null
code "$admin" POST /apis/rbac.authorization.k8s.io/v1/clusterroles -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRole","metadata":{"name":"t-ns-reader"},"rules":[{"apiGroups":[""],"resources":["namespaces"],"verbs":["get"]}]}' > /dev/null
c=$(code "$admin" POST /apis/rbac.authorization.k8s.io/v1/clusterrolebindings -d '{"apiVersion":"rbac.authorization.k8s.io/v1","kind":"ClusterRoleBinding","metadata":{"name":"t-viewer"},"roleRef":{"apiGroup":"rbac.authorization.k8s.io","kind":"ClusterRole","name":"t-ns-reader"},"subjects":[{"kind":"ServiceAccount","name":"viewer","namespace":"default"}]}')
ok2 "$c" || fail "binding the viewer: HTTP $c"
viewer=$(tok default viewer); nobody=$(tok default nobody)
for who in viewer:true nobody:false; do
    n=${who%%:*} want=${who#*:}
    t=$viewer; [ "$n" = nobody ] && t=$nobody
    for _ in $(seq 30); do
        c=$(code "$ip" POST /apis/authentication.k8s.io/v1/tokenreviews -d "{\"apiVersion\":\"authentication.k8s.io/v1\",\"kind\":\"TokenReview\",\"spec\":{\"token\":\"$t\"}}")
        [ "$c" = 403 ] || break; sleep 1
    done
    ok2 "$c" || fail "ironprom cannot review a token: HTTP $c: $(cat "$W/body")"
    u=$(field status.user.username); [ "$u" = "system:serviceaccount:default:$n" ] || fail "the TokenReview named '$u', not default/$n"
    sar='{"apiVersion":"authorization.k8s.io/v1","kind":"SubjectAccessReview","spec":{"user":"'$u'","groups":["system:serviceaccounts","system:serviceaccounts:default","system:authenticated"],"resourceAttributes":{"resource":"namespaces","verb":"get"}}}'
    c=$(code "$ip" POST /apis/authorization.k8s.io/v1/subjectaccessreviews -d "$sar"); ok2 "$c" || fail "ironprom cannot ask a SubjectAccessReview: HTTP $c: $(cat "$W/body")"
    got=$(python3 -I -c "import json; print(str(json.load(open('$W/body'))['status'].get('allowed', False)).lower())")
    [ "$got" = "$want" ] || fail "get namespaces for default/$n: allowed=$got, want $want"
done
echo "   storm-ironprom/ironprom reviews a bearer (TokenReview) and asks get namespaces: a viewer is allowed, an unbound user is not"
c=$(code "$ip" GET /api/v1/namespaces/kube-system/secrets); [ "$c" = 403 ] || fail "ironprom's token reads Secrets: HTTP $c"
echo "prometheus-route: PASS"
