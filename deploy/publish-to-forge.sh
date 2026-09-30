#!/bin/bash
# Publish a finished build's assets to a storm registry — forge.g16.lo by
# default — and ask that registry's engine to assemble the disk image there.
#
# dev builds; forge keeps. Every golden, the kernel, the initramfs and the
# ESP become content-addressed blobs on the registry, each [[pallet]] in
# image.toml becomes a pallet artifact whose members reference those blobs,
# and the image is assembled by the *registry's* stormblock engine
# (`POST /v1/images/build`) onto its own storage — so the build box keeps
# nothing that matters and the registry can answer "what is this image made
# of" from its manifests alone.
#
# The pallet definitions are GENERATED from image.toml rather than written
# here a second time: two copies of what a pallet contains is how they
# drift, and the drift ships.
#
# Known gap, filed as stormblock-registry#28: the composed server-side spec
# cannot yet pre-clone goldens into the slab, so the image forge assembles
# is complete in pallets but boots only once that lands. The assets
# themselves — every pallet, every member — are complete and verified on
# the registry today, which is what makes them replicable (registry#27).
#
# Usage:
#   deploy/publish-to-forge.sh [build-root]
# Env:
#   FORGE          registry base URL   (default http://forge.g16.lo:5100)
#   FORGE_OUT      image path on the registry node
#                                     (default /data/images/<name>.img)
#   PUBLISH_IMAGE  0 to push assets only and skip the image build
set -euo pipefail

FORGE="${FORGE:-http://forge.g16.lo:5100}"
ROOT="${1:-${STORM_BUILD_ROOT:-/build/stormpump}}"
SPEC_FILE="${SPEC_FILE:-$ROOT/image.toml}"

# The registry must be there and ready before anything is hashed: a 40 GB
# upload that fails at the end because the registry was never up is an hour
# nobody gets back.
ready=$(curl -s --max-time 5 "$FORGE/readyz" | grep -c '"ready":true' || true)
if [ "$ready" != "1" ]; then
    echo "publish: $FORGE is not ready (readyz did not say ready:true)" >&2
    exit 1
fi

# The ESP travels as a FAT image artifact (EspSource::Artifact): built once
# here, pushed once, referenced forever — the registry engine reads the blob
# as a file with no unpacking. mkfs.vfat + a loop mount, because that is
# what an ESP is.
ESP_IMG="$ROOT/build/esp.fat"
if [ -d "$ROOT/build/esp" ]; then
    rm -f "$ESP_IMG"
    truncate -s 64M "$ESP_IMG"
    # FAT16 at 4K sectors, as compose-release.py makes it (#188).
    mkfs.vfat -F 16 -S 4096 -s 1 -n EFI "$ESP_IMG" >/dev/null
    MNT=$(mktemp -d)
    mount -o loop "$ESP_IMG" "$MNT"
    trap 'umount "$MNT" 2>/dev/null || true; rmdir "$MNT" 2>/dev/null || true' EXIT
    cp -r "$ROOT/build/esp/." "$MNT/"
    umount "$MNT"; rmdir "$MNT"; trap - EXIT
fi

python3 - "$SPEC_FILE" "$ROOT" "$FORGE" "$ESP_IMG" << 'PY'
import hashlib, json, pathlib, subprocess, sys, tomllib, urllib.request

spec_file, root, forge, esp_img = sys.argv[1:5]
spec = tomllib.load(open(spec_file, "rb"))
root = pathlib.Path(root)

# The engine's token, found as stormblock's CLI finds it (stormblock#107,
# stormcos#89; compose-release.py's engine_token). Sent to the engine only,
# never to the registry.
def engine_token():
    import os
    t = os.environ.get("STORMBLOCK_API_TOKEN", "").strip()
    for p in ([] if t else [os.environ.get("STORMBLOCK_TOKEN_FILE"),
              "/etc/stormblock/api_token", "/var/lib/stormblock/api_token"]):
        try:
            t = open(p).read().strip() if p else ""
        except OSError:
            t = ""
        if t:
            break
    return t or None
TOKEN = engine_token()

def http(method, url, data=None, ctype="application/json", auth=False):
    req = urllib.request.Request(url, method=method, data=data)
    if data is not None:
        req.add_header("Content-Type", ctype)
    if auth and TOKEN:
        req.add_header("Authorization", f"Bearer {TOKEN}")
    with urllib.request.urlopen(req, timeout=600) as r:
        return r.status, r.read()

def head_ok(url):
    try:
        req = urllib.request.Request(url, method="HEAD")
        with urllib.request.urlopen(req, timeout=30) as r:
            return r.status == 200
    except Exception:
        return False

def push_blob(repo, path):
    """Monolithic OCI push; digest-addressed, so re-pushing is a no-op."""
    p = pathlib.Path(path)
    h = hashlib.sha256()
    with open(p, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 22), b""):
            h.update(chunk)
    digest, size = f"sha256:{h.hexdigest()}", p.stat().st_size
    if not head_ok(f"{forge}/v2/{repo}/blobs/{digest}"):
        # urllib holds uploads in memory; a multi-GB golden goes via curl.
        subprocess.run(
            ["curl", "-sf", "-X", "POST",
             f"{forge}/v2/{repo}/blobs/uploads/?digest={digest}",
             "-H", "Content-Type: application/octet-stream",
             "--data-binary", f"@{p}"],
            check=True)
    return digest, size

