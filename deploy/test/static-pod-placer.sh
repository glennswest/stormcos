#!/usr/bin/env bash
# deploy/node/static-pod.sh places and removes a control-plane static pod
# (#559).
#
#   sc-build deploy/test/static-pod-placer.sh
#
# Against a fake /pallets and manifest dir, with busybox sh as on a node:
# a manifest is placed with its env_default value, an env.d value replaces it,
# a value that could break the JSON or sed is refused, a placeholder the .env
# does not list is refused, a golden with no manifest (from before the switch)
# fails with the reason, and stopping the task removes the manifest.
set -euo pipefail
cd "$(dirname "$0")/../.."
# BB and SCRIPT_PATH (#587): the stormpump stage runs this with the golden's
# own busybox and a PATH of only what the golden carries; a bare tool PID 1's
# root lacks is then "not found" here as on the node (12.28: mkdir).
if [ -n "${BB:-}" ]; then SH=("$BB" sh)
elif command -v busybox >/dev/null; then BB=$(command -v busybox); SH=("$BB" sh)
else SH=(sh); fi
SCRIPT_PATH=${SCRIPT_PATH:-$PATH}
T=$(mktemp -d "${TMPDIR:-/tmp}/placer.XXXXXX"); trap 'rm -rf "$T"' EXIT
P=$T/pallets; D=$T/run/kubernetes/manifests
mkdir -p "$P/fastetcd/etc/kubernetes/static" "$P/old/etc/kubernetes/static" "$P/bad/etc/kubernetes/static"
cat > "$P/fastetcd/etc/kubernetes/static/fastetcd.json" << 'J'
{"kind": "Pod", "spec": {"containers": [{"args": ["--data-dir", "$(FASTETCD_DATA_DIR)"],
 "env": [{"name": "FASTETCD_DATA_DIR", "value": "@@FASTETCD_DATA_DIR@@"},
 {"name": "FASTETCD_NAME", "value": "@@FASTETCD_NAME@@"},
 {"name": "FASTETCD_INITIAL_CLUSTER", "value": "@@FASTETCD_INITIAL_CLUSTER@@"},
 {"name": "FASTETCD_INITIAL_CLUSTER_STATE", "value": "@@FASTETCD_INITIAL_CLUSTER_STATE@@"}]}]}}
J
# As build-goldens.sh writes it (#635): an empty default is a cluster of one.
printf '%s\n' FASTETCD_DATA_DIR=/data/fastetcd FASTETCD_NAME=default FASTETCD_INITIAL_CLUSTER= \
    FASTETCD_INITIAL_CLUSTER_STATE=new > "$P/fastetcd/etc/kubernetes/static/fastetcd.env"
cp "$P/fastetcd/etc/kubernetes/static/fastetcd.json" "$P/bad/etc/kubernetes/static/fastetcd.json"
: > "$P/bad/etc/kubernetes/static/fastetcd.env"
# Every case's output also goes to $T/all, checked for "not found" at the end.
run() {
    env PATH="$SCRIPT_PATH" ${BB:+STATIC_POD_BUSYBOX="$BB"} STATIC_POD_PALLETS="$P" STATIC_POD_DIR="$D" "$@" 2>&1 | tee -a "$T/all"
    return "${PIPESTATUS[0]}"
}
fails=0; bad() { echo "   [FAIL] $*"; fails=$((fails + 1)); }

