#!/usr/bin/env bash
# The cloud-hypervisor member (#447): upstream's static release binary, as
# pinned in deploy/upstream-pins.txt, and nothing else.
#
#   deploy/members/cloud-hypervisor.sh <out-dir> [cache-dir]
#
# Writes <out-dir>/cloud-hypervisor (0755) and <out-dir>/.provenance, one line:
#   cloud-hypervisor@<commit> (<tag>, <asset> sha256 <sha256>, <notes-url>)
# Exit 1, writing nothing, if the asset cannot be fetched or its sha256 is not
# the pinned one. Not built from source (owner, 2026-10-08): upstream's static
# build is what was tested in a release, and the trace is binary -> this
# script's commit -> upstream's release (tag, commit, asset sha256).
set -euo pipefail
out=${1:?usage: $0 <out-dir> [cache-dir]}
cache=${2:-${TMPDIR:-/tmp}}
pins="$(dirname "$0")/../upstream-pins.txt"
read -r tag commit url sha notes <<< "$(awk '!/^#/ && $1 == "cloud-hypervisor" { print $2, $3, $4, $5, $6 }' "$pins")"
[ -n "$sha" ] || { echo "cloud-hypervisor: not pinned in $pins" >&2; exit 1; }
f="$cache/cloud-hypervisor-static-$sha"
if [ ! -s "$f" ] || [ "$(sha256sum "$f" | cut -d' ' -f1)" != "$sha" ]; then
    curl -fsSL -o "$f.part" "$url" || { echo "cloud-hypervisor: cannot fetch $url" >&2; exit 1; }
    mv "$f.part" "$f"
fi
got=$(sha256sum "$f" | cut -d' ' -f1)
if [ "$got" != "$sha" ]; then
    echo "cloud-hypervisor: $url is sha256 $got, pinned $sha — refusing it" >&2
    rm -f "$f"; exit 1
fi
mkdir -p "$out"
install -m 755 "$f" "$out/cloud-hypervisor"
printf 'cloud-hypervisor@%s (%s, %s sha256 %s, %s)\n' "$commit" "$tag" "${url##*/}" "$sha" "$notes" > "$out/.provenance"
echo "cloud-hypervisor $tag ($commit): ${url##*/} sha256 $sha"
