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
# It also writes <golden-dir>/share/qemu-origins.tsv, one
# release=;nvr=;key=;koji=;sha256= line per package for stormcentral's gate.
# It refuses (exit 1) if any file belongs to no package or any package is
# unsigned: a file with no package is a byte with no trace. On success it
# prints one provenance line:
#   fedora <release> <qemu NEVRA> (+<n> signed packages, share/qemu-rpms.tsv)
set -euo pipefail
trap 'echo "qemu-provenance: failed at line $LINENO: $BASH_COMMAND" >&2' ERR
g=${1:?usage: $0 <golden-dir> [binary]}
# PROV_MEMBER (#565): the same trace for another member copied from the build
# host's packages the same way. qemu (the default) takes its modules, ROMs and
# firmware too; passt is its binary, its libraries and the loader.
member=${PROV_MEMBER:-qemu}
case "$member" in
    qemu)  bin=${2:-/usr/bin/qemu-system-x86_64} ;;
    passt) bin=${2:-/usr/bin/passt} ;;
    *) echo "provenance: unknown member '$member'" >&2; exit 1 ;;
esac
rel=$(. /etc/os-release && echo "$VERSION_ID")
files=$(
    {
        echo "$bin"
        if [ "$member" = passt ]; then
            [ -x "$bin.avx2" ] && echo "$bin.avx2"
            ldd "$bin" | tr ' \t' '\n\n' | grep '^/'
            readelf -p .interp "$bin" 2>/dev/null | grep -o '/[^ ]*ld-[^ ]*' || true
        else
        ldd "$bin" | tr ' \t' '\n\n' | grep '^/'
        readelf -p .interp "$bin" 2>/dev/null | grep -o '/[^ ]*ld-[^ ]*' || true
        # The modules the recipe copies (QEMU_MODULES, #651), else every one.
        for m in $(if [ -n "${QEMU_MODULES:-}" ]; then for _m in $QEMU_MODULES; do echo "/usr/lib64/qemu/$_m"; done; else echo /usr/lib64/qemu/*.so; fi); do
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
        fi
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
    echo "$member: ${#unowned[@]} file(s) belong to no package, so they have no trace:" >&2
    printf '   %s\n' "${unowned[@]}" >&2
    exit 1
fi
mkdir -p "$g/share"
out="$g/share/$member-rpms.tsv"
printf '# fedora %s: every package the %s golden takes files from (stormcos#447)\n# NEVRA\tsignature\tsha256-header\tbuild-time\tfiles\n' "$rel" "$member" > "$out"
unsigned=()
for p in $(printf '%s\n' "${!pkgfiles[@]}" | sort); do
    sig=$(rpm -q --qf '%{SIGPGP:pgpsig}' "$p" 2>/dev/null); [ "$sig" = "(none)" ] && sig=$(rpm -q --qf '%{RSAHEADER:pgpsig}' "$p" 2>/dev/null)
    [ -z "$sig" ] || [ "$sig" = "(none)" ] && unsigned+=("$p")
    printf '%s\t%s\t%s\t%s\t%s\n' "$p" "$sig" "$(rpm -q --qf '%{SHA256HEADER}' "$p")" "$(rpm -q --qf '%{BUILDTIME:date}' "$p")" "${pkgfiles[$p]}" >> "$out"
done
if [ ${#unsigned[@]} -gt 0 ]; then
    echo "$member: unsigned package(s): ${unsigned[*]}" >&2
    exit 1
fi
# One origin per package for stormcentral's supply-chain gate (#447):
#   release=;nvr=;key=;koji=;sha256=
# key: the signing key id; koji: the Koji build, named by its source RPM;
# sha256: the .rpm file's own, from the repos' copy of exactly this NEVRA, which
# must carry the installed package's header digest (else it is not the same
# package and nothing is recorded).
dl="${TMPDIR:-/tmp}/$member-rpms.$$"; mkdir -p "$dl/c" "$dl/l" "$dl/p" "$dl/r"
dnfo="--setopt=cachedir=$dl/c --setopt=logdir=$dl/l --setopt=persistdir=$dl/p --setopt=countme=0"
# shellcheck disable=SC2086
( cd "$dl/r" && dnf -q $dnfo download --skip-unavailable $(printf '%s\n' "${!pkgfiles[@]}") > "$dl/dnf.out" 2>&1 ) || {
    echo "$member: dnf download failed:" >&2; tail -5 "$dl/dnf.out" >&2; exit 1; }
# A package updated since the build VM was made is gone from the repos; Koji
# keeps every build, signed copies under data/signed/<key>/. Fetched by NVR.
koji_fetch() {   # NEVRA -> a signed .rpm in $dl/r, or nothing
    local p=$1 file src sn sv sr arch keyid url
    file="$(rpm -q --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}.rpm' "$p")"
    src=$(rpm -q --qf '%{SOURCERPM}' "$p" | sed 's/\.src\.rpm$//')
    sr=${src##*-}; sv=${src%-*}; sv=${sv##*-}; sn=${src%-*-*}
    arch=$(rpm -q --qf '%{ARCH}' "$p")
    keyid=$(rpm -q --qf '%{RSAHEADER:pgpsig}' "$p" | grep -oiE 'key id [0-9a-f]+' | awk '{print tolower($3)}' | tail -c 9 || true)
    for url in "https://kojipkgs.fedoraproject.org/packages/$sn/$sv/$sr/data/signed/$keyid/$arch/$file" \
               "https://kojipkgs.fedoraproject.org/packages/$sn/$sv/$sr/$arch/$file"; do
        curl -fsSL -o "$dl/r/$file" "$url" 2>/dev/null && { echo "   $member: $p from Koji ($url)" >&2; return 0; }
    done
    return 1
}
: > "$g/share/$member-origins.tsv"
# Downloaded file by its own NEVRA (a file name carries no epoch, a NEVRA does).
declare -A rpmfile
for r in "$dl"/r/*.rpm; do
    [ -e "$r" ] || continue
    rpmfile[$(rpm -qp --qf '%{NEVRA}' "$r" 2>/dev/null)]="$r"
done
for p in $(printf '%s\n' "${!pkgfiles[@]}" | sort); do
    f="${rpmfile[$p]:-}"
    if [ -z "$f" ] && koji_fetch "$p"; then
        f="$dl/r/$(rpm -q --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}.rpm' "$p")"
    fi
    [ -n "$f" ] || { echo "$member: $p: not downloaded" >&2; exit 1; }
    [ "$(rpm -qp --qf '%{SHA256HEADER}' "$f")" = "$(rpm -q --qf '%{SHA256HEADER}' "$p")" ] \
        || { echo "$member: $p: the repos' copy is not the installed package" >&2; exit 1; }
    sigtxt=$(rpm -q --qf '%{RSAHEADER:pgpsig} %{SIGPGP:pgpsig} %{OPENPGP:pgpsig}' "$p" 2>/dev/null || true)
    key=$( { grep -oiE 'key id [0-9a-f]+' <<< "$sigtxt" || true; } | head -1 | awk '{print tolower($3)}')
    [ -n "$key" ] || key=$( { grep -oiE '[0-9a-f]{16,40}' <<< "$sigtxt" || true; } | head -1 | tr 'A-F' 'a-f')
    [ -n "$key" ] || { echo "$member: $p: no signing key in '$sigtxt'" >&2; exit 1; }
    printf 'release=%s;nvr=%s;key=%s;koji=%s;sha256=%s\n' "$rel" "$p" "$key" \
        "$(rpm -q --qf '%{SOURCERPM}' "$p" | sed 's/\.src\.rpm$//')" "$(sha256sum "$f" | cut -d' ' -f1)" >> "$g/share/$member-origins.tsv"
done
rm -rf "$dl"
core=$(rpm -qf --qf '%{NEVRA}\n' "$bin" | head -1)
echo "fedora $rel $core (+$(( ${#pkgfiles[@]} - 1 )) signed packages, share/$member-rpms.tsv)"
