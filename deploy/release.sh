#!/bin/sh
# Build and publish a release in one run, and say how long each half took.
#
#   deploy/release.sh 11.37 [--boothost C2NR0Q2]
#
# Runs in the foreground and exits with the build's status, so whoever starts
# it (a person, or a background task that reports when it ends) learns the
# result when it happens, not by polling a marker file.
set -eu
[ $# -ge 1 ] || { echo "usage: $0 <version> [--boothost TAG]" >&2; exit 2; }
V=$1; shift
cd "$(dirname "$0")/.."
LOG=/build/stormcos
t0=$(date +%s)
EDITION=${EDITION:-cilium} KERNEL=${KERNEL:-7.2.5-100.fc43} \
    ./deploy/build-goldens.sh > "$LOG/goldens-$V.log" 2>&1 || {
    echo "goldens FAILED after $(( $(date +%s) - t0 ))s — tail of $LOG/goldens-$V.log:"; tail -15 "$LOG/goldens-$V.log"; exit 1; }
t1=$(date +%s)
echo "goldens: $(( t1 - t0 ))s, $(grep -c 'unchanged, keeping' "$LOG/goldens-$V.log") kept; $(grep 'match the manifest' "$LOG/goldens-$V.log")"
python3 deploy/compose-release.py --version "$V" --publish "$@" > "$LOG/compose-$V.log" 2>&1 || {
    echo "compose FAILED after $(( $(date +%s) - t1 ))s — tail of $LOG/compose-$V.log:"; tail -15 "$LOG/compose-$V.log"; exit 1; }
t2=$(date +%s)
echo "compose: $(( t2 - t1 ))s"
grep -E "published:|boothost/" "$LOG/compose-$V.log" || true
echo "release $V: $(( t2 - t0 ))s total"
