# app-system-data: the node's record of itself (#456)

**Owner, 2026-10-08:** the node's config and its boot history are app-system-data.
They live in the **data half**, kept across every install, and wiped only by a
node reset. The kernel command line carries no config, so a node can have
hundreds of mounts.

Status: **being built.** Each part is its own P0 issue; this page is the shape
they build against.

## The volume(s)

One kept volume, `system-data`, in the data half (more volumes when a part
grows large), made and mounted by stormblock before services start
(stormblock#355). The services that write a part get it mounted into their
units (stormcos, once #355 settles the path).

| path | what | written by |
|---|---|---|
| `config/` | the node's config: the mount list (the release's, plus the node's own additions), consoles, anything that used to ride the kernel command line | stormblock (copies the release's at install), the admin |
| `history/installs/` | one record per install: release, time, disk verdict (`local_disk`), inventory, result | stormblock (#355) |
| `history/boots/` | one record per boot: release, cmdline, boot-phase timings, controllers and drives seen, flow-over, verdict | stormblock (#355) and stormpump (stormpump#122) |
| `history/drives/` | SMART and health snapshots per drive (by WWN or serial), each counter over time | stormdrive (stormdrive#64) |
| `assets/` | the hardware inventory each boot: CPU, memory, NICs, controllers, shelves, bays, BMC, and what changed | stormdrive (stormdrive#64) |
| `logs/kernel/` | each boot's kernel log (kmsg), the last N boots | stormpump (stormpump#122) |

## The kernel command line

It carries only what the kernel and initramfs need to find the root
(`stormblock.volume=`, `root=`, `console=` defaults). **No mount list:** the
initramfs reads the mounts from a file (`/etc/stormblock/mounts`, from the
release, #259), so their number is not limited by the 2047-byte line. #259's
second phase takes `rd.stormblock.mount=` off `deploy/image.toml` once compose
refuses an initramfs that cannot read the file (stormcentral#496).

## Reading it

A history view on the node (CLI and node API, `history/{installs,boots,drives,
assets}`), so a check like "did the command line fit" is a file read; and
stormcentral pulls it into its asset and performance history for regression
across installs (stormcentral#566).