def push_artifact(repo, tag, blob_digest, blob_size, media):
    """A single-blob artifact: what EspSource::Artifact resolves."""
    cfg = json.dumps({}).encode()
    cfg_digest = "sha256:" + hashlib.sha256(cfg).hexdigest()
    if not head_ok(f"{forge}/v2/{repo}/blobs/{cfg_digest}"):
        http("POST", f"{forge}/v2/{repo}/blobs/uploads/?digest={cfg_digest}",
             cfg, "application/octet-stream")
    manifest = json.dumps({
        "schemaVersion": 2,
        "mediaType": "application/vnd.oci.image.manifest.v1+json",
        "config": {"mediaType": "application/vnd.oci.empty.v1+json",
                   "digest": cfg_digest, "size": len(cfg)},
        "layers": [{"mediaType": media, "digest": blob_digest,
                    "size": blob_size}],
    }).encode()
    http("PUT", f"{forge}/v2/{repo}/manifests/{tag}", manifest,
         "application/vnd.oci.image.manifest.v1+json")

pallet_refs = []
for pallet in spec.get("pallet", []):
    name, kind = pallet["name"], pallet["kind"]
    label = pallet.get("version_label", "latest")
    repo = f"stormcos/{name}"
    members = []
    for m in pallet.get("members", []):
        entry = {"name": m["name"], "role": m["role"],
                 "kind": m.get("kind")}
        if "text" in m:
            entry["source"] = {"source": "inline", "text": m["text"]}
        else:
            f = root / m["file"]
            digest, size = push_blob(repo, f)
            entry["source"] = {"source": "blob", "digest": digest,
                               "size": size}
            print(f"   {name}/{m['name']}: {digest[:19]}… "
                  f"({size >> 20} MB)")
        members.append(entry)
    body = json.dumps({
        "repository": repo,
        "reference": label,
        "spec": {"name": name, "product": "stormcos", "kind": kind,
                 "version_label": label, "members": members},
    }).encode()
    status, out = http("POST", f"{forge}/v1/pallets/artifacts", body)
    print(f"   pallet {repo}:{label} pushed ({status})")
    pallet_refs.append(f"{repo}:{label}")

esp_ref = None
if pathlib.Path(esp_img).exists():
    d, s = push_blob("stormcos/esp", esp_img)
    push_artifact("stormcos/esp", "latest", d, s,
                  "application/vnd.storm.esp.fat")
    esp_ref = "stormcos/esp:latest"
    print(f"   esp: {d[:19]}… ({s >> 20} MB)")

import os
if os.environ.get("PUBLISH_IMAGE", "1") == "0":
    print("publish: assets pushed; image build skipped (PUBLISH_IMAGE=0)")
    sys.exit(0)

name = spec.get("name", "stormcos")

# The image is built into an allocated volume on the registry's own engine,
# not a file: a stormblock volume is thin, CoW, cloneable and replicable by
# the same machinery as every golden — a file under /data is none of those.
# FORGE_OUT overrides with a literal path for debugging.
out_path = os.environ.get("FORGE_OUT", "")
engine = os.environ.get("FORGE_ENGINE", forge.rsplit(":", 1)[0] + ":9090")
detach = None
if not out_path:
    size = spec.get("size", "32G")
    vol_name = f"{name}-image"
    # Idempotent: a volume of this name from an earlier publish is reused —
    # the build overwrites its contents, which is what a rebuild means.
    status, out = http("GET", f"{engine}/api/v1/volumes", auth=True)
    vols = json.loads(out).get("items", [])
    vol = next((v for v in vols if v.get("name") == vol_name), None)
    if vol is None:
        status, out = http("POST", f"{engine}/api/v1/volumes",
                           json.dumps({"name": vol_name, "size": size,
                                       "redundancy": "none"}).encode(), auth=True)
        vol = json.loads(out)
    vid = vol["id"]
    status, out = http("POST", f"{engine}/api/v1/volumes/{vid}/attach",
                       json.dumps({"transport": "ublk"}).encode(), auth=True)
    att = json.loads(out)
    out_path = att.get("device") or att.get("device_path") or ""
    if not out_path:
        print(f"publish: attach returned no device: {att}", file=sys.stderr)
        sys.exit(1)
    detach = f"{engine}/api/v1/volumes/{vid}/attach"
    print(f"   image volume {vol_name} ({size}) at {out_path}")

req = {"name": name, "format": "raw", "out": out_path,
       "pallets": [{"reference": r} for r in pallet_refs],
       "include_slab": True, "spec_out": f"/data/images/{name}.spec.toml"}
if esp_ref:
    req["esp"] = {"esp_source": "artifact", "reference": esp_ref,
                  "size": spec.get("esp", {}).get("size", "64M"),
                  "label": spec.get("esp", {}).get("label", "EFI")}
try:
    status, out = http("POST", f"{forge}/v1/images/build",
                       json.dumps(req).encode())
    outcome = json.loads(out)
    print(f"   image built on the registry: {outcome.get('out')} "
          f"({outcome.get('format')})")
    for s in outcome.get("sources", []):
        print(f"     {s}")
finally:
    # The export was only for the build; the volume keeps the bytes. A
    # detach that fails is reported and not fatal — the image is built.
    if detach:
        try:
            http("DELETE", detach, auth=True)
        except Exception as e:
            print(f"   warning: could not detach the image volume: {e}")
PY
echo "publish: done — $FORGE"
