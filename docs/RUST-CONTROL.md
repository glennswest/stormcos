# Rust control container plan

Status: integration plan for [#1698](https://github.com/glennswest/stormcos/issues/1698), 2026-11-29. [stormshell-admin](https://github.com/glennswest/stormshell-admin) builds a nonadmin Rust app base first ([#2](https://github.com/glennswest/stormshell-admin/issues/2)), then derives its admin image from that base digest ([#1](https://github.com/glennswest/stormshell-admin/issues/1)). StormCOS owns golden composition, node mounts, release tests and cutover. The shipped control container is still the Fedora-based image described in [CONTROL.md](CONTROL.md). No Rust replacement image or acceptance result exists yet.

## Target

Provide the same per-node maintenance environment with Rust-written runtime executables. `ssh root@<node>` and the node console must remain usable when the apiserver or a service is down. Retain the current host network, PID and device view, full node-service capabilities, read-only module tree, logs, node state and PKI mounts, and the kept `/root` and `/maint` volume. A release must not switch its login root until each critical operation below works on the candidate image.

“All Rust” covers the control image's executable userspace: login daemon, interactive shell, maintenance utilities and runtime helpers. Configuration, keys, data files, the Linux kernel and firmware are not executables in this scope. The image must contain no Fedora package manager, OpenSSH, Bash, Python or C command-line tools. Platform CLIs (`sc`, `stormblock`, `stormdrive`, `sbregistry`) remain mounted from their own images only after their executable provenance is checked as Rust; any exception joins the replacement inventory. The control image does not copy or fork them.

## Functional inventory

| Surface | Current path | Rust replacement acceptance |
| --- | --- | --- |
| Remote login | OpenSSH `sshd`, `sshd-unit.sh` | Key-only SSH to root; baked and install-config authorized keys; per-node persistent host keys; PTY and non-PTY sessions; restart and port-22 collision behavior. |
| Console | `console-login`, `agetty`, Bash | Login and interactive shell on serial and VGA VTs; line editing, terminal mode, signals, command execution and error reporting; reboot/poweroff through PID 1. |
| Shell and scripts | Bash, Python, coreutils, find/grep/sed/awk, tar/gzip/xz, curl, less and Vim | Preserve maintenance workflows currently relied on, including scripts in `/maint`; settle the shell/script contract before retiring interpreters. Do not install a command name that merely rejects its normal work. |
| Kernel modules | Fedora kmod | Use the Rust `kmod` binary and links from [stormkernel-kmod#1](https://github.com/glennswest/stormkernel-kmod/issues/1); prove listing, metadata, dependency load and busy unload against the mounted module tree. |
| Hardware discovery | `lspci`, `lsusb`, `lsscsi`, `ip`, `ethtool` | Show PCI bridges/devices, USB topology, SCSI hosts/disks, NIC settings and link state from host devices and kernel interfaces. |
| Storage maintenance | `sg3_utils`, `smartctl`, `nvme` | Preserve SCSI inquiry/map/format, SMART health, NVMe identification and required admin/firmware operations on supported test hardware. |
| BMC and NIC firmware | `ipmitool`, `mstflint` family | Preserve BMC inspection/control and Mellanox query/configuration/flash/reset/link operations, with device-specific tests and error evidence. |
| Host services | `tlshd`, time/network helpers, `ssh-keys-report.sh` | Preserve RPC-over-TLS handshake service, host inspection and reported SSH key set. No shell script remains in the runtime path. |

The commands in [CONTROL.md](CONTROL.md) and `FEDORA_PACKAGES` in `deploy/build-goldens.sh` are the migration inventory. `stormcos_qa` must compare every operation used by present gates and real hardware maintenance. A command is absent from the candidate until it works; the Fedora image remains active until the whole container passes.

## Image and integration

Build a sealed control golden from pinned Rust source revisions and data files, with executable provenance and digest for each binary. Keep current `fedora-base`/`fedora` and `20-fedora` image names during comparison; change release recipe and unit names only at cutover so old and new releases remain coherent. `stormpump` continues supervising SSH and console services. Use existing `control-data` for kept files and node host keys, with the same read-only mounts and capabilities. The Rust login process must not read authorization from kept `/root` keys; authorized keys remain the baked and install-config paths that the key reporter exposes.

The candidate admin root comes from stormshell-admin's pinned nonadmin base and is staged separately by StormCOS. Verify the base as a non-root user-app image, then verify the derived admin image. Remove the Fedora root from a release only after VM and hardware rounds prove SSH, console, node CLI, modules and hardware access, kept-data persistence across update and reinstall, and recovery with the apiserver unavailable. No command may invoke an old Fedora binary as a hidden fallback.

## Work order and proof

1. Inventory every command invoked by boot units, tests and documented maintenance procedures; name its observable behavior and required machine/device. Capture current-image reference output and errors.
2. Receive Rust SSH/login, terminal shell and base inspection commands from stormshell-admin with their host tests and candidate root. Keep the shipped Fedora login active while comparing both.
3. Integrate module, PCI/USB/SCSI/NVMe/SMART/network/BMC and firmware functions from stormshell-admin and stormkernel-kmod. Require hardware proof before claiming them.
4. Verify key lifetime, PTY behavior, scripts, modules, NIC and storage operations, firmware identification and node CLI access in one recorded VM plus hardware matrix.
5. Switch the release image only when the full matrix passes; then remove the old Fedora runtime recipe and packages in the same change. Record image digest, release, install IDs and commands observed on the node.

The proposed Bash replacement is the Rust [brush](https://github.com/reubeno/brush) shell. Its actual compatibility with current maintenance scripts is an acceptance gate; the final shell/script contract remains an owner decision.
