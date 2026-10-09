#!/usr/bin/env bash
# The node's scrape config (deploy/metrics/ironprom-node.yml, #64) against a
# real ironprom and a real node, from the build box:
#
#   sc-build 'NODE=192.168.30.2 deploy/test/ironprom-node.sh'
#
# 1. ironprom (IRONPROM_REF, default main) is built and started on the config
#    as shipped. It must stay up: a config it cannot parse exits at once.
# 2. With NODE set, the config is rewritten to scrape NODE instead of
#    127.0.0.1, and each job's health is read back from /api/v1/targets. The
#    token-guarded jobs (stormblock, kubelet, the control plane) cannot authenticate
#    from here, since the tokens exist only on the node, so they are reported and not
#    counted. The others are the same answers the node's own ironprom gets.
#    CoreDNS's ClusterIP is not routed off the node and is skipped likewise.
#
# Exit 1 if ironprom rejects the config, or if a job that serves today
# (check-metrics.sh "ok") is down through ironprom.
set -euo pipefail
cd "$(dirname "$0")/../.."
CONF="$PWD/deploy/metrics/ironprom-node.yml"
W="$PWD/tmp/ironprom-test"
rm -rf "$W" && mkdir -p "$W"
git clone -q https://github.com/glennswest/ironprom "$W/src"
git -C "$W/src" checkout -q "${IRONPROM_REF:-main}"
echo "== ironprom $(git -C "$W/src" rev-parse --short HEAD)"
( cd "$W/src" && cargo build --release --quiet -p ironprom )
# The build box may set CARGO_TARGET_DIR (a shared cache): ask cargo.
TD=$(cd "$W/src" && cargo metadata --format-version 1 --no-deps | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')
BIN="$TD/release/ironprom"
[ -x "$BIN" ] || { echo "FAIL no ironprom binary at $BIN"; exit 1; }

run() { # config, port -> pid
    "$BIN" --config.file="$1" --web.listen-address="127.0.0.1:$2" \
        --storage.tsdb.path="$W/data-$2" > "$W/log-$2" 2>&1 &
    echo $!
}
wait_ready() { # port pid
    for _ in $(seq 1 30); do
        curl -sf "http://127.0.0.1:$1/-/ready" > /dev/null && return 0
        kill -0 "$2" 2> /dev/null || { echo "FAIL ironprom exited:"; tail -20 "$W/log-$1"; return 1; }
        sleep 1
    done
    echo "FAIL ironprom never became ready"; tail -20 "$W/log-$1"; return 1
}

# The node's token and CA paths do not exist here: stand-ins with the same
# shape (a real PEM, a token file), so ironprom builds its clients as it
# would on the node. Nothing is sent that could authenticate.
F="$W/fake"
mkdir -p "$F/stormcert" "$F/stormblock/engine"
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
    -subj /CN=stand-in -keyout "$F/stormcert/ca.key" -out "$F/stormcert/ca.crt" 2> /dev/null
# The scraper's node-CA client pair for stormdrive's :9092 (#352).
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 1 \
    -subj /CN=ironprom -keyout "$F/stormcert/ironprom-client.key" -out "$F/stormcert/ironprom-client.crt" 2> /dev/null
echo stand-in > "$F/stormcert/node-admin.token"
echo stand-in > "$F/stormcert/ironprom.token"
echo stand-in > "$F/stormblock/engine/api_token"
sed -e "s#/data/stormcert/#$F/stormcert/#g" -e "s#/run/stormblock/#$F/stormblock/#g" "$CONF" > "$W/local.yml"

# 1. The config as shipped (paths aside) parses and ironprom serves on it.
pid=$(run "$W/local.yml" 19091)
trap 'kill $pid ${pid2:-} 2> /dev/null || true' EXIT
wait_ready 19091 "$pid"
jobs=$(grep -c '^  - job_name:' "$CONF")
echo "ok   config accepted: $jobs jobs"
kill "$pid"

[ -n "${NODE:-}" ] || exit 0

# 2. The same jobs, aimed at NODE from here.
sed -e "s/127\.0\.0\.1:/$NODE:/g" "$W/local.yml" > "$W/remote.yml"
pid2=$(run "$W/remote.yml" 19092)
wait_ready 19092 "$pid2"
echo "   scraping $NODE for 45 s"
sleep 45
curl -sf "http://127.0.0.1:19092/api/v1/targets" > "$W/targets.json"
python3 - "$W/targets.json" << 'PY'
import json, sys
t = json.load(open(sys.argv[1]))["data"]["activeTargets"]
# Served today, by check-metrics.sh on 11.50: these must be up through ironprom.
# (ironprom itself is not on the node yet, so its own job is not among them.)
must = {"cadvisor", "cilium-agent"}
# Mutual TLS since #482 (stormcos-cilium#10), waiting for #327's Secrets and a
# client pair for this scraper; stormlb since #367, in releases after stormlb#12.
pending = {"cilium-operator", "hubble", "stormlb"}
# controller-manager and scheduler joined these with #384 (rustkube#90).
guarded = {"stormblock", "kubelet", "kubelet-cadvisor", "apiserver", "stormdrive",
           "controller-manager", "scheduler"}
off_node = {"coredns"}
bad = 0
for x in sorted(t, key=lambda x: (x["labels"]["job"], x["scrapeUrl"])):
    job, h = x["labels"]["job"], x["health"]
    note = ("guarded, token is on the node" if job in guarded else
            "pending: mTLS (#327) or a newer golden (#367)" if job in pending else
            "ClusterIP, on the node only" if job in off_node else "")
    mark = "ok  " if h == "up" else ("FAIL" if job in must else "gap ")
    if mark == "FAIL":
        bad += 1
    print(f"{mark} {job:<18} {h:<7} {x['scrapeUrl']:<44} {note or x.get('lastError','')[:60]}")
print(f"== {bad} served job(s) down through ironprom")
sys.exit(1 if bad else 0)
PY