run STATIC_POD_ONCE=1 "${SH[@]}" deploy/node/static-pod.sh fastetcd fastetcd > "$T/out" 2>&1 || bad "default: exit $?: $(cat "$T/out")"
grep -q '"value": "/data/fastetcd"' "$D/fastetcd.json" || bad "default not filled in: $(cat "$D/fastetcd.json")"
grep -q 'FASTETCD_DATA_DIR=/data/fastetcd (default)' "$T/out" || bad "default not said: $(cat "$T/out")"
ls -A "$D" | grep -q '^\.' && bad "a temporary file was left: $(ls -A "$D")"
# The SNO defaults (#635): name default, no initial cluster (empty, allowed
# because its default is empty), state new. Valid JSON either way.
grep -q '"name": "FASTETCD_INITIAL_CLUSTER", "value": ""' "$D/fastetcd.json" || bad "empty initial cluster not placed: $(cat "$D/fastetcd.json")"
grep -q '"value": "new"' "$D/fastetcd.json" && grep -q '"name": "FASTETCD_NAME", "value": "default"' "$D/fastetcd.json" || bad "SNO membership defaults not placed"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$D/fastetcd.json" || bad "placed manifest is not JSON"

# A joining master (#635, stormcluster#21): all four from env.d.
run STATIC_POD_ONCE=1 FASTETCD_DATA_DIR=/data/fastetcd-2 FASTETCD_NAME=b2 \
    FASTETCD_INITIAL_CLUSTER=b1=https://10.0.0.1:2380,b2=https://10.0.0.2:2380 FASTETCD_INITIAL_CLUSTER_STATE=existing \
    "${SH[@]}" deploy/node/static-pod.sh fastetcd fastetcd > "$T/out" 2>&1 || bad "join: exit $?: $(cat "$T/out")"
for want in '"value": "/data/fastetcd-2"' '"value": "b2"' '"value": "b1=https://10.0.0.1:2380,b2=https://10.0.0.2:2380"' '"value": "existing"'; do
    grep -qF "$want" "$D/fastetcd.json" || bad "join: $want not placed: $(cat "$D/fastetcd.json")"
done
grep -q 'FASTETCD_INITIAL_CLUSTER_STATE=existing (env.d)' "$T/out" || bad "join: env.d source not said"
# IPv6 peer URLs need [ ] (#635).
run STATIC_POD_ONCE=1 FASTETCD_INITIAL_CLUSTER='b1=https://[fd00::1]:2380' "${SH[@]}" deploy/node/static-pod.sh fastetcd fastetcd > "$T/out" 2>&1 || bad "ipv6: exit $?: $(cat "$T/out")"
grep -qF '"value": "b1=https://[fd00::1]:2380"' "$D/fastetcd.json" || bad "ipv6 peer URL not placed: $(cat "$D/fastetcd.json")"
python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$D/fastetcd.json" || bad "ipv6: placed manifest is not JSON"

run STATIC_POD_ONCE=1 FASTETCD_DATA_DIR=/data/fastetcd-joined "${SH[@]}" deploy/node/static-pod.sh fastetcd fastetcd > "$T/out" 2>&1 || bad "env.d: exit $?"
grep -q '"value": "/data/fastetcd-joined"' "$D/fastetcd.json" || bad "env.d value not used: $(cat "$D/fastetcd.json")"

if run STATIC_POD_ONCE=1 FASTETCD_DATA_DIR='/x"|y' "${SH[@]}" deploy/node/static-pod.sh fastetcd fastetcd > "$T/out" 2>&1; then
    bad "a value with a quote was accepted"
fi
grep -q 'has a character a manifest value may not' "$T/out" || bad "no reason for the refused value: $(cat "$T/out")"
grep -q '"value": "/data/fastetcd-joined"' "$D/fastetcd.json" || bad "a refused value replaced the placed manifest"

if run STATIC_POD_ONCE=1 "${SH[@]}" deploy/node/static-pod.sh bad fastetcd > "$T/out" 2>&1; then
    bad "an unlisted placeholder was accepted"
fi
grep -q '@@FASTETCD_DATA_DIR@@.*left in the manifest' "$T/out" || bad "no reason for the unlisted placeholder: $(cat "$T/out")"

if run STATIC_POD_ONCE=1 "${SH[@]}" deploy/node/static-pod.sh old fastetcd > "$T/out" 2>&1; then
    bad "a golden with no manifest was accepted"
