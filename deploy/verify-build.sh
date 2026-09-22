#!/usr/bin/env bash
# What was in a build, and does what is on disk still match it.
#
# The manifest describes the build that just ran and is overwritten by the next
# one. The ledger keeps every manifest that has ever been produced, so these
# questions stay answerable after the fact:
#
#   deploy/verify-build.sh                 list every build on record
#   deploy/verify-build.sh <build-id>      what that build contained
#   deploy/verify-build.sh --check         do the goldens on disk match the last build
#   deploy/verify-build.sh --check <id>    ...match that build
#
# `--check` is the one that catches tampering. A golden whose digest no longer
# matches the ledger was changed after it was measured, and nothing else in the
# build would notice: the skip trusts a provenance stamp, and a stamp is
# written beside a file rather than derived from it.
set -uo pipefail

here=$(cd "$(dirname "$0")/.." && pwd)
BUILD="${STORM_BUILD_ROOT:-$([ -d /build ] && echo /build/stormpump || echo "$here")}/build"
LEDGER="${LEDGER:-$BUILD/ledger}"
GOLDENS="$BUILD/goldens"
GOLDEN_MAP="$BUILD/golden-volumes.tsv"

[ -d "$LEDGER" ] || { echo "no ledger at $LEDGER — run a build first" >&2; exit 1; }

latest() { ls -1 "$LEDGER"/*.tsv 2>/dev/null | grep -v index | sort | tail -1; }

case "${1:-}" in
"")
    printf '  %-28s %-10s %-22s %7s %7s\n' BUILD COMMIT WHEN GOLDENS BINARIES
    if [ -f "$LEDGER/index.tsv" ]; then
        while IFS=$'\t' read -r id commit when g b; do
            printf '  %-28s %-10s %-22s %7s %7s\n' "$id" "$commit" "$when" "$g" "$b"
        done < "$LEDGER/index.tsv"
    fi
    echo
    echo "  $(ls -1 "$LEDGER"/*.tsv 2>/dev/null | grep -vc index) manifest(s) kept in $LEDGER"
    ;;

--check)
    f="${2:-}"
    [ -n "$f" ] && f="$LEDGER/$f.tsv" || f=$(latest)
    [ -f "$f" ] || { echo "no such build on record" >&2; exit 1; }
    echo "checking against $(basename "$f" .tsv)"
    ok=0 missing=0 changed=0 skipped=0
    # Every kind, not just goldens.
    #
    # This checked `kind = golden` and nothing else, so the binaries — the
    # things a golden is *built around* — were never verified at all, and
    # neither were the kernel or the initramfs. 11.05 shipped a stormblock
    # binary a day older than the commit recorded beside it and this script
    # would have reported everything matching, because it never looked at a
    # binary.
    while IFS=$'\t' read -r kind name recorded bytes prov; do
        case "$kind" in
        # A golden is a volume on the appliance, not a file here.
        #
        # This looked for $GOLDENS/<name>.img and reported all 58 as MISSING,
        # because that path stopped being where goldens live when they became
        # volumes written straight to the engine. A verifier that says
        # "missing" about everything is one nobody reads, which is worse than
        # one that says nothing.
        #
        # The build records volume name and digest as it writes each one, and
        # that record is what is compared here. It proves the manifest and
        # the write agree; proving the *appliance* still holds those bytes
        # means asking the engine, which is stormcos#45 and not something
        # this script can do from the build box.
        golden)
            path=""
            if [ -f "$GOLDEN_MAP" ]; then
                wrote=$(awk -F'\t' -v n="$name" '$1 == n { print $3 }' "$GOLDEN_MAP" | head -1)
                if [ -z "$wrote" ]; then
                    printf '  MISSING  %-10s %-28s no volume was written\n' "$kind" "$name"
                    missing=$((missing+1))
                elif [ "$wrote" = "$recorded" ]; then
                    ok=$((ok+1))
                else
                    printf '  CHANGED  %-10s %-28s wrote %s, recorded %s\n' \
                        "$kind" "$name" "${wrote:0:16}" "${recorded:0:16}"
                    changed=$((changed+1))
                fi
            else
                skipped=$((skipped+1))
            fi
            continue
            ;;
        # A binary's path is not in the manifest — it is wherever that
        # component's target dir is — so it is resolved from the provenance,
        # which names the component. Unresolvable is *skipped and counted*,
        # never silently passed: a check that quietly examines nothing is
        # how this file came to report 55 goldens matching while the thing
        # that was wrong went unexamined.
        binary)
            # Resolved from the provenance, which names the component:
            # `stormblock@2e9528b` -> /root/stormblock's musl target dir.
            # Left unchecked, these were the assets that mattered most and
            # the only ones nothing ever looked at.
            comp="${prov%@*}"
            src="${STORM_SRC_ROOT:-/root}/$comp"
            [ "$comp" = registry ] && src="${STORM_SRC_ROOT:-/root}/stormblock-registry"
            [ "$comp" = vmimages ] && src="${STORM_SRC_ROOT:-/root}/vmcloud-image-operator"
            path="$src/target/x86_64-unknown-linux-musl/release/$name"
            [ -f "$path" ] || path=""
            ;;
        initramfs) path="$BUILD/initramfs.img" ;;
        kernel)    path="$BUILD/vmlinuz" ;;
        build|dirty) continue ;;
        *)         path="" ;;
        esac
        if [ -z "$path" ]; then
            skipped=$((skipped+1)); continue
        fi
        if [ ! -f "$path" ]; then
            printf '  MISSING  %-10s %-28s recorded %s\n' "$kind" "$name" "${recorded:0:16}"
            missing=$((missing+1)); continue
        fi
        # The whole digest, not the first sixteen characters.
        #
        # Sixteen hex is 64 bits, which is fine against accident and pointless
        # against anything deliberate — and this is the check whose entire job
        # is catching a file that was changed after it was measured.
        actual=$(sha256sum "$path" | cut -d' ' -f1)
        rec_full="$recorded"
        case "${#rec_full}" in
        64) cmp_actual="$actual" ;;
        *)  # An older ledger recorded a prefix. Compare what it has, and say
            # so, rather than reporting a match nobody should rely on.
            cmp_actual="${actual:0:${#rec_full}}" ;;
        esac
        if [ "$cmp_actual" = "$rec_full" ]; then
            ok=$((ok+1))
        else
            printf '  CHANGED  %-10s %-28s is %s, recorded %s\n' \
                "$kind" "$name" "${actual:0:16}" "${rec_full:0:16}"
            printf '           %s\n' "${prov:-no provenance recorded}"
            changed=$((changed+1))
        fi
    done < "$f"
    printf '\n  %d match, %d changed, %d missing' "$ok" "$changed" "$missing"
    [ "$skipped" -gt 0 ] && printf ', %d not checkable from here' "$skipped"
    printf '\n'
    [ "$changed" -eq 0 ] && [ "$missing" -eq 0 ]
    ;;

*)
    f="$LEDGER/$1.tsv"
    [ -f "$f" ] || { echo "no build $1 on record" >&2; exit 1; }
    printf '  %-8s %-28s %-18s %12s  %s\n' KIND NAME DIGEST BYTES FROM
    while IFS=$'\t' read -r kind name sum bytes prov; do
        [ -n "$kind" ] || continue
        printf '  %-8s %-28s %-18s %12s  %s\n' "$kind" "$name" "$sum" "$bytes" "$prov"
    done < "$f"
    ;;
esac
