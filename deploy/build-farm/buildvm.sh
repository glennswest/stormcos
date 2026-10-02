#!/usr/bin/env bash
# A build-farm node's build VM (#144): the buildbox2 golden as a VM, with its
# build space on the blade's own drives.
#
#   deploy/build-farm/buildvm.sh <node-address>
#   DRY_RUN=1 deploy/build-farm/buildvm.sh <node-address>    # print, create nothing
#
# On the node it creates, once (a second run leaves what exists alone and
# reports it):
#   namespace  build-farm
#   claim      work       the stormblock class, WORK_SIZE. The class provisions
#                         on the node's data role, i.e. the blade's own drives,
#                         and the claim outlives the VM: a rebuilt VM gets the
#                         same /work back (checkouts, cargo's target dirs).
#   secret     buildbox2-cloudinit   the build key for `stormbuild`, /work in
#                         fstab, the hostname. Credentials never live in the golden.
#   VM         buildbox2  root: a CoW clone of GOLDEN; /work: the claim;
#                         bridged on BRIDGE with a MAC fixed per node, so the
#                         network's DHCP can hold a reservation for it.
#                         Size: the node's allocatable minus what its pods
#                         request, minus RESERVE_CORES / RESERVE_MEMORY for the node.
#
# env: GOLDEN        the root's golden (default buildbox2; the sealed name
#                    golden-buildbox2-<sha12> once buildbox2#2 lands)
#      BUILD_PUBKEY  public key file sc-build logs in with (required unless DRY_RUN)
#      WORK_SIZE     /work claim (default 400Gi)
#      RESERVE_CORES, RESERVE_MEMORY_MI   left to the node (default 2 and 4096)
#      CORES, MEMORY_MI   fixed size instead of the computed one
#      BRIDGE        host bridge (default stormbr0)
#      TOKEN         bearer token for the apiserver (none: anonymous, as sno today)
#      NODE_NAME     the node's name, instead of asking its apiserver (with
#                    CORES and MEMORY_MI, DRY_RUN needs no node at all)
#      DHCP_API      the network's microdns (http://<dns>:8080); prints the VM's lease
#
# docs/BUILD-FARM.md is the whole picture: what this does, what it waits on.
set -euo pipefail
NODE=${1:?node address}
API="https://$NODE:6443"
NS=build-farm
VM=buildbox2
GOLDEN=${GOLDEN:-buildbox2}
WORK_SIZE=${WORK_SIZE:-400Gi}
BRIDGE=${BRIDGE:-stormbr0}
RESERVE_CORES=${RESERVE_CORES:-2}
RESERVE_MEMORY_MI=${RESERVE_MEMORY_MI:-4096}
DRY_RUN=${DRY_RUN:-}
say() { echo "== $*" >&2; }
k() {
  local auth=()
  [ -n "${TOKEN:-}" ] && auth=(-H "Authorization: Bearer $TOKEN")
  curl -skf -m 30 -H 'Content-Type: application/json' "${auth[@]}" "$@"
}
# Create unless it exists. Never replaces: a running VM or a claim with a
# build cache in it is not something a re-run should touch.
ensure() {
  local path=$1 name=$2 body=$3
  if [ -n "$DRY_RUN" ]; then
    echo "$body" | python3 -m json.tool; return
  fi
  if k "$API$path/$name" >/dev/null 2>&1; then
    say "exists: $path/$name (left alone)"
  else
    k -X POST "$API$path" -d "$body" >/dev/null
    say "created: $path/$name"
  fi
}

say "node $NODE"
node=${NODE_NAME:-}
[ -n "$node" ] || node=$(k "$API/api/v1/nodes" | python3 -c 'import json,sys; i=json.load(sys.stdin)["items"]; print(i[0]["metadata"]["name"] if len(i)==1 else "")')
[ -n "$node" ] || { echo "expected exactly one node behind $API" >&2; exit 1; }

# The MAC: locally administered (52:54:00 is qemu's), the rest from the node's
# name, so the same blade always gets the same one and a DHCP reservation holds.
MAC=$(python3 -c 'import hashlib,sys; h=hashlib.sha256(sys.argv[1].encode()).hexdigest(); print("52:54:00:%s:%s:%s"%(h[0:2],h[2:4],h[4:6]))' "$node")

if [ -n "${CORES:-}" ] && [ -n "${MEMORY_MI:-}" ]; then
  cores=$CORES; mem_mi=$MEMORY_MI
