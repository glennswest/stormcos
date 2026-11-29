# The control container (#968)

The proposed all-Rust replacement is tracked in [RUST-CONTROL.md](RUST-CONTROL.md) and [#1698](https://github.com/glennswest/stormcos/issues/1698). This document describes the current shipped container.

`ssh root@<node>` lands here. This is the node's maintenance shell: for the
person who has to look at the drives, the HBA, the NICs or the BMC, flash
firmware, or run a script, without anything being installed on the node.

The owner (2026-11-15) asked for "a maint / control container". It ships in
every release, in place of the old general-purpose Fedora login container.
There is no test/production edition yet; limiting where it ships is a
separate issue for when there is one.

## What it is

Two goldens, under their old names, because the platform stages, gates and
checks them by name:

- **`fedora-base`**: Fedora packages (release `FEDORA_RELEASE`) installed with
  the build host's `dnf5 --installroot`. There are no weak dependencies, no
  docs or manuals, and no locales but C.UTF-8. The packages' licences and the
  rpm database are kept. **There is no package manager inside**, and the build
  fails if one appears. It is 226 MiB (326 before #968), which the master
  accepted on 2026-11-16. The build prints its size and its five largest
  packages, and the stage check fails over 240 MiB.
- **`fedora`**: a clone of `fedora-base` plus the platform's CLIs, which are
  `sc`, `stormblock` (`stormblock hba …`), `stormdrive` and `sbregistry`.

## Tools

| For | Tools |
|---|---|
| drives | `lsscsi`, `sg3_utils` (`sg_inq`, `sg_map`, `sg_format`, …), `smartctl`, `nvme` |
| HBA / RAID | `stormblock hba view/pending/details/act` |
| NICs | `ethtool`, `ip`, `mstflint`, `mstfwmanager`, `mstconfig`, `mstfwreset`, `mstlink` (Fedora's `mstflint` package: Mellanox firmware query, burn and settings) |
| BMC | `ipmitool` (`/dev/ipmi0`) |
| kernel | `lsmod`, `modinfo`, `modprobe`, `lspci`, `lsusb` |
| scripts | `bash`, `python3`, `curl`, `tar`, `gzip`, `xz` |
| the node | `sc` (configured for this node at login, #60), and `oc` and `kubectl`, which are links to it (#1025), `reboot`/`poweroff` (they signal PID 1) |

Broadcom's `sas3flash` and `storcli` are **not included yet**. Their
redistribution terms are unknown; the P16 installer zip carries no licence.
That question is open with compliance. Until it is answered, put the vendor's
binary in `/maint` yourself.

## What it sees

The boot.d `20-fedora` `sshd` unit:

- `profile host` and `share pid`: the host's network and processes. `ps`
  shows the node, and `reboot` reaches PID 1.
- The host's `/dev`, so the HBA, the drives, `/dev/ipmi0` and the NICs are
  there. sshd mounts a devpts of its own at `/dev/pts`, in its own mount
  namespace, so a login gets a terminal.
- A fresh `/proc` and `/sys` from PID 1.
- The running kernel's module tree, from the modules golden at
  `/usr/lib/modules`. `modprobe` loads from it.
- The capabilities of a node service: the full set (`CAP_SYS_RAWIO`,
  `CAP_SYS_ADMIN`, `CAP_SYS_MODULE`, `CAP_NET_ADMIN`, …).
- Read-only: the node's and the pods' logs, tier-0 (`/data/stormcert`, for
  `sc`), and `/state` (install-config's ssh keys).
- **Kept**: `/root` and `/maint`, from the `control-data` volume on the data
  slab (1G). The volume is bound at `/srv`, and `sshd-unit` moves its `root/`
  and `maint/` onto `/root` and `/maint` only when the golden's sshd reads its
  keys from `/etc/ssh`. A release pairing this unit with an older fedora
  golden keeps that golden's `/root`, so its baked keys still let you in
  (#995: 12.89 let nobody in). Scripts and firmware images there survive an update and a
  keep-data reinstall. The mounts are `optional`: a release that does not
  carry `control-data` still lets you in, with the golden's own `/root` and
  `/maint`, which an update replaces.

## Keys

sshd reads `/etc/ssh/stormcos_authorized_keys` (the build's keys) and
`/state/config/ssh/authorized_keys` (install-config's), never `~/.ssh`.
`/root` is kept data, so a key file there would outlive the image and let in
keys the `ssh-keys` report never listed.
