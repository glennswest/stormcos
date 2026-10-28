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
4. UFS module port driver status (BSP-only, probably ignore).
5. Whether newer firmware than UEFI v1.2.1 fixes PXE/TFTP.
