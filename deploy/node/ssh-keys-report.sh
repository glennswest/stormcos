#!/bin/bash
# ssh-keys-report — which ssh keys this node lets in, published where a check
# can read them without logging in (#521).
#
# The owner (2026-10-10): ssh is the primary way into a node, so every node
# must carry the fleet's keys. Two files hold them, and sshd reads both
# (AuthorizedKeysFile in the fedora golden's sshd_config.d/10-stormcos.conf):
#
#   baked           /etc/ssh/stormcos_authorized_keys in the fedora golden
#                   (/root/.ssh/authorized_keys before #968): the build's
#                   keys (stormcentral's [build] node_ssh_keys)
#   install-config  /state/config/ssh/authorized_keys: install-config's sshKey,
#                   written by PID 1 on a first boot (stormpump#78)
#
# Every INTERVAL seconds this writes ConfigMap kube-system/ssh-keys-<node> with
# each file's key fingerprints (`ssh-keygen -lf`: SHA256, type, comment, never
# the key itself), whether sshd is listening on :22 and which process holds it
# (#547), and the key files sshd says it reads (`sshd -T`). stormcos_qa's short check compares them with the
# release's list. It writes only when something changed, and every 30 minutes
# regardless, so `updated` says the reporter is alive.
#
# Run by PID 1 in a container on the fedora root (boot.d 20-fedora `ssh-keys`),
# as kube-system/ssh-keys (98-ssh-keys.yaml: config maps in kube-system and
# nothing else), with the token the apiserver golden mints into tier-0.
#
# Every path is a variable, so deploy/test/ssh-keys-report.sh can run it;
# SSH_KEYS_PRINT=1 prints the ConfigMap once instead of writing it.
set -u
# The control container's sshd reads the baked keys from /etc/ssh (#968); an
# older fedora golden has them only in /root/.ssh.
if [ -z "${SSH_KEYS_BAKED:-}" ] && [ -e /etc/ssh/stormcos_authorized_keys ]; then
    BAKED=/etc/ssh/stormcos_authorized_keys
else
    BAKED="${SSH_KEYS_BAKED:-/root/.ssh/authorized_keys}"
fi
INSTALL="${SSH_KEYS_INSTALL:-/state/config/ssh/authorized_keys}"
API="${SSH_KEYS_API:-https://127.0.0.1:6443}"
CA="${SSH_KEYS_CA:-/data/stormcert/ca.crt}"
TOKEN_FILE="${SSH_KEYS_TOKEN:-/data/stormcert/ssh-keys.token}"
INTERVAL="${SSH_KEYS_INTERVAL:-60}"
PROC_TCP="${SSH_KEYS_PROC_TCP:-/proc/net/tcp /proc/net/tcp6}"
NODE="${SSH_KEYS_NODE:-$(cat /proc/sys/kernel/hostname)}"
NS=kube-system
NAME="ssh-keys-$NODE"

# One line per key: "SHA256:… TYPE comment". Nothing for a missing or empty file.
fingerprints() {
    [ -s "$1" ] || return 0
    ssh-keygen -lf "$1" 2>/dev/null | awk '{
        fp = $2; type = $NF; gsub(/[()]/, "", type); $1 = ""; $2 = ""; $NF = ""
        sub(/^ +/, ""); sub(/ +$/, "")
        if ($0 == "") print fp, type; else print fp, type, $0 }'
}

# Listening on :22, read from the kernel's socket table rather than by
# connecting: a probe every minute would be a line in sshd's log every minute.
# State 0A is LISTEN, 0016 is port 22.
sshd_state() {
    local f
    for f in $PROC_TCP; do
        [ -r "$f" ] || continue
        if awk 'NR > 1 && $4 == "0A" && $2 ~ /:0016$/ { found = 1 } END { exit !found }' "$f"; then
            echo "listening on :22"; return
        fi
    done
    echo "not listening on :22"
}

