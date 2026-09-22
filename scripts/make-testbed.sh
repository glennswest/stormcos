#!/usr/bin/env bash
# Four VMs on pve: two for the cilium edition, two for flowsdn.
#
# Multi-node is the case single-node cannot test, and it is where the two
# editions actually differ. A pod network on one node is a bridge and some
# veths; on two it is encapsulation, an agent that has to agree with another
# agent about who owns which address, and a datapath that has to survive one
# of them restarting. Cilium and flowsdn both claim to do that, and only a
# second node asks the question.
#
# Two per edition rather than one, and both editions at once rather than one
# after the other: a difference seen between two runs on one pair is as
# likely to be the run as the edition.
#
#   scripts/make-testbed.sh            create them
#   scripts/make-testbed.sh --destroy  remove them
#
# Env: PVE (default root@pve.g8.lo), BRIDGE (vmbr0), DISK (32G),
#      CORES (4), MEMORY (8192), STORE (local-lvm)
set -euo pipefail

# `ssh -n` throughout, not decoration: ssh reads stdin, and inside a
# `while read` loop fed by a pipe that stdin is the loop's own input. The
# first ssh swallowed the remaining three nodes and exactly one VM was
# created, with no error anywhere.

PVE="${PVE:-root@pve.g8.lo}"
BRIDGE="${BRIDGE:-vmbr0}"
DISK="${DISK:-32G}"
CORES="${CORES:-4}"
MEMORY="${MEMORY:-8192}"
STORE="${STORE:-local-lvm}"

# Fixed ids, so this is repeatable and so a second run does not create a
# second set. 140-143 is clear of everything on the box today.
#
# The name carries the edition because it is the only thing a person reading
# `qm list` will have to go on, and the whole point of the pair is telling
# them apart.
NODES="
140|stormcos-cil-1|cilium
141|stormcos-cil-2|cilium
142|stormcos-flow-1|flowsdn
143|stormcos-flow-2|flowsdn
"

if [ "${1:-}" = "--destroy" ]; then
    echo "$NODES" | while IFS='|' read -r id name ed; do
        [ -n "$id" ] || continue
        echo "destroying $id $name"
        ssh -n "$PVE" "qm stop $id --skiplock 1 >/dev/null 2>&1 || true; qm destroy $id --purge 1 >/dev/null 2>&1 || true"
    done
    exit 0
fi

echo "$NODES" | while IFS='|' read -r id name ed; do
    [ -n "$id" ] || continue
    if ssh -n "$PVE" "qm status $id >/dev/null 2>&1"; then
        echo "  $id $name exists — checking its identity"
    else
        echo "  creating $id $name ($ed)"
        make_it=yes
    fi
    if [ "${make_it:-}" = yes ]; then
    # UEFI, because that is how a stormcos node boots: stormuefi reads the
    # ESP and the boot pallet. A SeaBIOS VM cannot boot one of these images
    # at all, and the failure is a black screen rather than a message.
    #
    # q35 and virtio-scsi-single to match the Dell as closely as a VM can —
    # the point of the testbed is to find things that are true of stormcos,
    # not things that are true of the emulated chipset.
    ssh -n "$PVE" "qm create $id \
        --name $name \
        --bios ovmf --machine q35 \
        --cores $CORES --memory $MEMORY \
        --ostype l26 \
        --scsihw virtio-scsi-single \
        --net0 virtio,bridge=$BRIDGE \
        --tags stormcos,$ed \
        --description 'stormcos $ed edition testbed — see stormcos/scripts/make-testbed.sh'"
    ssh -n "$PVE" "qm set $id --efidisk0 $STORE:1,efitype=4m,pre-enrolled-keys=0"
    ssh -n "$PVE" "qm set $id --scsi0 $STORE:${DISK%G}"
    # Disk first, network second. A node that has never been installed has
    # nothing on its disk and falls through to PXE; once it has a release it
    # boots that without asking the network. Same order as the Dell.
    ssh -n "$PVE" "qm set $id --boot order='scsi0;net0'"
    fi
    unset make_it
    # The machine's identity, which is what `boothost/<key>` is keyed on.
    #
    # On a Dell that key is the service tag, read from SMBIOS type 1 serial.
    # Proxmox leaves that field empty and sets only a uuid, so a VM had no
    # key at all and could not be assigned a release (#46). The initramfs
    # now falls back to the UUID, which means these boot without this line —
    # but `boothost/28bae105-e4e5-4a83-99ff-f20f0aecde8e` is not something a
    # person can read in a list, and this testbed exists to be read.
    #
    # So the serial is set to the VM's own name. It lands in exactly the
    # field a service tag occupies on hardware, so the node reads it the
    # same way with no special case for virtualisation, and the synonym
    # becomes `boothost/stormcos-flow-1`.
    #
    # base64 because Proxmox requires it for this field. The uuid is carried
    # forward rather than re-set: replacing smbios1 wholesale would give the
    # machine a new uuid, and a machine whose identity changes when you name
    # it is not one you can point a release at.
    uuid=$(ssh -n "$PVE" "qm config $id | sed -n 's/^smbios1:.*uuid=\([^,]*\).*/\1/p'")
    b64=$(printf %s "$name" | base64 | tr -d '\n')
    if [ -n "$uuid" ]; then
        ssh -n "$PVE" "qm set $id --smbios1 uuid=$uuid,serial=$b64,base64=1"
    else
        ssh -n "$PVE" "qm set $id --smbios1 serial=$b64,base64=1"
    fi
done

echo
echo "created. Each carries its name as its SMBIOS serial, which is the field a"
echo "service tag occupies on hardware — so the node reads its own key the same"
echo "way whether it is a Dell or a VM (#46)."
echo
echo "Point each one at a release:"
echo
echo "$NODES" | while IFS='|' read -r id name ed; do
    [ -n "$id" ] || continue
    echo "  curl -s -X PUT -H 'Content-Type: application/json' \\"
    echo "    -d '{\"volume\":\"stormcos-sno-<version>\",\"label\":\"<version>\"}' \\"
    echo "    \$ENGINE/api/v1/synonyms/boothost/$name"
done
echo
echo "The two editions need two releases: build each with EDITION=cilium and"
echo "EDITION=flowsdn, and give each pair the matching one."
