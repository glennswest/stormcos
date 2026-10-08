#!/usr/bin/env bash
# The qemu member's trace (#447, stormcentral#570): every file the qemu golden
# copies from the build host belongs to a signed Fedora package, and the golden
# says which.
#
#   deploy/members/qemu-provenance.sh <golden-dir> [qemu-bin]
#
# qemu is not rebuilt (owner, 2026-10-08): it is Fedora's build, from the
# Fedora release the kernel comes from, and it moves with the kernel. This
# lists the host files the recipe takes (the binary, its libraries and its
# modules' libraries, the loader, the modules, the firmware and ROMs), maps
# each to its owning package, and writes <golden-dir>/share/qemu-rpms.tsv:
#   NEVRA  signature  sha256-header  build-time  files
# It refuses (exit 1) if any file belongs to no package or any package is
# unsigned: a file with no package is a byte with no trace. On success it
# prints one provenance line:
#   fedora <release> <qemu NEVRA> (+<n> signed packages, share/qemu-rpms.tsv)
set -euo pipefail
g=${1:?usage: $0 <golden-dir> [qemu-bin]}
bin=${2:-/usr/bin/qemu-system-x86_64}
rel=$(. /etc/os-release && echo "$VERSION_ID")
files=$(
    {
        echo "$bin"
        ldd "$bin" | tr ' \t' '\n\n' | grep '^/'
        readelf -p .interp "$bin" 2>/dev/null | grep -o '/[^ ]*ld-[^ ]*' || true
        for m in /usr/lib64/qemu/*.so; do
            [ -e "$m" ] || continue
            echo "$m"
            ldd "$m" 2>/dev/null | tr ' \t' '\n\n' | grep '^/' || true
        done
        for d in /usr/share/qemu /usr/share/seabios /usr/share/seavgabios /usr/share/ipxe/qemu; do
            [ -d "$d" ] && find "$d" \( -type f -o -type l \)
        done
        for fw in OVMF_CODE.fd OVMF_CODE.secboot.fd OVMF_VARS.fd; do
            for d in /usr/share/edk2/ovmf /usr/share/OVMF; do [ -e "$d/$fw" ] && echo "$d/$fw"; done
        done
    } | sort -u
)
declare -A pkgfiles
unowned=()
while read -r f; do
    [ -n "$f" ] || continue
    # The file as copied (a symlink is followed with cp -L): ask about both the
    # name and what it resolves to, and take whichever a package owns.
    p=$(rpm -qf --qf '%{NEVRA}\n' "$f" 2>/dev/null | head -1) || true
    if [ -z "$p" ] || [[ "$p" == *"not owned"* ]]; then
        p=$(rpm -qf --qf '%{NEVRA}\n' "$(readlink -f "$f")" 2>/dev/null | head -1) || true
    fi
    if [ -z "$p" ] || [[ "$p" == *"not owned"* ]]; then
        unowned+=("$f"); continue
    fi
    pkgfiles[$p]=$(( ${pkgfiles[$p]:-0} + 1 ))
done <<< "$files"
if [ ${#unowned[@]} -gt 0 ]; then
    echo "qemu: ${#unowned[@]} file(s) belong to no package, so they have no trace:" >&2
    printf '   %s\n' "${unowned[@]}" >&2
    exit 1
fi
mkdir -p "$g/share"
out="$g/share/qemu-rpms.tsv"
printf '# fedora %s: every package the qemu golden takes files from (stormcos#447)\n# NEVRA\tsignature\tsha256-header\tbuild-time\tfiles\n' "$rel" > "$out"
unsigned=()
for p in $(printf '%s\n' "${!pkgfiles[@]}" | sort); do
    sig=$(rpm -q --qf '%{SIGPGP:pgpsig}' "$p" 2>/dev/null); [ "$sig" = "(none)" ] && sig=$(rpm -q --qf '%{RSAHEADER:pgpsig}' "$p" 2>/dev/null)
    [ -z "$sig" ] || [ "$sig" = "(none)" ] && unsigned+=("$p")
    printf '%s\t%s\t%s\t%s\t%s\n' "$p" "$sig" "$(rpm -q --qf '%{SHA256HEADER}' "$p")" "$(rpm -q --qf '%{BUILDTIME:date}' "$p")" "${pkgfiles[$p]}" >> "$out"
done
if [ ${#unsigned[@]} -gt 0 ]; then
    echo "qemu: unsigned package(s): ${unsigned[*]}" >&2
    exit 1
fi
core=$(rpm -qf --qf '%{NEVRA}\n' "$bin" | head -1)
echo "fedora $rel $core (+$(( ${#pkgfiles[@]} - 1 )) signed packages, share/qemu-rpms.tsv)"
