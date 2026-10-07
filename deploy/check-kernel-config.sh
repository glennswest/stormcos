#!/usr/bin/env bash
# Check a kernel config against deploy/kernel-requirements.txt (#266).
# Usage: check-kernel-config.sh <config> [requirements]
# Exit 0 when every option has an allowed value; 1 naming each one that does
# not (absent, "is not set", or the wrong kind).
set -uo pipefail
cfg="${1:?a kernel config file}"
req="${2:-$(dirname "$0")/kernel-requirements.txt}"
[ -r "$cfg" ] || { echo "kernel config: cannot read $cfg"; exit 1; }
bad=0; n=0
while read -r opt allowed who; do
    case "$opt" in ''|'#'*) continue ;; esac
    n=$((n + 1))
    have=$(grep -E "^${opt}=" "$cfg" | head -1 | cut -d= -f2)
    if [ -z "$have" ] || ! [[ "|$allowed|" == *"|$have|"* ]]; then
        echo "kernel config: $opt=${have:-unset}, needs ${allowed} (${who})"
        bad=$((bad + 1))
    fi
done < "$req"
[ "$bad" -eq 0 ] && echo "kernel config: all $n required options present ($cfg)"
[ "$bad" -eq 0 ]
