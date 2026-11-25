#!/bin/sh
# The node registry's auth file, made once (#355, stormblock-registry#55).
#
# sbregistry's auth is on exactly when its auth file exists (`Auth::load`):
# `<data dir>/auth.json`, which on the host is /data/registry/sbregistry/auth.json
# (regdata is the registry's /data, its data dir the default /data/sbregistry).
# PID 1 merges install-config's `registryAccounts[]` into that file at every
# boot, but never creates it (stormpump#253, the owner's A). So this task makes
# it when it is missing: a fresh install's first boot, or a node whose kept
# registry-data predates #355.
#
# What it writes is what PID 1's merge would make of an empty file:
#   anonymous  []        nothing but health without a credential (/healthz,
#                        /readyz, /api/v1/discovery are open by the registry's
#                        own rule)
#   accounts   PID 1's record, /state/config/registry/accounts.json, already
#                        in the registry's account shape (name, token_sha256,
#                        grants), or [] when install-config gave none
# and no `client_certs`, so the registry's built-in rule stands: a node
# certificate (system:node:* in system:nodes) may pull, which is how the
# cluster's other registries pull (stormcluster#127). The engine's token is
# admin by the registry's default (the kubelet and PID 1 present it), and a
# cluster user's token is checked by TokenReview.
#
# An existing file is never touched: PID 1 keeps its accounts, and anything an
# operator added stays. The registry re-reads the file within two seconds, so
# it does not matter whether this finishes before the registry starts.
#
# Mode 0600, written beside and renamed, so the registry never reads half a
# file (a file that does not parse stops its start-up).
set -u
bb="${REGISTRY_AUTH_BUSYBOX:-/usr/bin/busybox}"
AUTH="${REGISTRY_AUTH_FILE:-/data/registry/sbregistry/auth.json}"
ACCOUNTS="${REGISTRY_ACCOUNTS_FILE:-/state/config/registry/accounts.json}"

log() { echo "registry-auth: $*"; }
finish() {
    [ -n "${REGISTRY_AUTH_ONESHOT:-}" ] && exit "$1"
    [ "$1" -ne 0 ] && { $bb sleep 60; exit "$1"; }
    exec $bb sleep 2147483647
}

if [ -e "$AUTH" ]; then
    log "$AUTH is there: kept (PID 1 merges install-config's accounts into it)"
    finish 0
fi

accounts='[]'
from="none in install-config"
if [ -s "$ACCOUNTS" ]; then
    # PID 1 wrote it as a JSON list; anything else is not used, since a file
    # the registry cannot parse would stop it.
    first=$($bb tr -d ' \t\r\n' < "$ACCOUNTS" | $bb head -c 1)
    last=$($bb tr -d ' \t\r\n' < "$ACCOUNTS" | $bb tail -c 1)
    if [ "$first" = "[" ] && [ "$last" = "]" ]; then
        accounts=$($bb cat "$ACCOUNTS")
        from="from $ACCOUNTS"
    else
        log "$ACCOUNTS is not a JSON list: not used, no accounts (PID 1 merges them at the next boot)"
    fi
fi

dir=$($bb dirname "$AUTH")
$bb mkdir -p "$dir" || { log "cannot make $dir"; finish 1; }
tmp="$AUTH.new.$$"
umask 077
{
    printf '{\n  "anonymous": [],\n  "accounts": '
    printf '%s' "$accounts"
    printf '\n}\n'
} > "$tmp" || { log "cannot write $tmp"; $bb rm -f "$tmp"; finish 1; }
$bb chmod 600 "$tmp"
$bb mv -f "$tmp" "$AUTH" || { log "cannot put $AUTH in place"; $bb rm -f "$tmp"; finish 1; }
log "made $AUTH (0600): nothing anonymous, accounts $from; the registry's auth is on"
finish 0
