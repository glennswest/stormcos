#!/bin/bash
# A/B by GPT type-GUID flip.
# try_gpt() returns the FIRST partition entry matching the XBOOTLDR type GUID,
# so A/B could be a pointer flip: two partitions, only one wearing the XBOOTLDR
# type at a time. Tests:
#   caseA  : p2=XBOOTLDR(SLOTA), p3=inert(SLOTB)   -> expect SLOTA only
#   caseB  : p2=inert(SLOTA),    p3=XBOOTLDR(SLOTB)-> expect SLOTB only  (the flip)
#   caseBOTH: both typed XBOOTLDR                  -> expect first-wins (SLOTA)
set -eu
W=/var/tmp/abflip; rm -rf $W; mkdir -p $W; cd $W

ESP=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
XBL=BC13C2FF-59E6-4262-A352-B275FD6F7172
INERT=0FC63DAF-8483-4772-8E79-3D69D8477DE4   # plain Linux fs: nothing boot-scans it

build() {  # $1=img  $2=type-for-p2  $3=type-for-p3
  local IMG=$1 T2=$2 T3=$3
  rm -f $IMG; truncate -s 300M $IMG
  sfdisk --quiet --label gpt $IMG <<EOF
2048,131072,$ESP,
133120,131072,$T2,
264192,131072,$T3,
EOF
  local E=$((2048*512)) P2=$((133120*512)) P3=$((264192*512))
  head -c 4096 /dev/zero > payload.bin

  mformat -i $IMG@@$E -F ::
  mmd -i $IMG@@$E ::/EFI ::/EFI/BOOT ::/loader ::/loader/entries
  mcopy -i $IMG@@$E /usr/lib/systemd/boot/efi/systemd-bootx64.efi ::/EFI/BOOT/BOOTX64.EFI
  printf 'timeout 10\n' > loader.conf; mcopy -i $IMG@@$E loader.conf ::/loader/loader.conf
  mcopy -i $IMG@@$E payload.bin ::/payload.bin
  printf 'title CONTROLONESP\nlinux /payload.bin\n' > c.conf
  mcopy -i $IMG@@$E c.conf ::/loader/entries/control.conf

  for spec in "$P2:SLOTA" "$P3:SLOTB"; do
    local off=${spec%%:*} name=${spec##*:}
    mformat -i $IMG@@$off -F ::
    mmd -i $IMG@@$off ::/loader ::/loader/entries
    mcopy -i $IMG@@$off payload.bin ::/payload.bin
    printf "title %s\nlinux /payload.bin\n" "$name" > s.conf
    mcopy -i $IMG@@$off s.conf ::/loader/entries/slot.conf
  done
}

run() {
  cp -f /usr/share/edk2/ovmf/OVMF_VARS.fd vars.fd
  timeout 45 qemu-system-x86_64 -machine q35 -m 512 -nographic -no-reboot \
    -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/edk2/ovmf/OVMF_CODE.fd \
    -drive if=pflash,format=raw,unit=1,file=vars.fd \
    -drive format=raw,file=$1 2>&1 || true
}

probe() { # $1=label $2=t2 $3=t3
  echo "===== $1 (p2=$2 p3=$3) ====="
  build d.img "$2" "$3"
  run d.img > o.txt
  sed -e 's/\x1b\[[0-9;]*[a-zA-Z]//g' o.txt | tr -d '\r' > c.txt
  echo "  CONTROLONESP=$(grep -c CONTROLONESP c.txt || true)  SLOTA=$(grep -c SLOTA c.txt || true)  SLOTB=$(grep -c SLOTB c.txt || true)"
}

probe caseA    "$XBL"   "$INERT"
probe caseB    "$INERT" "$XBL"
probe caseBOTH "$XBL"   "$XBL"
echo "===== DONE ====="
