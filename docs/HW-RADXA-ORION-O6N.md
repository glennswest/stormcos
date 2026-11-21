# Hardware port: Radxa Orion O6N (CIX P1 / Sky1)

Research for building stormcos nodes on the Radxa Orion O6N (and notes on
the bigger Orion O6). Compiled 2026-10-28 from web sources; items marked
**verify** need the real board.

## The board

Nano-ITX (120×120), CIX P1 **CD8160** (12-core Armv9: 4×A720 2.6 GHz +
4×A720 2.4 GHz + 4×A520 1.8 GHz), LPDDR5 8–64 GB. Storage: **2× M.2 M-key
2280, each PCIe Gen4 x4 NVMe** (no SATA, no PCIe x16 slot — that is the
bigger O6). NICs: **2× 2.5GbE** — the controller chip is **unpublished
anywhere; verify with `lspci -nn`** (plausibly RTL8125-class → `r8169`).
The O6 instead has 2× 5GbE Realtek RTL8126 (`r8169` ≥ 6.9; rev.b fix in
6.12) plus an x16 (Gen4 x8) slot — for NVMe/TCP-heavy nodes the O6 is the
stronger network platform; the O6N is the denser/cheaper dual-NVMe node.

Sources: [radxa.com/products/orion/o6n](https://radxa.com/products/orion/o6n/),
[docs.radxa.com/en/orion/o6n](https://docs.radxa.com/en/orion/o6n),
[CNX announcement](https://www.cnx-software.com/2025/10/14/radxa-orion-o6n-smaller-cheaper-12-core-armv9-nano-itx-sbc-cix-p1-cd8160-soc/).

## Boot path — what matters for stormboot

- **UEFI (EDK2 in SPI NOR) + ACPI.** The O6 is Arm SystemReady SR v2.5
  certified; the O6N inherits the firmware but has no separate cert. BIOS
  toggles ACPI vs DT; generic/mainline kernels want **ACPI mode** (and the
  "Enable ACPI SCMI" switch for cpufreq).
- **PXE/TFTP is broken in firmware** (UEFI v1.2.1: DHCP works, no TFTP
  request ever leaves; [forum](https://forum.radxa.com/t/pxe-boot-uefi-v1-2-1/30866),
  [orion-o6/firmware#10](https://github.com/orion-o6/firmware/issues/10)).
  **UEFI HTTP boot works** — so a stormcos node here boots via **UEFI HTTP
  boot** (stormboot would need to serve the claim over HTTP) **or
  boot-from-NVMe**, which matches the golden-clone model anyway and is the
  recommended path.
- Secure Boot exists and can be disabled; custom key enrollment
  undocumented (**verify**).
- Community firmware: [github.com/orion-o6/firmware](https://github.com/orion-o6/firmware),
  CIX `edk2-cix` releases.

## Kernel

Because the firmware is UEFI+ACPI, a **generic arm64 kernel boots with the
whole headless-server set working**: PCIe via ACPI/ECAM, NVMe, XHCI USB,
Realtek NICs. SoC-specific (Sky1) support upstream:
base/DT/mailbox/clock in 6.17, I2C/I3C 6.18, pinctrl + `pci-sky1` 6.19,
GPIO/reset/power-domain 7.1, **CPU DVFS 7.2** (via SCMI); USB(cdns3) under
review; the SoC GMAC is "won't do" upstream (the boards use discrete
Realtek PCIe NICs). GPU/NPU/VPU/audio: irrelevant headless.
Tracker: [cixtech/linux-mainline wiki](https://github.com/cixtech/linux-mainline/wiki).

BSP (only if ever needed): `radxa/kernel` branches — 6.1 DT
(`cix_beta2_radxa_dev`), 6.6 ACPI (`cix_p1_radxa_acpi_beta_dev`), 6.6
DT+ACPI 2025Q3; CIX says BSP base is 6.6.89. Radxa's Debian 13 path uses a
mainline 7.0-rc kernel + CIX dkms for NPU/VPU. Community trees:
`armbian/linux-cix`, `Sky1-Linux` org,
[JammyZhou info hub](https://github.com/JammyZhou/radxa-orion-o6-info-hub).

**Recommendation: generic arm64 ≥ 6.17 in ACPI mode (≥ 7.2 for DVFS); no
vendor kernel needed for a storage node.**

**Checked 2026-10-29 (#666):** Fedora's signed `7.2.13-200.fc44.aarch64` has
all of it: `ARCH_CIX=y`, `PCI_SKY1_HOST=y`, `PINCTRL_SKY1=y`, `CIX_MBOX=m`,
`ACPI`, `EFI_STUB`, `ARM_SCMI_PROTOCOL=y`, `ARM_SCMI_CPUFREQ=m`, `R8169=m`,
`NVME_TCP=m`, `BLK_DEV_UBLK=m`, PL011 and 8250 serial, and it even ships
`dtb/cix/sky1-orion-o6.dtb`. linux-firmware carries 43 `rtl_nic/` files. So
stormcos uses Fedora's kernel, signed, as on x86_64:
`GOLDEN_ARCH=aarch64 KERNEL=<n-v-r> ONLY="kernel-rpms modules gpu misc"`, and
`deploy/kernel-requirements-aarch64.txt` holds the O6N's options.

## Config fragment (headless NVMe/TCP node, built-in for netboot)

```
CONFIG_EFI=y
CONFIG_EFI_STUB=y
CONFIG_ACPI=y
CONFIG_ARCH_CIX=y                      # >=6.17
CONFIG_ARM_SCMI_PROTOCOL=y
CONFIG_ARM_SCMI_CPUFREQ=y              # with BIOS "Enable ACPI SCMI"
CONFIG_ARM64_ACPI_PARKING_PROTOCOL=y   # used by testers; necessity unverified
CONFIG_PINCTRL_SKY1=y                  # >=6.19 (on-SoC peripherals / DT)
CONFIG_PCI=y
CONFIG_PCI_SKY1_HOST=y                 # >=6.19; only the DT path (ACPI = ECAM)
CONFIG_BLK_DEV_NVME=y
CONFIG_NVME_TCP=y                      # storage traffic
CONFIG_R8169=y                         # RTL8126 (O6, >=6.9) / likely O6N NIC
CONFIG_USB_XHCI_HCD=y
```

## Open items (need the board)

1. `lspci -nn` → confirm the 2.5GbE controller (and that `r8169` binds).
2. Confirm UEFI HTTP boot end to end with a stormboot-served image.
3. Secure Boot key enrollment (if we ever want signed stormcos boots).
4. ~~UFS module port driver status~~: hardware v1.20 drops the UFS module, so it is ignored.
5. Whether newer firmware than UEFI v1.2.1 fixes PXE/TFTP.

## The port: who does what (stormcos#665)

The owner asked for the O6N as a stormcos node (2026-10-28). stormcos#665 is
the umbrella. Each piece is its own issue, in the order a boot needs them:

| Piece | Issue | What |
|---|---|---|
| Kernel goldens | done: stormcos#666, stormcentral#1153, stormblock#514 (golden-*-09971dc84255 at 7.2.15-200.fc44, initramfs blob-f5d91ab282a5d3a8) | Fedora's signed aarch64 kernel: kernel-rpms, modules, gpu, misc via `GOLDEN_ARCH=aarch64`; `r8169` + linux-firmware `rtl_nic`, ACPI boot; the initramfs from an aarch64 stormblock |
| Arch dimension | done: stormcentral#1118 (c10025e) | aarch64 goldens of every component (`aarch64-unknown-linux-musl`, cross-built on buildbox2 first), an arm64 build path, an arm64 release flavour from `release wave` |
| Special goldens for aarch64 | stormcos#1489 (open, P1) | stormpump, fedora, the control plane, stormblock/registry and the network flavour staged for `GOLDEN_ARCH=aarch64`; build-goldens.sh refuses them today, so no arm64 release can be composed |
| Boot path | stormbootx#172 | stormbootx-arm64 from a USB stick or UEFI HTTP boot (no TFTP), our Realtek driver in the arm64 media |
| UEFI NIC driver | stormnic-realtek#2 | build for `aarch64-unknown-uefi`; confirm the NIC chip |
| Pallet loader | stormuefi#69 | `BOOTAA64.EFI` |
| Test machine with no BMC | stormcentral#1119 (closed) | power and reboot through stormbootx's API, Wake-on-LAN, logs over the network (stormblock#477) |
| Stick updater | stormcos#671 | arm64 nodes run `bin/stormbootx-stick-arm64` from the stormbootx-stick golden |
| GPU and NPU | stormcos#669 | later, once the node runs |

**In scope now:**
- **Storage:** both M.2 NVMe use the stock `nvme` driver. The slab goes on
  one and data on the other, as on x86 nodes, and stormdrive reads NVMe
  health over the admin commands (no SES, no SATA).
- **Network:** the 2.5GbE ports through `r8169`, in Fedora's kernel. No driver
  of our own unless `lspci -nn` shows a chip it doesn't support.
- **USB-A:** xHCI.

**Not depended on:** USB-C (cdns3, still in upstream review). **Out of scope:**
display, audio, VPU, Wi-Fi (the node is headless).

**First step, on the board (the owner's):** boot any arm64 Linux (Fedora 44
aarch64 live/USB) and send `lspci -nn` and
`dmesg | grep -iE 'r8169|eth|nvme'`. That settles open item 1.

The umbrella closes when the O6N boots a release from the arm64 flavour and
passes its install checks.
