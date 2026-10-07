#!/usr/bin/env bash
# Every cargo build that makes a golden is --locked (#181).
#
# Without it cargo resolves dependency versions the component's committed
# Cargo.lock does not pin, so a node runs binaries its own repo never built or
# tested. The "build it:" hints printed for a person, and comments, are not builds.
set -euo pipefail
cd "$(dirname "$0")/../.."
bad=$(grep -n 'cargo build' deploy/build-goldens.sh \
      | grep -v 'build it:' | grep -vE '^[0-9]+: *#' \
      | grep -v -- '--locked' || true)
if [ -n "$bad" ]; then
    echo "FAIL: cargo build without --locked in deploy/build-goldens.sh (#181):"
    echo "$bad"
    exit 1
fi
echo "PASS: locked-builds ($(grep -c 'cargo build' deploy/build-goldens.sh) cargo build lines, all --locked or hints)"