# Which process holds :22 (#547): on pvetest2's second boot (12.16-flowsdn)
# something bound it before sshd did, and sshd restarted every 10 s. The
# listening socket's inode, from the socket table, then the process whose fd
# names it ("pid comm"). Needs the host's PID namespace (`share pid`).
port22_holder() {
    local f ino p
    for f in $PROC_TCP; do
        [ -r "$f" ] || continue
        ino=$(awk 'NR > 1 && $4 == "0A" && $2 ~ /:0016$/ { print $10; exit }' "$f")
        [ -n "$ino" ] && break
    done
    [ -n "${ino:-}" ] || { echo "nobody"; return; }
    for p in /proc/[0-9]*; do
        if ls -l "$p/fd" 2>/dev/null | grep -q "socket:\[$ino\]"; then
            # Who started it (#547): the parent and the cgroup, which name the
            # unit or the workload it belongs to.
            local pp; pp=$(awk '/^PPid:/ {print $2}' "$p/status" 2>/dev/null)
            echo "${p#/proc/} $(cat "$p/comm" 2>/dev/null), parent ${pp:-?} $(cat "/proc/$pp/comm" 2>/dev/null), cgroup $(tr '\n' ' ' < "$p/cgroup" 2>/dev/null)"
            return
        fi
    done
    echo "socket $ino, owner not visible"
}

json() {  # a JSON string, from stdin
    local s; s=$(cat)
    s=${s//\\/\\\\}; s=${s//\"/\\\"}; s=${s//$'\t'/\\t}; s=${s//$'\r'/}; s=${s//$'\n'/\\n}
    printf '"%s"' "$s"
}

configmap() {  # $1 = the time to put in `updated`
    local akf
    akf=$(sshd -T 2>/dev/null | awk 'tolower($1) == "authorizedkeysfile" { $1 = ""; sub(/^ /, ""); print }')
    printf '{"apiVersion":"v1","kind":"ConfigMap","metadata":{"name":"%s","namespace":"%s","labels":{"storm.io/ssh-keys":"true"}},"data":{' "$NAME" "$NS"
    printf '"node":%s,' "$(printf '%s' "$NODE" | json)"
    printf '"baked":%s,' "$(fingerprints "$BAKED" | json)"
    printf '"install-config":%s,' "$(fingerprints "$INSTALL" | json)"
    printf '"sshd":%s,' "$(sshd_state | json)"
    printf '"port-22-holder":%s,' "$(port22_holder | json)"
    printf '"authorized-keys-files":%s,' "$(printf '%s' "$akf" | json)"
    printf '"updated":%s}}\n' "$(printf '%s' "$1" | json)"
}

if [ -n "${SSH_KEYS_PRINT:-}" ]; then
    configmap "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    exit 0
fi

put() {  # replace the ConfigMap, or create it the first time
    local body="$1" token code
    # Not minted yet on a first boot: wait quietly (a failed `<` is reported by
    # the shell before any 2>/dev/null applies, #545).
    [ -s "$TOKEN_FILE" ] || return 1
    token=$(tr -d ' \t\r\n' < "$TOKEN_FILE") || return 1
    [ -n "$token" ] || return 1
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --cacert "$CA" \
        -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
        -X PUT --data-binary "$body" "$API/api/v1/namespaces/$NS/configmaps/$NAME")
    if [ "$code" = 404 ]; then
        code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 --cacert "$CA" \
            -H "Authorization: Bearer $token" -H 'Content-Type: application/json' \
            -X POST --data-binary "$body" "$API/api/v1/namespaces/$NS/configmaps")
    fi
    case "$code" in 2??) return 0 ;; esac
    echo "ssh-keys: writing $NS/$NAME answered $code" >&2
    return 1
}

last= ; n=0
while :; do
    # What changed is judged without the timestamp.
    cur=$(configmap "-")
    if [ "$cur" != "$last" ] || [ $((n % 30)) -eq 0 ]; then
        if put "$(configmap "$(date -u +%Y-%m-%dT%H:%M:%SZ)")"; then
            [ "$cur" != "$last" ] && echo "ssh-keys: $NS/$NAME: $(fingerprints "$BAKED" | wc -l) baked, $(fingerprints "$INSTALL" | wc -l) from install-config, sshd $(sshd_state), :22 held by $(port22_holder)"
            last=$cur
        fi
    fi
    n=$((n + 1))
    sleep "$INTERVAL"
done
