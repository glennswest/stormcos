#!/usr/bin/env bash
# deploy/build-farm/buildvm.sh, offline (#144): the objects a build-farm node
# gets, checked without a node. sc-build 'deploy/test/build-farm.sh'
set -euo pipefail
cd "$(dirname "$0")/../.."
fail() { echo "FAIL: $*" >&2; exit 1; }
out=$(NODE_NAME=server1 CORES=30 MEMORY_MI=120000 WORK_SIZE=800Gi GOLDEN=golden-buildbox2-0123456789ab \
      DRY_RUN=1 deploy/build-farm/buildvm.sh 192.0.2.1 2>/dev/null) || fail "dry run exited $?"
python3 - "$out" <<'PY' || exit 1
import json, sys
t, dec, objs = sys.argv[1], json.JSONDecoder(), []
while t.strip():
    t = t.lstrip(); o, n = dec.raw_decode(t); objs.append(o); t = t[n:]
def fail(m): print("FAIL:", m, file=sys.stderr); sys.exit(1)
kinds = [(o["kind"], o["metadata"]["name"]) for o in objs]
want = [("Namespace", "build-farm"), ("PersistentVolumeClaim", "work"),
        ("Secret", "buildbox2-cloudinit"), ("VirtualMachine", "buildbox2")]
kinds == want or fail(f"objects {kinds}, want {want}")
pvc, sec, vm = objs[1], objs[2], objs[3]
pvc["spec"]["storageClassName"] == "stormblock" or fail("/work is not a stormblock claim (the blade's drives)")
pvc["spec"]["resources"]["requests"]["storage"] == "800Gi" or fail("WORK_SIZE not applied")
ud = sec["stringData"]["userdata"]
ud.startswith("#cloud-config\n") or fail("userdata is not cloud-config")
"/dev/disk/by-id/virtio-work, /work" in ud or fail("/work not mounted from the work disk")
"name: stormbuild" in ud or fail("no build key for stormbuild")
t = vm["spec"]["template"]["spec"]
t["domain"]["cpu"]["cores"] == 30 and t["domain"]["memory"]["guest"] == "120000Mi" or fail("size not applied")
vols = {v["name"]: v for v in t["volumes"]}
vols["root"]["dataVolume"]["name"] == "golden-buildbox2-0123456789ab" or fail("root is not the golden")
vols["work"]["persistentVolumeClaim"]["claimName"] == "work" or fail("work disk is not the claim")
mac = t["domain"]["devices"]["interfaces"][0]["macAddress"]
mac.startswith("52:54:00:") or fail(f"MAC {mac}")
print("ok: 4 objects; /work a stormblock claim; root", vols["root"]["dataVolume"]["name"], "; MAC", mac)
PY
# The MAC is the node's, every time: a DHCP reservation depends on it.
m1=$(NODE_NAME=server1 CORES=2 MEMORY_MI=4096 DRY_RUN=1 deploy/build-farm/buildvm.sh x 2>&1 >/dev/null | grep -o 'MAC .*')
m2=$(NODE_NAME=server1 CORES=4 MEMORY_MI=8192 DRY_RUN=1 deploy/build-farm/buildvm.sh y 2>&1 >/dev/null | grep -o 'MAC .*')
m3=$(NODE_NAME=server2 CORES=2 MEMORY_MI=4096 DRY_RUN=1 deploy/build-farm/buildvm.sh x 2>&1 >/dev/null | grep -o 'MAC .*')
[ "$m1" = "$m2" ] || fail "MAC not stable per node: $m1 vs $m2"
[ "$m1" != "$m3" ] || fail "two nodes share $m1"
# Too small a node is refused, not given a VM that cannot schedule.
if NODE_NAME=tiny CORES=0 MEMORY_MI=1024 DRY_RUN=1 deploy/build-farm/buildvm.sh x >/dev/null 2>&1; then
  fail "a node with no room was not refused"
fi
echo "PASS: build-farm"
