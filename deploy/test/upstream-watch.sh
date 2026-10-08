#!/usr/bin/env bash
# Is any upstream member behind its upstream? (#447, owner 2026-10-08: "they
# need updates" — a new upstream release becomes an issue and a build, with its
# changelog and CVEs named, never a silent pull.)
#
#   sc-build deploy/test/upstream-watch.sh
#   SC_BUILD_NO_ISSUE=1 sc-build deploy/test/upstream-watch.sh   # as a report
#
# Compares each pin with upstream's newest release:
#   cloud-hypervisor  deploy/upstream-pins.txt       GitHub's latest release
#   cilium*           deploy/pinned-images.txt       GitHub's latest release
#   busybox           deploy/pinned-images.txt       the newest tag on git.busybox.net
#   qemu              the build host's Fedora release the newest qemu-system-x86-core in its repos
# Prints one line per member: `current`, or `NEW <version>` with where its
# notes are. Exit 2 if an upstream could not be asked, 1 if any member is behind (a report: each line is an issue to
# file, then a pin to change in a reviewed commit), 0 if all are current.
set -uo pipefail
cd "$(dirname "$0")/../.."
behind=0
say() { printf '%-18s %-28s %s\n' "$1" "$2" "$3"; }
gh_latest() {   # owner/repo -> newest vX.Y or vX.Y.Z tag (no pre-releases), by git, not the API (rate-limited)
    timeout 60 git ls-remote --tags --refs "https://github.com/$1" 2>/dev/null \
        | grep -oE 'refs/tags/v[0-9]+\.[0-9]+(\.[0-9]+)?$' | sed 's|refs/tags/||' | sort -V | tail -1
}
unknown=0
# cloud-hypervisor
pinned=$(awk '!/^#/ && $1 == "cloud-hypervisor" { print $2 }' deploy/upstream-pins.txt)
latest=$(gh_latest cloud-hypervisor/cloud-hypervisor)
if [ -z "$latest" ]; then { say cloud-hypervisor "$pinned" "could not ask GitHub"; unknown=1; }
elif [ "$latest" = "$pinned" ]; then say cloud-hypervisor "$pinned" current
else say cloud-hypervisor "$pinned" "NEW $latest  https://github.com/cloud-hypervisor/cloud-hypervisor/releases/tag/$latest"; behind=1; fi
# the cilium images (one upstream release for all three)
pinned=$(awk '!/^#/ && $1 == "cilium" { for (i = 5; i <= NF; i++) if ($i ~ /^upstream=/) { sub(/^upstream=cilium@/, "", $i); print $i } }' deploy/pinned-images.txt)
latest=$(gh_latest cilium/cilium)
if [ -z "$latest" ]; then { say "cilium (3 images)" "$pinned" "could not ask GitHub"; unknown=1; }
elif [ "$latest" = "$pinned" ]; then say "cilium (3 images)" "$pinned" current
else say "cilium (3 images)" "$pinned" "NEW $latest  https://github.com/cilium/cilium/releases/tag/$latest (stormcos-cilium pins them too)"; behind=1; fi
# busybox
pinned=$(awk '!/^#/ && $1 == "busybox" { for (i = 5; i <= NF; i++) if ($i ~ /^upstream=/) { sub(/^upstream=busybox@/, "", $i); print $i } }' deploy/pinned-images.txt)
latest=$(timeout 60 git ls-remote --tags https://git.busybox.net/busybox 2>/dev/null | grep -o 'refs/tags/1_[0-9]*_[0-9]*$' | sed 's|refs/tags/||' | sort -t_ -k2,2n -k3,3n | tail -1)
if [ -z "$latest" ]; then { say busybox "$pinned" "could not ask git.busybox.net"; unknown=1; }
elif [ "$latest" = "$pinned" ]; then say busybox "$pinned" current
else say busybox "$pinned" "NEW $latest  https://busybox.net/news.html (the image follows docker-library's build of it)"; behind=1; fi
# qemu: Fedora's newest build for this host's release (the kernel's release)
if command -v dnf > /dev/null; then
    d="${TMPDIR:-/tmp}/upstream-watch-dnf"; mkdir -p "$d"
    have=$(rpm -q --qf '%{EPOCH}:%{VERSION}-%{RELEASE}' qemu-system-x86-core 2>/dev/null | sed 's/^(none)://')
    latest=$(dnf -q --setopt=cachedir="$d/cache" --setopt=logdir="$d/log" --setopt=persistdir="$d/persist" \
        repoquery --latest-limit 1 --qf '%{epoch}:%{version}-%{release}\n' qemu-system-x86-core 2>/dev/null | tail -1 | sed 's/^0://')
    rel=$(. /etc/os-release && echo "$VERSION_ID")
    if [ -z "$latest" ] || [ -z "$have" ]; then { say qemu "${have:-?}" "could not ask Fedora $rel's repos"; unknown=1; }
    elif [ "$latest" = "$have" ]; then say qemu "$have" "current (Fedora $rel)"
    else say qemu "$have" "NEW $latest in Fedora $rel  (moves with the kernel set; changelog: rpm -q --changelog)"; behind=1; fi
else
    say qemu "?" "no dnf here: run on a build VM"
fi
if [ "$unknown" = 1 ]; then echo "FAIL: upstream-watch could not ask every upstream"; exit 2; fi
[ "$behind" = 0 ] && echo "PASS: upstream-watch (every member current)" || echo "BEHIND: upstream-watch (file an issue per NEW line; change the pin in a reviewed commit)"
exit "$behind"
