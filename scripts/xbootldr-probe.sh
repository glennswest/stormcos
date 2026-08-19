#!/bin/bash
# XBOOTLDR discovery test for the stormcos boot design.
# Q1 (plain): does an unmodified systemd-boot list a Type 1 entry that lives on
#             a second GPT partition typed XBOOTLDR rather than on the ESP?
# Q2 (alias): does that still work when the XBOOTLDR partition entry OVERLAPS a
#             byte range also claimed by another partition (the stormblock slab)?
# Fix vs v1: systemd-boot drops entries whose `linux` file does not exist, so
# each entry now points at a real file on its own partition.
set -eu
W=/var/tmp/xbt2
rm -rf $W; mkdir -p $W; cd $W

ESP_GUID=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
XBL_GUID=BC13C2FF-59E6-4262-A352-B275FD6F7172
LINUX_GUID=0FC63DAF-8483-4772-8E79-3D69D8477DE4

cat > patch_gpt.py <<'PYEOF'
# Extend partition #2's last_lba so it swallows partition #3 -> genuine overlap.
import struct, zlib, sys
img, idx, new_last = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
d = bytearray(open(img,'rb').read())
SZ = 512
def hdr_at(lba):
    return lba*SZ
def patch(hdr_off, entries_lba_field_is_abs=True):
    h = d[hdr_off:hdr_off+92]
    assert h[:8] == b'EFI PART', h[:8]
    hdr_size   = struct.unpack_from('<I', h, 12)[0]
    ent_lba    = struct.unpack_from('<Q', h, 72)[0]
    n_ent      = struct.unpack_from('<I', h, 80)[0]
    ent_sz     = struct.unpack_from('<I', h, 84)[0]
    eoff = ent_lba*SZ
    # patch entry `idx` (1-based) last_lba at +40
    e = eoff + (idx-1)*ent_sz
    struct.pack_into('<Q', d, e+40, new_last)
    # recompute entry array CRC
    arr = bytes(d[eoff:eoff+n_ent*ent_sz])
    struct.pack_into('<I', d, hdr_off+88, zlib.crc32(arr) & 0xffffffff)
    # recompute header CRC (field zeroed during computation)
    struct.pack_into('<I', d, hdr_off+16, 0)
    hb = bytes(d[hdr_off:hdr_off+hdr_size])
    struct.pack_into('<I', d, hdr_off+16, zlib.crc32(hb) & 0xffffffff)
    return ent_lba, n_ent, ent_sz
# primary header at LBA1; its alt header LBA is at offset 32
p_alt = struct.unpack_from('<Q', d, hdr_at(1)+32)[0]
patch(hdr_at(1))
patch(hdr_at(p_alt))
open(img,'wb').write(d)
print(f"patched entry #{idx} last_lba -> {new_last} (primary LBA1, backup LBA{p_alt})")
PYEOF

build_disk() {   # $1 = image, $2 = mode
  local IMG=$1 MODE=$2
  rm -f $IMG; truncate -s 300M $IMG
  if [ "$MODE" = plain ]; then
    sfdisk --quiet --label gpt $IMG <<EOF
2048,131072,$ESP_GUID,
133120,131072,$XBL_GUID,
EOF
    XBL_START=133120
  else
    # p2 slab starts at 133120; p3 XBOOTLDR at 165888. Written non-overlapping,
    # then p2's end is patched out to 231423 so it fully contains p3.
    sfdisk --quiet --label gpt $IMG <<EOF
2048,131072,$ESP_GUID,
133120,32768,$LINUX_GUID,
165888,65536,$XBL_GUID,
EOF
    python3 patch_gpt.py $IMG 2 231423
    XBL_START=165888
  fi
  local E=$((2048*512)) X=$((XBL_START*512))

  # ESP: systemd-boot + a control entry pointing at a file that EXISTS
  mformat -i $IMG@@$E -F ::
  mmd -i $IMG@@$E ::/EFI ::/EFI/BOOT ::/loader ::/loader/entries
  mcopy -i $IMG@@$E /usr/lib/systemd/boot/efi/systemd-bootx64.efi ::/EFI/BOOT/BOOTX64.EFI
  printf 'timeout 10\n' > loader.conf; mcopy -i $IMG@@$E loader.conf ::/loader/loader.conf
  head -c 4096 /dev/zero > payload.bin
  mcopy -i $IMG@@$E payload.bin ::/payload.bin
  printf 'title CONTROLONESP\nlinux /payload.bin\n' > esp.conf
  mcopy -i $IMG@@$E esp.conf ::/loader/entries/control.conf

  # XBOOTLDR: the entry under test, with its own real payload file
  mformat -i $IMG@@$X -F ::
  mmd -i $IMG@@$X ::/loader ::/loader/entries
  mcopy -i $IMG@@$X payload.bin ::/payload.bin
  printf 'title PROBEONXBOOTLDR\nlinux /payload.bin\n' > xbl.conf
  mcopy -i $IMG@@$X xbl.conf ::/loader/entries/probe.conf
}

run_ovmf() {
  cp -f /usr/share/edk2/ovmf/OVMF_VARS.fd vars.fd
  timeout 45 qemu-system-x86_64 -machine q35 -m 512 -nographic -no-reboot \
    -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/edk2/ovmf/OVMF_CODE.fd \
    -drive if=pflash,format=raw,unit=1,file=vars.fd \
    -drive format=raw,file=$1 2>&1 || true
}

for MODE in plain alias; do
  echo "########## MODE=$MODE ##########"
  build_disk disk-$MODE.img $MODE
  sfdisk -l disk-$MODE.img 2>/dev/null | sed -n '/Device/,$p'
  run_ovmf disk-$MODE.img > out-$MODE.txt
  # strip ANSI + cursor positioning so titles are greppable
  sed -e 's/\x1b\[[0-9;]*[a-zA-Z]//g' out-$MODE.txt | tr -d '\r' > clean-$MODE.txt
  echo "RESULT CONTROLONESP     = $(grep -c CONTROLONESP     clean-$MODE.txt || true)"
  echo "RESULT PROBEONXBOOTLDR  = $(grep -c PROBEONXBOOTLDR  clean-$MODE.txt || true)"
done
echo "########## DONE ##########"
