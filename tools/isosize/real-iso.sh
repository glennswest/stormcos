#!/usr/bin/env bash
# The real thing (stormcos#817): build stormdist at STORMDIST_REV, read a
# release's members from forge, make full and diff ISOs with both flavours, and
# say what each file weighs. measure.py's chunk counts are the model; this is
# the proof, with the ISO's own overhead in it. On a build VM:
#
#   sc-build tools/isosize/real-iso.sh
#
# The signing key is thrown away with the job: these ISOs are measured and
# deleted, never published. Each make writes a whole ISO, so this needs about
# 30 GiB on the job's drive. Nothing here writes to forge.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
REV="${STORMDIST_REV:-main}"
W="${TMPDIR:?sc-build scratch required}/iso"
mkdir -p "$W/out"
export TMPDIR="$W"   # stormdist's staging

df -h "$W" | tail -1
git clone -q https://github.com/glennswest/stormdist.git "$W/stormdist"
git -C "$W/stormdist" checkout -q "$REV"
echo "stormdist $(git -C "$W/stormdist" rev-parse --short HEAD)"
cargo build --locked --release --manifest-path "$W/stormdist/Cargo.toml"
BIN="${CARGO_TARGET_DIR:-$W/stormdist/target}/release/stormdist"

openssl genpkey -algorithm ed25519 -outform DER -out "$W/key.der"
tail -c 32 "$W/key.der" > "$W/release.key"
openssl pkey -inform DER -in "$W/key.der" -pubout -outform DER | tail -c 32 > "$W/release.pub"

M=(python3 "$HERE/measure.py")
"${M[@]}" fetch "$HERE/members.json" --work "$W/m" --jobs 4 | tail -1

size() { stat -c '%s' "$1" | awk -v n="$1" '{printf "%-34s %14d bytes %10.1f MiB %7.2f GiB\n", n, $1, $1/1048576, $1/1073741824}'; }
make_iso() {  # make_iso <release> <mode>
  local r; r=$("${M[@]}" recipe "$HERE/members.json" "$1" --mode "$2" --work "$W/m")
  local t0=$SECONDS
  "$BIN" make "$r" "$W/out/$1-$2.iso" --signing-key "$W/release.key"
  ( cd "$W/out"; size "$1-$2.iso" ); echo "  made in $((SECONDS - t0)) s"
}

make_iso 12.58 alloc
"$BIN" verify "$W/out/12.58-alloc.iso" --public-key "$W/release.pub"
for fl in cilium flowsdn; do
  t0=$SECONDS
  "$BIN" install "$W/out/12.58-alloc.iso" "$W/staged-$fl" --flavour "$fl" --public-key "$W/release.pub"
  echo "install $fl: device hashes checked, $((SECONDS - t0)) s; staged $(du -sm "$W/staged-$fl"/ | cut -f1) MiB"
  rm -rf "$W/staged-$fl"* 
done
t0=$SECONDS; zstd -q -3 -T0 "$W/out/12.58-alloc.iso" -o "$W/out/12.58-alloc.iso.zst"
( cd "$W/out"; size 12.58-alloc.iso.zst ); echo "  whole-file zstd -3, $((SECONDS - t0)) s"; rm -f "$W/out/12.58-alloc.iso.zst"

make_iso 12.58 whole; rm -f "$W/out/12.58-whole.iso"
for y in 12.58.3 12.58.4 12.58.5 12.61; do
  make_iso "$y" alloc
  "$BIN" diff "$W/out/12.58-alloc.iso" "$W/out/$y-alloc.iso" "$W/out/12.58-to-$y.iso" --public-key "$W/release.pub" --signing-key "$W/release.key"
  ( cd "$W/out"; size "12.58-to-$y.iso" )
  "$BIN" verify "$W/out/12.58-to-$y.iso" --base "$W/out/12.58-alloc.iso" --public-key "$W/release.pub"
done