else
  read -r cores mem_mi < <(
    { k "$API/api/v1/nodes/$node"; echo; k "$API/api/v1/pods"; } | python3 -c '
import json, sys
node_j, pods_j = [json.loads(l) for l in sys.stdin if l.strip()]
name = node_j["metadata"]["name"]
def cpu(v):   return float(v[:-1]) / 1000 if v.endswith("m") else float(v)
def mem_mi(v):
    for suf, f in (("Ki", 1/1024), ("Mi", 1), ("Gi", 1024), ("Ti", 1024*1024),
                   ("k", 1e3/2**20), ("M", 1e6/2**20), ("G", 1e9/2**20)):
        if v.endswith(suf): return float(v[:-len(suf)]) * f
    return float(v) / 2**20
a = node_j["status"]["allocatable"]
c, m = cpu(a["cpu"]), mem_mi(a["memory"])
for p in pods_j["items"]:
    if p["spec"].get("nodeName") != name or p.get("status", {}).get("phase") in ("Succeeded", "Failed"):
        continue
    for ct in p["spec"].get("containers", []):
        r = (ct.get("resources") or {}).get("requests") or {}
        c -= cpu(r.get("cpu", "0")); m -= mem_mi(r.get("memory", "0"))
print(int(c) - int(sys.argv[1]), int(m) - int(sys.argv[2]))
' "$RESERVE_CORES" "$RESERVE_MEMORY_MI")
fi
[ "$cores" -ge 1 ] && [ "$mem_mi" -ge 2048 ] || {
  echo "$node has too little left for a build VM: $cores core(s), ${mem_mi}Mi after the reserve" >&2; exit 1; }
say "$node: VM $VM, $cores cores, ${mem_mi}Mi, root from $GOLDEN, /work $WORK_SIZE, MAC $MAC"

if [ -n "$DRY_RUN" ]; then
  key="ssh-ed25519 AAAA...dry-run build-key"
else
  key=$(cat "${BUILD_PUBKEY:?set BUILD_PUBKEY to the public key sc-build logs in with}")
fi
UD=$(python3 - "$key" "buildbox2-$node" <<'PY'
import sys
key, host = sys.argv[1:3]
print(f"""#cloud-config
hostname: {host}
users:
  - default
  - name: stormbuild
    ssh_authorized_keys:
      - {key}
ssh_pwauth: false
growpart: {{mode: "off"}}
resize_rootfs: false
mounts:
  - [/dev/disk/by-id/virtio-work, /work, ext4, "defaults,nofail", "0", "2"]
runcmd:
  - [chown, "stormbuild:stormbuild", /work]""")
PY
)

ensure /api/v1/namespaces $NS "$(python3 -c 'import json; print(json.dumps({"apiVersion":"v1","kind":"Namespace","metadata":{"name":"build-farm","labels":{"storm.io/purpose":"build-farm"}}}))')"
ensure /api/v1/namespaces/$NS/persistentvolumeclaims work "$(python3 -c 'import json,sys; print(json.dumps({"apiVersion":"v1","kind":"PersistentVolumeClaim","metadata":{"name":"work"},"spec":{"storageClassName":"stormblock","accessModes":["ReadWriteOnce"],"resources":{"requests":{"storage":sys.argv[1]}}}}))' "$WORK_SIZE")"
ensure /api/v1/namespaces/$NS/secrets $VM-cloudinit "$(python3 -c 'import json,sys; print(json.dumps({"apiVersion":"v1","kind":"Secret","metadata":{"name":"buildbox2-cloudinit"},"stringData":{"userdata":sys.argv[1]}}))' "$UD")"
ensure /apis/kubevirt.io/v1/namespaces/$NS/virtualmachines $VM "$(python3 - "$VM" "$GOLDEN" "$BRIDGE" "$cores" "$mem_mi" "$MAC" <<'PY'
import json, sys
vm, golden, br, cores, mem, mac = sys.argv[1:7]
print(json.dumps({"apiVersion": "kubevirt.io/v1", "kind": "VirtualMachine",
  "metadata": {"name": vm, "labels": {"storm.io/purpose": "build-farm"}},
  "spec": {"running": True, "template": {
    "metadata": {"annotations": {"storm.io/bridge": br}},
    "spec": {
      "domain": {"cpu": {"cores": int(cores)}, "memory": {"guest": f"{mem}Mi"},
                 "firmware": {"bootloader": {"efi": {"secureBoot": False}}},
                 "devices": {"autoattachGraphicsDevice": False,
                             "disks": [{"name": "root", "disk": {"bus": "virtio"}},
                                       {"name": "seed", "disk": {"bus": "virtio"}},
                                       {"name": "work", "disk": {"bus": "virtio"}}],
                             "interfaces": [{"name": "default", "macAddress": mac}]}},
      "networks": [{"name": "default", "pod": {}}],
      "volumes": [{"name": "root", "dataVolume": {"name": golden}},
                  {"name": "seed", "cloudInitNoCloud": {"userDataSecretRef": {"name": vm + "-cloudinit"}}},
                  {"name": "work", "persistentVolumeClaim": {"claimName": "work"}}]}}}}))
PY
)"
[ -n "$DRY_RUN" ] && exit 0

say "state"
k "$API/apis/kubevirt.io/v1/namespaces/$NS/virtualmachineinstances/$VM" 2>/dev/null \
  | python3 -c 'import json,sys; s=json.load(sys.stdin).get("status",{}); print("phase", s.get("phase"), "interfaces", s.get("interfaces"))' >&2 \
  || say "no VMI yet (the golden may still be arriving on the node)"
if [ -n "${DHCP_API:-}" ]; then
  curl -sf "$DHCP_API/api/v1/leases" | python3 -c 'import json,sys; m=sys.argv[1]; d=json.load(sys.stdin); d=d if isinstance(d,list) else d.get("leases",[]); print(next((l["ip_addr"] for l in d if l.get("mac_addr","").lower()==m), "no lease yet for "+m))' "$MAC" >&2
fi
