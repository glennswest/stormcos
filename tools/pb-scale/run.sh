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
#   FS_ENGINE_SIZES="1T 16T 64T"   in-core ext4 sizes on the fs engine (FS_CAP s each)
#   FS_BACKING=1            the fs engine's drives on directories, not memory (1 PiB, #93)
#   FS_DRIVE=256T           the fs engine's two in-memory drives (1P for a 1 PiB filesystem;
#                           a template's size is 1024T, the fstemplates API takes no P)
#   SHELF_FS=64G SHELF_CAP=300   the shelf's template sizes and cap (s) each
#   ENGINE_S=2400 PARALLEL=0   each engine's budget; PARALLEL=1 runs them side by side
#   STORMBLOCK_REV=<sha>    which engine
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REV="${STORMBLOCK_REV:-be07ea3}"   # v23.2.0 (#93, 2026-10-29): has #300 (mkfs-ext4 v4.1.1), #308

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
  exec python3 "$HERE/run.py" --bin "$BIN" --dir "$d" --port "$port" --count "$count" --size "$size" --tag "$tag"
}

# Ports are picked free: a build box runs other jobs, including an earlier run
# of this one whose engine may still be listening.
freeport() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }

# One engine, run by the parent below under `timeout` (PB_ONE="<tag> <count>
# <size>", with W and BIN from the parent): a shell function cannot be timed.
if [ -n "${PB_ONE:-}" ]; then
  # shellcheck disable=SC2086
  set -- $PB_ONE
  engine "$1" "$2" "$3" "$(freeport)"
  exit
fi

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
export W BIN

# Each engine into its own log, printed in order at the end, each with a budget
# (ENGINE_S), so a slow one is reported as over it rather than the whole job
# being killed by sc-build's hour with nothing said (stormcos#319: the shelf sat
# 50 min on a 256G template). One after another by default: side by side
# (PARALLEL=1) the shelf's 64G template went from 4.4 s to over 300 s, since
# the engines share the build drive and directory backing stalls under load
# (stormblock#300). In order the run is ~40 min, most of it the shelf's restart
# (22 min for 160 slabs, stormblock#307).
ENGINE_S="${ENGINE_S:-2400}"
pids=(); tags=()
run_engine() {   # run_engine <tag> <env and command...>: in the background, into $W/<tag>.log
  local tag=$1; shift
  if [ "${PARALLEL:-0}" = 1 ]; then
    ( "$@" > "$W/$tag.log" 2>&1; echo "exit=$?" >> "$W/$tag.log" ) &
    pids+=($!)
  else
    echo "== $tag running ($(date +%T))"
    ( "$@" > "$W/$tag.log" 2>&1; echo "exit=$?" >> "$W/$tag.log" ) || true
    pids+=("")
  fi
  tags+=("$tag")
}
# shelf: the owner's unit, on sparse files so a restart reopens it. 64G only:
# larger filesystems on directory-backed drives are too slow today
# (stormblock#300); the fs engine formats them in memory.
if [ "${COUNT:-160}" -gt 0 ]; then
  run_engine shelf env BACKING=1 FS_SIZES="${SHELF_FS:-64G}" MKFS_CAP="${SHELF_CAP:-300}" \
    PB_ONE="shelf ${COUNT:-160} ${SIZE:-256T}" timeout "$ENGINE_S" "$0"
fi
# fs: filesystems the size of drives, formatted in the engine, in memory.
# Address space capped. To 64T by default, which keeps the run inside the hour;
# since stormblock#300 (mkfs-ext4 v4.1.1) 256T and 1 PiB fit too, run on their
# own: FS_DRIVE=1P FS_ENGINE_SIZES="256T 1024T" FS_CAP=1500 COUNT=0 PB_COUNT=0,
# with SC_BUILD_LARGE=1 (#93). In memory by default; 1 PiB does not fit 16 GB
# that way (killed, #93), so FS_BACKING=1 puts the two drives on directories.
if [ -n "${FS_ENGINE_SIZES-1T 16T 64T}" ]; then
  run_engine fs bash -c 'ulimit -v "$1"; shift; exec "$@"' _ $(( ${FS_MEM_GIB:-40} << 20 )) \
    env BACKING="${FS_BACKING:-0}" ONLY_MKFS=1 MKFS_CAP="${FS_CAP:-600}" FS_SIZES="${FS_ENGINE_SIZES-1T 16T 64T}" \
    PB_ONE="fs 2 ${FS_DRIVE:-256T}" timeout "$ENGINE_S" "$0"
fi
# pb: 1 PiB drives (ext4 at 1 PiB: the fs engine with FS_DRIVE=1P, above).
if [ "${PB_COUNT:-8}" -gt 0 ]; then
  run_engine pb env BACKING=1 FS_SIZES="${PB_FS:-64G}" \
    PB_ONE="pb ${PB_COUNT:-8} 1P" timeout "$ENGINE_S" "$0"
fi
rc=0
for i in "${!pids[@]}"; do
  [ -n "${pids[$i]}" ] && { wait "${pids[$i]}" || true; }
  echo; echo "######## ${tags[$i]}"
  cat "$W/${tags[$i]}.log"
  if ! grep -q '^exit=0$' "$W/${tags[$i]}.log"; then
    rc=1
    grep -q '^exit=124$' "$W/${tags[$i]}.log" && echo "   ${tags[$i]}: over its ${ENGINE_S} s budget"
  fi
done
du -sh "$W"/*/backing 2>/dev/null | sed 's/^/   backing stored: /'
[ $rc = 0 ] && echo "PASS: pb-scale" || { echo "FAIL: pb-scale"; exit 1; }
