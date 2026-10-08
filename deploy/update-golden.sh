#!/usr/bin/env bash
# Resolve a released image to its digest and update its pin.
#
# Updating a golden is meant to be deliberate and visible: one line changes in
# deploy/pinned-images.txt, in a commit that says why. This resolves the tag so
# nobody has to copy a digest by hand, and it is the *only* place a tag is
# consulted — the build itself never follows one.
#
#   deploy/update-golden.sh cilium quay.io/cilium/cilium:v1.20.1
#
# With no arguments it re-resolves every pin and reports which have moved
# upstream, which is the question "are we actually on what we think we are"
# asked out loud rather than discovered during an incident.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
PINS="$here/pinned-images.txt"

# Resolve a tag to the digest of its **linux/amd64** manifest.
#
# A published tag names a multi-arch index, not an image, and the golden has to
# be the child for the architecture the node runs. This used to ask sbregistry
# — `pull --image <tag>` and take the manifest it reports — and sbregistry
# picks arm64 on an x86_64 host (stormblock-registry#31), so every pin in
# pinned-images.txt was written as the arm64 child and nothing downstream could
# tell: the build converts an ARM filesystem into a golden and verifies it
# happily, and the failure only appears on the node, as a component that cannot
# exec.
#
# skopeo rather than sbregistry, because the selection has to be *stated*
# rather than left to whatever a tool defaults to. `--override-os/--override-arch`
# does the same job for a single-manifest image, which is why the raw index is
# read first and the direct inspect is the fallback.
ARCH="${ARCH:-amd64}"
OS="${OS:-linux}"

resolve() {
    local ref="${1#docker://}"
    command -v skopeo >/dev/null 2>&1 || {
        echo "skopeo is needed to resolve a tag to its $OS/$ARCH manifest" >&2
        return 1
    }
    skopeo inspect --raw "docker://$ref" 2>/dev/null | python3 -c '
import sys, json
m = json.load(sys.stdin)
want_os, want_arch = sys.argv[1], sys.argv[2]
kids = m.get("manifests")
if not kids:
    # Not an index — a single manifest, whatever architecture it is. Print
    # nothing and let the caller ask again with an explicit override.
    sys.exit(3)
for k in kids:
    p = k.get("platform", {})
    if p.get("os") == want_os and p.get("architecture") == want_arch:
        print(k["digest"])
        break
' "$OS" "$ARCH" && return 0

    # Single-manifest image: it is the digest, if it is the right platform.
    local got
    got=$(skopeo inspect --override-os "$OS" --override-arch "$ARCH" \
              "docker://$ref" 2>/dev/null) || return 1
    printf '%s' "$got" | python3 -c '
import sys, json
m = json.load(sys.stdin)
if m.get("Os") == sys.argv[1] and m.get("Architecture") == sys.argv[2]:
    print(m["Digest"])
' "$OS" "$ARCH"
}

if [ $# -eq 0 ]; then
    echo "checking every pin against its upstream tag"
    printf '  %-18s %-30s %s\n' NAME REPOSITORY STATE
    while read -r name repo digest tag; do
        case "$name" in ''|'#'*) continue;; esac
        [ -n "${tag:-}" ] || { printf '  %-18s %-30s %s\n' "$name" "$repo" "pinned (no tag recorded)"; continue; }
        got=$(resolve "$tag" || true)
        if [ -z "$got" ]; then
            printf '  %-18s %-30s %s\n' "$name" "$repo" "could not resolve $tag"
        elif [ "$got" = "$digest" ]; then
            printf '  %-18s %-30s %s\n' "$name" "$repo" "current"
        else
            printf '  %-18s %-30s %s\n' "$name" "$repo" "MOVED -> $got"
        fi
    done < <(grep -v '^#' "$PINS" | grep -v '^$')
    exit 0
fi

[ $# -eq 2 ] || { echo "usage: $0 <name> <registry/repo:tag>" >&2; exit 2; }
name="$1" ref="$2"
digest=$(resolve "$ref")
[ -n "$digest" ] || { echo "could not resolve $ref" >&2; exit 1; }

repo="${ref%:*}"
case "$repo" in *.*/*) repo="${repo#*/}";; esac
tag="$ref"

if grep -qE "^$name[[:space:]]" "$PINS"; then
    old=$(awk -v n="$name" '$1==n {print $3}' "$PINS")
    if [ "$old" = "$digest" ]; then
        echo "$name is already pinned to $digest — nothing to do"
        exit 0
    fi
    echo "$name"
    echo "  was $old"
    echo "  now $digest  ($ref)"
    tmp=$(mktemp)
    awk -v n="$name" -v r="$repo" -v d="$digest" -v t="$tag" \
        '$1==n {printf "%-19s %-30s %s %s\n", n, r, d, t; next} {print}' "$PINS" > "$tmp"
    mv "$tmp" "$PINS"
else
    printf '%-19s %-30s %s %s\n' "$name" "$repo" "$digest" "$tag" >> "$PINS"
    echo "$name pinned to $digest ($ref)"
fi

echo
echo "Then add its upstream record to the line (#447): upstream=<project>@<tag>"
echo "commit=<the tag's commit> built-by=<who built the image> notes=<release notes>."
echo "deploy/test/image-pins.sh refuses a pin without it."
echo "Commit it, then rebuild:  git add $PINS && git commit"
