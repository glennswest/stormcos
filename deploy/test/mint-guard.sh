#!/usr/bin/env bash
# The shipped stormcert-agent honours STORMCERT_MINT_GUARD (#1711, stormcert#190, #196, #197)
# and restores tier-0 from the CA escrow (#1726, stormcert#205).
#
#   deploy/test/mint-guard.sh <path to stormcert-agent>
#
# stage-build.sh runs it on the rustkube-apiserver golden's usr/bin/stormcert-agent
# (the agent every node runs; stormpump's stormcert unit sets the guard). It runs
# the two tier-0 creators the image starts on every boot, `serving` (which makes
# the node CA when there is none) and `keypair --name sa-token`, exactly as
# stormcert.toml does, against handover records shaped as stormblock writes them
# (src/drive/handover.rs Record):
#
#   local-only boot, empty tier-0   refused, non-zero, nothing but lock files left
#   install boot, empty tier-0      the node CA, serving pair and SA key are minted
#   claimed boot, empty tier-0      minted: slabs name nvme-tcp:// and stormblock's
#                                   local-disk.json says `none` (a diskless machine)
#   fallback boot, empty tier-0     refused: forge1 2026-12-03, diskless from the
#                                   appliance while its own drive's data half is
#                                   `failed` (stormcert#197)
#   upgrade boot, empty tier-0      refused, nothing created: `install` with an
#                                   `installed` report that adopted the node's data
#                                   half (stormcert#196)
#   upgrade boot, full tier-0       the node CA and SA key are kept
#   local-only boot, full tier-0    the node CA and SA key are byte-identical, the
#                                   serving pair is re-issued from the same CA
#
# And the escrow, as 30-kube's stormcert unit sets it (STORMCERT_ESCROW, and
# STORMCERT_ESCROW_KEY because a build VM has no TPM):
#
#   install boot, escrow set        minted, and escrow.json written with no key
#                                   in the clear
#   tier-0 erased, local boot       `CA restored from escrow`: the same node CA,
#                                   CA key and SA key, and the serving pair from
#                                   before still verifies
#   escrow gone too, local boot     refused by the mint guard, nothing created
#
# forge1 2026-12-03: a cold power-on mounted the kept stormcert-data empty on a
# local boot, `init` read "no CA" as a new node, and every certificate issued from
# the Nov 27 CA died. An agent without the guard ignores the variable; this check
# is what refuses an apiserver golden staged from such a stormcert.
set -euo pipefail
AGENT=${1:?usage: mint-guard.sh <stormcert-agent>}
[ -x "$AGENT" ] || { echo "FAIL: no executable stormcert-agent at $AGENT" >&2; exit 1; }
WORK=$(mktemp -d "${TMPDIR:-/tmp}/mint-guard.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
fail() { echo "FAIL: $*" >&2; exit 1; }

# Each record in its own directory: the agent reads stormblock's local-disk
# report beside it (/run/stormblock/local-disk.json on a node, stormcert#197).
rec() { mkdir -p "$WORK/$1"; cat > "$WORK/$1/handover.json"; }
disk() { cat > "$WORK/$1/local-disk.json"; }
rec local << 'J'
{"slabs":["/dev/sda3","/dev/sda4"],"devices":[{"dev_id":0,"volume":"root"}],"local_boot":"/dev/sda","engine_version":"19.0.0"}
J
rec install << 'J'
{"slabs":["nvme-tcp://192.168.30.10:4420/nqn.2024-01.io.storm:forge"],"devices":[],"flow_over":{"disk":"/dev/sda","system_slab":"/dev/sda3","data_slab":"/dev/sda4"},"local_boot":"/dev/sda","install":{"boothost":"b","host":"h","volume":"v"}}
J
# An install over the node's own disk (stormblock image::install::Report as
# `installed`): it adopted the data half, so tier-0 is that half's, not new.
rec upgrade << 'J'
{"slabs":["nvme-tcp://192.168.30.10:4420/nqn.2024-01.io.storm:forge","/dev/sda3"],"devices":[],"local_boot":"/dev/sda","install":{"boothost":"b","host":"h","volume":"v"},"installed":{"version":"14.13","previous":"14.12","adopted":23,"kept":["stormcert-data","fastetcd-data"],"aside":[],"migrations":[]}}
J
# A diskless machine claimed from the appliance: no drive of its own carries slabs.
rec claimed << 'J'
{"slabs":["nvme-tcp://192.168.30.10:4420/nqn.2024-01.io.storm:forge"],"devices":[{"dev_id":0,"volume":"root"}]}
J
disk claimed << 'J'
{"state":"none","drive":null,"reason":"no local drive carries stormblock slabs","from":"initramfs"}
J
# forge1's 13:47Z fallback: the root failed over its own torn data half, and it
# ran from the appliance's image with the install's ticket and nothing laid.
rec fallback << 'J'
{"slabs":["nvme-tcp://192.168.31.202:4420/nqn.2024-01.io.storm:forge"],"devices":[{"dev_id":0,"volume":"root"}],"install":{"boothost":"b","host":"forge1","volume":"v"}}
J
disk fallback << 'J'
{"state":"failed","drive":"/dev/sda","reason":"DATA HALF UNREADABLE: the records of data slab 7d729055 on /dev/ublkb65535 do not read","from":"boot-local"}
J

# stormcert.toml's stormcert-init and stormcert-sa, with a test tier-0.
mint() { # RECORD TIER0
    STORMCERT_MINT_GUARD="$1" "$AGENT" --tier0 "$2" serving --cn apiserver \
        --dns kubernetes,kubernetes.default,localhost --ip 10.96.0.1,127.0.0.1 \
        --node-names --out-dir "$2" > "$2.log" 2>&1 || return 1
    STORMCERT_MINT_GUARD="$1" "$AGENT" --tier0 "$2" keypair --name sa-token \
        --out-dir "$2" >> "$2.log" 2>&1
}
# Everything in tier-0 that is not a lock file.
made() { find "$1" -type f ! -name '*.lock' ! -name '.lock*' | LC_ALL=C sort; }

# 1. Local-only boot of an installed disk, tier-0 empty: refuse, create nothing.
mkdir "$WORK/t-local"
if mint "$WORK/local/handover.json" "$WORK/t-local"; then
    cat "$WORK/t-local.log" >&2
    fail "a local-only boot with an empty tier-0 minted (the agent has no mint guard: stormcert < 5b71ddd, stormcert#190)"
fi
grep -q 'mint guard' "$WORK/t-local.log" || { cat "$WORK/t-local.log" >&2; fail "local-only refusal does not name the mint guard"; }
[ -z "$(made "$WORK/t-local")" ] || fail "local-only refusal left files in tier-0: $(made "$WORK/t-local" | tr '\n' ' ')"
echo "   mint guard: local-only boot, empty tier-0 -> refused, nothing created"

# 2./3. Install and claimed boots, tier-0 empty: mint.
for kind in install claimed; do
    mkdir "$WORK/t-$kind"
    mint "$WORK/$kind/handover.json" "$WORK/t-$kind" || { cat "$WORK/t-$kind.log" >&2; fail "$kind boot with an empty tier-0 did not mint"; }
    [ -s "$WORK/t-$kind/node-ca.crt.pem" ] || fail "$kind boot: no node-ca.crt.pem"
    ls "$WORK/t-$kind" | grep -q '^sa-token' || fail "$kind boot: no sa-token key"
    echo "   mint guard: $kind boot, empty tier-0 -> minted"
done

# 3a. forge1's fallback, tier-0 empty (stormcert#197): refuse, create nothing.
mkdir "$WORK/t-fallback"
if mint "$WORK/fallback/handover.json" "$WORK/t-fallback"; then
    cat "$WORK/t-fallback.log" >&2
    fail "a diskless boot of a machine whose own data half failed minted (the agent lacks stormcert#197: forge1's 12-03 path)"
fi
grep -q 'mint guard' "$WORK/t-fallback.log" || { cat "$WORK/t-fallback.log" >&2; fail "fallback refusal does not name the mint guard"; }
[ -z "$(made "$WORK/t-fallback")" ] || fail "fallback refusal left files in tier-0: $(made "$WORK/t-fallback" | tr '\n' ' ')"
echo "   mint guard: diskless from the appliance, own data half failed (forge1 12-03), empty tier-0 -> refused, nothing created"

# 3b. Upgrade boot, tier-0 empty (stormcert#196): refuse, create nothing.
mkdir "$WORK/t-upgrade"
if mint "$WORK/upgrade/handover.json" "$WORK/t-upgrade"; then
    cat "$WORK/t-upgrade.log" >&2
    fail "an upgrade boot with an empty tier-0 minted (the agent lacks stormcert#196: an adopted data half is not a new node)"
fi
grep -q 'mint guard' "$WORK/t-upgrade.log" || { cat "$WORK/t-upgrade.log" >&2; fail "upgrade refusal does not name the mint guard"; }
[ -z "$(made "$WORK/t-upgrade")" ] || fail "upgrade refusal left files in tier-0: $(made "$WORK/t-upgrade" | tr '\n' ' ')"
echo "   mint guard: upgrade boot (data half adopted), empty tier-0 -> refused, nothing created"

# 4. Local-only boot with tier-0 present (every warm reboot): keep it.
cp -a "$WORK/t-install" "$WORK/t-full"
ca0=$(sha256sum < "$WORK/t-full/node-ca.crt.pem")
sa0=$(cat "$WORK/t-full"/sa-token.key | sha256sum)
mint "$WORK/local/handover.json" "$WORK/t-full" || { cat "$WORK/t-full.log" >&2; fail "local-only boot with a full tier-0 failed"; }
[ "$(sha256sum < "$WORK/t-full/node-ca.crt.pem")" = "$ca0" ] || fail "local-only boot with a full tier-0 changed the node CA"
[ "$(cat "$WORK/t-full"/sa-token.key | sha256sum)" = "$sa0" ] || fail "local-only boot with a full tier-0 changed the SA key"
srv="$WORK/t-full/apiserver.crt"
[ -s "$srv" ] || fail "local-only boot with a full tier-0: no apiserver serving certificate"
openssl verify -CAfile "$WORK/t-full/node-ca.crt.pem" "$srv" > /dev/null \
    || fail "the serving certificate is not issued by the kept node CA"
echo "   mint guard: local-only boot, full tier-0 -> node CA and SA key kept, serving from the same CA"

# 5. Upgrade boot with tier-0 present (every upgrade): keep it.
cp -a "$WORK/t-install" "$WORK/t-upfull"
mint "$WORK/upgrade/handover.json" "$WORK/t-upfull" || { cat "$WORK/t-upfull.log" >&2; fail "upgrade boot with a full tier-0 failed"; }
[ "$(sha256sum < "$WORK/t-upfull/node-ca.crt.pem")" = "$ca0" ] || fail "upgrade boot with a full tier-0 changed the node CA"
[ "$(cat "$WORK/t-upfull"/sa-token.key | sha256sum)" = "$sa0" ] || fail "upgrade boot with a full tier-0 changed the SA key"
echo "   mint guard: upgrade boot, full tier-0 -> node CA and SA key kept"

# 6.-8. The CA escrow (#1726, stormcert#205), with the unit's variables: the
# escrow directory, a key file off tier-0 and off the escrow (no TPM here),
# and no wait for a late drive.
ESC="$WORK/escrow"; KEY="$WORK/system-data/stormcert/escrow.key"
mkdir "$ESC"
emint() { # RECORD TIER0
    STORMCERT_ESCROW="$ESC" STORMCERT_ESCROW_KEY="$KEY" STORMCERT_ESCROW_TPM="$WORK/no-tpm" \
        STORMCERT_ESCROW_WAIT=0 mint "$@"
}
# 6. A fresh install mints and escrows.
mkdir "$WORK/t-esc"
emint "$WORK/install/handover.json" "$WORK/t-esc" || { cat "$WORK/t-esc.log" >&2; fail "install boot with an escrow did not mint"; }
[ -s "$ESC/escrow.json" ] || { cat "$WORK/t-esc.log" >&2; fail "install boot: no escrow.json in the escrow (the agent lacks stormcert#205's --escrow)"; }
! grep -q 'PRIVATE KEY' "$ESC/escrow.json" || fail "the escrow holds a private key in the clear"
[ -s "$KEY" ] || fail "no escrow key file at STORMCERT_ESCROW_KEY"
ca1=$(sha256sum < "$WORK/t-esc/node-ca.crt.pem"); cak1=$(sha256sum < "$WORK/t-esc/node-ca.key.pem")
sa1=$(cat "$WORK/t-esc"/sa-token.key | sha256sum)
cp "$WORK/t-esc/apiserver.crt" "$WORK/apiserver-before.crt"
echo "   escrow: install boot -> minted, escrow.json written, no key in the clear"

# 7. stormcert-data erased (the erase word), then a local boot: the same CA.
rm -rf "$WORK/t-esc"; mkdir "$WORK/t-esc"
emint "$WORK/local/handover.json" "$WORK/t-esc" || { cat "$WORK/t-esc.log" >&2; fail "tier-0 erased with the escrow present: the local boot did not restore"; }
grep -q 'CA restored from escrow' "$WORK/t-esc.log" || { cat "$WORK/t-esc.log" >&2; fail "tier-0 erased: no 'CA restored from escrow'"; }
[ "$(sha256sum < "$WORK/t-esc/node-ca.crt.pem")" = "$ca1" ] || fail "restored from escrow: a different node CA certificate"
[ "$(sha256sum < "$WORK/t-esc/node-ca.key.pem")" = "$cak1" ] || fail "restored from escrow: a different node CA key"
[ "$(cat "$WORK/t-esc"/sa-token.key | sha256sum)" = "$sa1" ] || fail "restored from escrow: a different SA key, every token would die"
openssl verify -CAfile "$WORK/t-esc/node-ca.crt.pem" "$WORK/apiserver-before.crt" > /dev/null \
    || fail "the serving certificate issued before the erase does not verify under the restored CA"
echo "   escrow: tier-0 erased, local boot -> CA restored from escrow, same CA, CA key and SA key; old pairs verify"

# 8. The escrow gone too: refused, nothing created.
rm -rf "$WORK/t-esc"; mkdir "$WORK/t-esc"
rm -f "$ESC/escrow.json"
if emint "$WORK/local/handover.json" "$WORK/t-esc"; then
    cat "$WORK/t-esc.log" >&2
    fail "tier-0 and the escrow both gone: the local boot minted a new CA"
fi
grep -q 'mint guard' "$WORK/t-esc.log" || { cat "$WORK/t-esc.log" >&2; fail "escrow-gone refusal does not name the mint guard"; }
[ -z "$(made "$WORK/t-esc")" ] || fail "escrow-gone refusal left files in tier-0: $(made "$WORK/t-esc" | tr '\n' ' ')"
echo "   escrow: tier-0 and the escrow gone, local boot -> refused, nothing created"
echo "PASS mint-guard"
