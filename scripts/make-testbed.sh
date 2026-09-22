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
        echo "  $id $name already exists — leaving it alone"
        continue
    fi
    echo "  creating $id $name ($ed)"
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
done

echo
echo "created. Each VM still needs a boothost synonym before it can boot a release:"
echo
echo "  the synonym is keyed on the Dell's *service tag*, and a VM has none."
echo "  Its stable identity here is the MAC on net0:"
echo
ssh -n "$PVE" "for id in 140 141 142 143; do
    qm config \$id 2>/dev/null | sed -n \"s/^net0: virtio=\\([^,]*\\).*/  \$id \\1/p\"
done"
echo
echo "  Decide what a VM's boothost key is (stormcos#46) before pointing"
echo "  releases at these, rather than inventing one per machine by hand."
