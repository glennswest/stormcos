# Sourced by named-client-policies.sh and ktest-fleet-policy.sh, with BIN (a
# stormcert binary) and CONF (the golden's etc/stormcert-server.toml) set: starts
# that stormcert on loopback with the golden's [[policy]] entries as they are,
# only the signer kubernetes.io/kube-apiserver-client moved to `root`, which it
# is mapped to on a node. Gives $work, $url, $admin (curl arguments), fail, csr
# and request. The server and $work go at exit.
work=$(mktemp -d "${TMPDIR:-/tmp}/stormcert-policies.XXXXXX")
pid=
trap '[ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -rf "$work"' EXIT
fail() { echo "FAIL: $*" >&2; [ -f "$work/log" ] && tail -n 20 "$work/log" >&2; exit 1; }

port=$((20000 + RANDOM % 20000))
url="https://127.0.0.1:$port"
python3 -I - "$CONF" "$work" "$port" > "$work/config.toml" << 'PY'
import json, sys, tomllib
conf, work, port = sys.argv[1:]
pols = tomllib.load(open(conf, "rb")).get("policy", [])
def val(v):
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, str): return json.dumps(v)
    if isinstance(v, list): return "[" + ", ".join(val(x) for x in v) + "]"
    if isinstance(v, dict): return "{ " + ", ".join(f"{k} = {val(x)}" for k, x in v.items()) + " }"
    raise SystemExit(f"unexpected value {v!r}")
print('tier = "cluster"\ntrust-domain = "site.example"')
print(f'listen = "127.0.0.1:{port}"\ndata-dir = "{work}/data"\nkey-dir = "{work}/keys"')
print("[revocation]\napiserver-enforces = true")
# sqlair-operator-serving (#1764) is run on a real rustkube by sqlair-signer.sh;
# moved to `root` here it would judge these requests too. Every other policy is
# on this server, as on a node, so one that denies another's requests shows.
for p in pols:
    if p["signer"] == "storm.io/sqlair-serving":
        continue
    if p["signer"] not in ("kubernetes.io/kube-apiserver-client", "root"):
        raise SystemExit(f"{p['name']}: signer {p['signer']}: no test takes it")
    print("\n[[policy]]")
    for k, v in p.items():
        print(f"{k} = {val('root' if k == 'signer' else v)}")
PY

"$BIN" --config "$work/config.toml" > "$work/log" 2>&1 &
pid=$!
admin=(--cacert "$work/data/admin/ca.crt" --cert "$work/data/admin/admin.crt" --key "$work/data/admin/admin.key")
for _ in $(seq 1 60); do
    [ -f "$work/data/admin/admin.key" ] && curl -fs -o /dev/null "${admin[@]}" "$url/api/v1/policies" && break
    kill -0 "$pid" 2>/dev/null || fail "the server exited on the golden's policies"
    sleep 1
done
curl -fs -o /dev/null "${admin[@]}" "$url/api/v1/policies" || fail "the server did not come up"

csr() { # name, subject, [openssl args]
    local name=$1 subj=$2; shift 2
    openssl req -new -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -keyout "$work/$name.key" \
        -subj "$subj" -out "$work/$name.csr" "$@" 2>/dev/null
}
# File as the caller (curl args), approve as an admin: the policies judge it on
# approval and a deny wins. Prints the phase and reason.
request() { # name, expiration, who...
    local name=$1 exp=$2; shift 2
    python3 -I - "$work/$name.csr" "$exp" > "$work/$name.json" << 'PY'
import json, sys
body = {"metadata": {"name": sys.argv[1].rsplit("/", 1)[1][:-4]},
        "spec": {"request": open(sys.argv[1]).read(), "signerRef": "root", "usages": ["clientAuth"]}}
if sys.argv[2]:
    body["spec"]["expiration"] = sys.argv[2]
print(json.dumps(body))
PY
    curl -fsS "$@" -H 'Content-Type: application/json' --data @"$work/$name.json" \
        "$url/api/v1/namespaces/forge/certificaterequests" > /dev/null || fail "creating request $name"
    curl -fsS "${admin[@]}" -H 'Content-Type: application/json' --data '{"approved":true,"reason":"test"}' \
        "$url/api/v1/namespaces/forge/certificaterequests/$name/approval" > "$work/$name.out" || fail "approving $name"
    python3 -I - "$work/$name.out" "$work/$name.crt" << 'PY'
import json, sys
r = json.load(open(sys.argv[1]))["status"]
if r.get("certificate"):
    open(sys.argv[2], "w").write(r["certificate"])
print(r.get("phase"), r.get("reason") or "")
PY
}
