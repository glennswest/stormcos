#!/usr/bin/env bash
# PB scale without the hardware (stormcos#92): a real stormblock engine with
# 160 emulated 256 TiB drives and a set of 1 PiB ones, driven over its API.
#
#   sc-build 'tools/pb-scale/run.sh'
#
# Builds stormblock at STORMBLOCK_REV (a commit with emulated drives,
# stormblock#208), starts it as the build user (no root, no ublk: the engine's
# userspace API is the whole surface used), and runs run.py against it. The
# emulated drives keep what is written in sparse chunk files under the job's
# own drive, so the engine's resident memory is its metadata, not the data.
#
#   COUNT=160 SIZE=256T     the shelf (owner, 2026-09-25: 160 x 256 TB in 4U)
#   COUNT=0 / PB_COUNT=0 / FS_ENGINE_SIZES=""   skip that engine
#   PB_COUNT=8              1 PiB drives
#   FS_ENGINE_SIZES="1T 16T 64T 256T"   in-core ext4 sizes on the fs engine (FS_CAP s each)
#   STORMBLOCK_REV=<sha>    which engine
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REV="${STORMBLOCK_REV:-08b6d72}"
W="${TMPDIR:-$HERE/../../tmp}/pb-scale"
rm -rf "$W"; mkdir -p "$W"

echo "== stormblock@$REV"
git clone -q https://github.com/glennswest/stormblock "$W/src"
git -C "$W/src" checkout -q "$REV"
t=$(date +%s)
( cd "$W/src" && cargo build --release --locked --bin stormblock 2>&1 | tail -n 3 )
echo "   built in $(( $(date +%s) - t )) s"
# sc-build points CARGO_TARGET_DIR at its own drive: ask cargo where it built.
TD=$(cd "$W/src" && cargo metadata --format-version 1 --no-deps | python3 -c 'import json,sys; print(json.load(sys.stdin)["target_directory"])')
BIN="$TD/release/stormblock"

engine() {   # engine <tag> <count> <size> <port> -> runs run.py against it
  local tag=$1 count=$2 size=$3 port=$4
  local d="$W/$tag"; mkdir -p "$d/data" "$d/backing"
  python3 - "$d" "$count" "$size" "$port" << 'PY'
import os, sys, secrets
d, n, size, port = sys.argv[1], int(sys.argv[2]), sys.argv[3], sys.argv[4]
tok, adm = secrets.token_hex(16), secrets.token_hex(16)
open(f"{d}/token", "w").write(tok); open(f"{d}/admin", "w").write(adm)
c = ["[management]", f'listen_addr = "127.0.0.1:{port}"', f'data_dir = "{d}/data"',
     f'api_token = "{tok}"', f'admin_token = "{adm}"', ""]
for i in range(n):
    c += ["[[drives]]", 'kind = "emulated"', f'size = "{size}"', f'name = "{d.rsplit("/",1)[1]}{i:03d}"',
          *([f'backing = "{d}/backing/{i:03d}"'] if os.environ.get("BACKING", "1") == "1" else []), ""]
open(f"{d}/config.toml", "w").write("\n".join(c))
PY
  python3 "$HERE/run.py" --bin "$BIN" --dir "$d" --port "$port" --count "$count" --size "$size" --tag "$tag"
}

# Ports are picked free: a build box runs other jobs, including an earlier run
# of this one whose engine may still be listening.
freeport() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

rc=0
# shelf: the owner's unit, on sparse files so a restart reopens it.
if [ "${COUNT:-160}" -gt 0 ]; then
  BACKING=1 FS_SIZES="${SHELF_FS:-64G 256G}" \
    engine shelf "${COUNT:-160}" "${SIZE:-256T}" "$(freeport)" || rc=1
fi
# fs: filesystems the size of drives, formatted in the engine. In memory:
# directory backing is too slow for it today (stormblock#300). Address space
# capped: the in-core formatter is mkfs-ext4 v3.0.0, ~18 GiB at 256 TiB.
if [ -n "${FS_ENGINE_SIZES-1T 16T 64T 256T}" ]; then
  ( ulimit -v $(( ${FS_MEM_GIB:-40} << 20 ))
    BACKING=0 ONLY_MKFS=1 MKFS_CAP=${FS_CAP:-900} FS_SIZES="${FS_ENGINE_SIZES-1T 16T 64T 256T}" \
      engine fs 2 256T "$(freeport)" ) || rc=1
fi
# pb: 1 PiB drives (ext4 at 1 PiB waits on stormblock#300 / mkfs.ext4.rs#14).
if [ "${PB_COUNT:-8}" -gt 0 ]; then
  BACKING=1 FS_SIZES="${PB_FS:-64G}" engine pb "${PB_COUNT:-8}" 1P "$(freeport)" || rc=1
fi
du -sh "$W"/*/backing 2>/dev/null | sed 's/^/   backing stored: /'
[ $rc = 0 ] && echo "PASS: pb-scale" || { echo "FAIL: pb-scale"; exit 1; }
