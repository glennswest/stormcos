#!/bin/bash
# Does systemd-boot see an XBOOTLDR partition with NO filesystem -- the raw UKI
# written straight into the partition? Control entry on the ESP proves the run.
set -eu
W=/var/tmp/nofs; rm -rf $W; mkdir -p $W; cd $W
ESP=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
XBL=BC13C2FF-59E6-4262-A352-B275FD6F7172
truncate -s 300M d.img
sfdisk --quiet --label gpt d.img <<EOF
2048,131072,$ESP,
133120,131072,$XBL,
EOF
E=$((2048*512)); P2=$((133120*512))
head -c 4096 /dev/zero > payload.bin
mformat -i d.img@@$E -F ::
mmd -i d.img@@$E ::/EFI ::/EFI/BOOT ::/loader ::/loader/entries
mcopy -i d.img@@$E /usr/lib/systemd/boot/efi/systemd-bootx64.efi ::/EFI/BOOT/BOOTX64.EFI
printf 'timeout 10\n' > l.conf; mcopy -i d.img@@$E l.conf ::/loader/loader.conf
mcopy -i d.img@@$E payload.bin ::/payload.bin
printf 'title CONTROLONESP\nlinux /payload.bin\n' > c.conf
mcopy -i d.img@@$E c.conf ::/loader/entries/control.conf
# p2: raw PE image at offset 0, NO filesystem whatsoever
dd if=/usr/lib/systemd/boot/efi/systemd-bootx64.efi of=d.img bs=512 seek=133120 conv=notrunc status=none
echo "--- p2 first bytes (expect MZ, not a FAT boot sector) ---"
dd if=d.img bs=512 skip=133120 count=1 status=none | od -c | head -2
cp -f /usr/share/edk2/ovmf/OVMF_VARS.fd vars.fd
timeout 45 qemu-system-x86_64 -machine q35 -m 512 -nographic -no-reboot \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/edk2/ovmf/OVMF_CODE.fd \
  -drive if=pflash,format=raw,unit=1,file=vars.fd \
  -drive format=raw,file=d.img 2>&1 > o.txt || true
sed -e 's/\x1b\[[0-9;]*[a-zA-Z]//g' o.txt | tr -d '\r' > c.txt
echo "RESULT CONTROLONESP=$(grep -c CONTROLONESP c.txt || true)"
echo "RESULT any-entry-from-p2 = $(grep -ciE 'linux|unified|systemd-boot' c.txt || true) (heuristic)"
echo "--- menu titles seen ---"; grep -oE '[A-Z]{4,}[A-Z-]*' c.txt | sort -u | head -10
