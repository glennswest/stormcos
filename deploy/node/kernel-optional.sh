#!/bin/sh
# Ask the engine for the optional kernel images the node manifest names (#571,
# stormblock#383, #276).
#
#   kernel-optional     (busybox sh; a boot.d task, 66-kernel-optional)
#
# The node manifest's `[kernel] optional = ["gpu"]` is the ask. PID 1 mounts an
# image once the engine holds it (stormpump#145); pulling it from forge is the
# engine's, and this only says which, as `POST /api/v1/kernel/optional`. So a
# node with no manifest, or none of these, does nothing but look again.
#
# Asked once per image until it is there: `present` or `ready` stops the asking
# until the manifest changes. Anything else is said once and asked again, slowly:
# with no forge or no enrolled certificate yet (409), or forge unreachable (502),
# a retry costs nothing, and a pull is ~268 MB so it must not be restarted often.
#
# Test hooks: KOPT_MANIFEST, KOPT_ENGINE, KOPT_TOKEN, KOPT_STEP, KOPT_MAX, KOPT_ONCE.
set -u
# Every tool through busybox by name (#587): PID 1's root has no applet links.
bb=${KOPT_BUSYBOX:-/usr/bin/busybox}
[ -x "$bb" ] || bb=busybox
MANIFEST=${KOPT_MANIFEST:-/state/config/stormcos.toml}
ENGINE=${KOPT_ENGINE:-http://127.0.0.1:9090}
TOKEN=${KOPT_TOKEN:-/run/stormblock/engine/api_token}
STEP=${KOPT_STEP:-15}
MAX=${KOPT_MAX:-900}

log() { echo "kernel-optional: $*"; }

# The images [kernel] optional names, one per line; gpu and misc only.
wanted() {
    [ -r "$MANIFEST" ] || return 0
    # A TOML comment is not a request (#1495, finding 95b91d6f2eb8): `#` to
    # the end of the line goes first. Image names here never hold a `#`.
    $bb awk '
        { sub(/#.*/, "") }
        /^[ \t]*\[/ { sec = $0; gsub(/[ \t]/, "", sec) }
        sec == "[kernel]" && /^[ \t]*optional[ \t]*=/ { on = 1 }
        on { print; if (index($0, "]")) on = 0 }
    ' "$MANIFEST" | $bb tr -c 'a-z' '\n' | $bb grep -xE 'gpu|misc' | $bb sort -u
}

# Ask for one image. Prints the engine's words, returns 0 when it holds it.
ask() {
    auth=""
    [ -r "$TOKEN" ] && auth="Authorization: Bearer $($bb cat "$TOKEN")"
    out=$($bb wget -q -T 30 -O - ${auth:+--header "$auth"} --header 'Content-Type: application/json' \
        --post-data "{\"images\":[\"$1\"]}" "$ENGINE/api/v1/kernel/optional" 2>&1)
    rc=$?
    echo "$out" | $bb tr -d '\n' | $bb cut -c1-200
    echo
    [ "$rc" -eq 0 ] || return 1
    case "$out" in
        *'"state":"present"'*|*'"state":"ready"'*) return 0 ;;
    esac
    return 1
}

done_list=""; said=""; wait=$STEP; last=""
while :; do
    want=$(wanted | $bb tr '\n' ' ')
    if [ "$want" != "$last" ]; then
        log "the manifest asks for: ${want:-nothing}"
        last=$want; done_list=""; said=""; wait=$STEP
    fi
    pending=0
    for image in $want; do
        case " $done_list " in *" $image "*) continue ;; esac
        words=$(ask "$image"); ok=$?
        if [ "$ok" -eq 0 ]; then
            log "$image: the engine holds it"
            done_list="$done_list $image"
        else
            pending=1
            case "$said" in
                *"|$image:$words|"*) ;;
                *) log "$image: $words"; said="$said|$image:$words|" ;;
            esac
        fi
    done
    [ "${KOPT_ONCE:-}" = 1 ] && exit 0
    if [ "$pending" = 1 ]; then
        wait=$((wait * 2)); [ "$wait" -gt "$MAX" ] && wait=$MAX
    else
        wait=$STEP
    fi
    $bb sleep "$wait"
done
