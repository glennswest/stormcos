#!/usr/bin/env bash
# The cloud-hypervisor member (#447): upstream's static release binary and its
# UEFI firmware, CLOUDHV.fd (#930), each as pinned in deploy/upstream-pins.txt,
# and nothing else.
#
#   deploy/members/cloud-hypervisor.sh <out-dir> [cache-dir]
#
# Writes <out-dir>/cloud-hypervisor (0755), <out-dir>/CLOUDHV.fd (0644) and
# <out-dir>/.provenance, a line each:
#   <name>@<commit> (<tag>, <asset> sha256 <sha256>, <notes-url>)
# Exit 1, writing nothing, if an asset cannot be fetched or its sha256 is not
# the pinned one. Not built from source (owner, 2026-10-08): upstream's static
# build is what was tested in a release, and the trace is binary -> this
# script's commit -> upstream's release (tag, commit, asset sha256).
set -euo pipefail
out=${1:?usage: $0 <out-dir> [cache-dir]}
cache=${2:-${TMPDIR:-/tmp}}
pins="$(dirname "$0")/../upstream-pins.txt"
# fetch <pin name>: the pinned asset into the cache, its sha256 checked. Sets
# f (the cached file) and tag commit url sha notes from its pin line.
fetch() {
    read -r tag commit url sha notes <<< "$(awk -v n="$1" '!/^#/ && $1 == n { print $2, $3, $4, $5, $6 }' "$pins")"
    [ -n "$sha" ] || { echo "$1: not pinned in $pins" >&2; return 1; }
    f="$cache/$1-$sha"
    if [ ! -s "$f" ] || [ "$(sha256sum "$f" | cut -d' ' -f1)" != "$sha" ]; then
        curl -fsSL -o "$f.part" "$url" || { echo "$1: cannot fetch $url" >&2; return 1; }
        mv "$f.part" "$f"
    fi
    got=$(sha256sum "$f" | cut -d' ' -f1)
    if [ "$got" != "$sha" ]; then
        echo "$1: $url is sha256 $got, pinned $sha — refusing it" >&2
        rm -f "$f"; return 1
    fi
}
fetch cloud-hypervisor; bin=$f; bin_line=$(printf 'cloud-hypervisor@%s (%s, %s sha256 %s, %s)' "$commit" "$tag" "${url##*/}" "$sha" "$notes")
echo "cloud-hypervisor $tag ($commit): ${url##*/} sha256 $sha"
fetch cloud-hypervisor-firmware; fw=$f; fw_line=$(printf 'cloud-hypervisor-firmware@%s (%s, %s sha256 %s, %s)' "$commit" "$tag" "${url##*/}" "$sha" "$notes")
echo "cloud-hypervisor firmware $tag ($commit): ${url##*/} sha256 $sha"
mkdir -p "$out"
install -m 755 "$bin" "$out/cloud-hypervisor"
install -m 644 "$fw" "$out/CLOUDHV.fd"
printf '%s\n%s\n' "$bin_line" "$fw_line" > "$out/.provenance"
