#!/usr/bin/env bash
# The cni-plugins member (#495): the standard CNI plugins (bridge, macvlan,
# ipvlan, vlan, host-local, static, dhcp, tuning and the rest), upstream's
# static Linux amd64 release, as pinned in deploy/upstream-pins.txt.
#
#   deploy/members/cni-plugins.sh <out-dir> [cache-dir]
#
# Writes <out-dir>/bin/<plugin> (0755), <out-dir>/LICENSE and
# <out-dir>/.provenance, one line:
#   cni-plugins@<commit> (<tag>, <asset> sha256 <sha256>, <notes-url>)
# Exit 1, writing nothing, if the asset cannot be fetched or its sha256 is not
# the pinned one, or if a plugin in it is not statically linked (the node's
# root has no libc for it). Stripped after the check (#825). Not built from source (#447): the trace is the
# binaries -> this script's commit -> upstream's release.
set -euo pipefail
out=${1:?usage: $0 <out-dir> [cache-dir]}
cache=${2:-${TMPDIR:-/tmp}}
pins="$(dirname "$0")/../upstream-pins.txt"
read -r tag commit url sha notes <<< "$(awk '!/^#/ && $1 == "cni-plugins" { print $2, $3, $4, $5, $6 }' "$pins")"
[ -n "$sha" ] || { echo "cni-plugins: not pinned in $pins" >&2; exit 1; }
f="$cache/cni-plugins-$sha.tgz"
if [ ! -s "$f" ] || [ "$(sha256sum "$f" | cut -d' ' -f1)" != "$sha" ]; then
    curl -fsSL -o "$f.part" "$url" || { echo "cni-plugins: cannot fetch $url" >&2; exit 1; }
    mv "$f.part" "$f"
fi
got=$(sha256sum "$f" | cut -d' ' -f1)
if [ "$got" != "$sha" ]; then
    echo "cni-plugins: $url is sha256 $got, pinned $sha — refusing it" >&2
    rm -f "$f"; exit 1
fi
x=$(mktemp -d "$cache/cni-plugins.XXXXXX")
trap 'rm -rf "$x"' EXIT
tar -xzf "$f" -C "$x"
n=0
for p in "$x"/*; do
    b=${p##*/}
    case "$b" in LICENSE|README.md) continue ;; esac
    if file "$p" | grep -q 'dynamically linked'; then
        echo "cni-plugins: $b is dynamically linked — refusing the release" >&2; exit 1
    fi
    n=$((n + 1))
done
mkdir -p "$out/bin"
for p in "$x"/*; do
    b=${p##*/}
    case "$b" in LICENSE) install -m 644 "$p" "$out/LICENSE" ;; README.md) ;; *) install -m 755 "$p" "$out/bin/$b" ;; esac
done
# Stripped (#825): upstream's static Go plugins keep their symbol tables and
# DWARF, 30 MiB of 94 that nothing on a node reads (Go's runtime uses its own
# pclntab, so panics still name functions). After the tgz's sha256 is checked,
# so the trace stays the pinned release; the provenance says it was stripped.
command -v strip > /dev/null || { echo "cni-plugins: no strip (binutils) on this build box" >&2; exit 1; }
before=$(du -sb "$out/bin" | cut -f1)
strip --strip-all "$out"/bin/*
after=$(du -sb "$out/bin" | cut -f1)
sv=$(strip --version | head -1 | awk '{print $NF}')
printf 'cni-plugins@%s (%s, %s sha256 %s, %s; stripped: strip --strip-all, binutils %s)\n' "$commit" "$tag" "${url##*/}" "$sha" "$notes" "$sv" > "$out/.provenance"
echo "cni-plugins $tag ($commit): ${url##*/} sha256 $sha, $n plugins, all static; stripped $((before / 1048576)) -> $((after / 1048576)) MiB"