fi
grep -q 'predates static pods' "$T/out" || bad "no reason for the missing manifest: $(cat "$T/out")"

# The stormpump root's own copy wins (#1659, option A: stormcos's content in
# its root), so a member golden with no manifest (its recipe moved to its own
# repo) still gets its pod; the env.d defaults come from the root's .env.
R=$T/root; mkdir -p "$R/etc/kubernetes/static"
sed 's/"--data-dir"/"--data-dir-from-root"/' "$P/fastetcd/etc/kubernetes/static/fastetcd.json" > "$R/etc/kubernetes/static/fastetcd.json"
cp "$P/fastetcd/etc/kubernetes/static/fastetcd.env" "$R/etc/kubernetes/static/fastetcd.env"
run STATIC_POD_ONCE=1 STATIC_POD_ROOT="$R" "${SH[@]}" deploy/node/static-pod.sh fastetcd fastetcd > "$T/out" 2>&1 || bad "root copy: exit $?: $(cat "$T/out")"
grep -q -- '--data-dir-from-root' "$D/fastetcd.json" || bad "the root's copy did not win over the member golden's: $(cat "$D/fastetcd.json")"
grep -q '"value": "/data/fastetcd"' "$D/fastetcd.json" || bad "root copy: its .env default not placed"
grep -qF "placed $D/fastetcd.json from $R/etc/kubernetes/static/fastetcd.json" "$T/out" || bad "root copy: the log does not name the source: $(cat "$T/out")"
run STATIC_POD_ONCE=1 STATIC_POD_ROOT="$R" "${SH[@]}" deploy/node/static-pod.sh old fastetcd > "$T/out" 2>&1 || bad "root copy, member golden with none: exit $?: $(cat "$T/out")"
grep -q -- '--data-dir-from-root' "$D/fastetcd.json" || bad "root copy, member golden with none: not placed"

# As a task: placed, stays, and gone after SIGTERM.
rm -f "$D/fastetcd.json"
# Not through run(): a backgrounded function is a subshell, and $! would be
# its pid rather than the task's. env execs sh, so $! is the task.
env PATH="$SCRIPT_PATH" ${BB:+STATIC_POD_BUSYBOX="$BB"} STATIC_POD_PALLETS="$P" STATIC_POD_DIR="$D" "${SH[@]}" deploy/node/static-pod.sh fastetcd fastetcd > "$T/task" 2>&1 &
pid=$!
for _ in $(seq 50); do [ -f "$D/fastetcd.json" ] && break; sleep 0.1; done
[ -f "$D/fastetcd.json" ] || bad "the task did not place the manifest"
sleep 0.3; kill -0 "$pid" 2>/dev/null || bad "the task did not stay"
kill -TERM "$pid"; for _ in $(seq 50); do [ ! -e "$D/fastetcd.json" ] && break; sleep 0.1; done
[ ! -e "$D/fastetcd.json" ] || bad "stopping the task left the manifest for its whole wait"
kill -0 "$pid" 2>/dev/null || bad "the task did not stay after removing the manifest: a restart could race the kubelet (#803)"
wait "$pid" || bad "the task's stop exited $?"
[ ! -e "$D/fastetcd.json" ] || bad "stopping the task left the manifest"
grep -q 'removed' "$T/task" || bad "the stop was not said: $(cat "$T/task")"

# Every output, any case: a tool the script calls that is not there (#587).
if grep -h 'not found' "$T/all" "$T/task" 2>/dev/null; then bad "a tool the script calls is not there (#587)"; fi
[ "$fails" = 0 ] || { echo "FAIL: static-pod placer ($fails)"; exit 1; }
echo "PASS: static-pod placer (${SH[*]}): default, SNO membership, join from env.d, IPv6, env.d, refused value, unlisted placeholder, pre-switch golden, the root's own copy first (#1659), stop removes"
