# app-system-data: the node's record of itself (#456)

**Owner, 2026-10-08:** the node's config and its boot history are app-system-data.
They live in the **data half**, kept across every install, and wiped only by a
node reset. The kernel command line carries no config, so a node can have
hundreds of mounts.

Status: **being built.** Each part is its own P0 issue; this page is the shape
they build against.

## Classes: system, partner, customer

Owner, 2026-10-08: what is ours and what is the customer's must stay apart,
because a demote takes the customer's away and keeps ours. The design's terms
are **system** (ours), **partner** (stormblock pallet kind `vendor`) and
**customer** (pallet kind `user`). Each class is **its own partition**, holding
its own app data and app config, not a mark on files in one tree, so a demote
or reset clears whole classes rather than filtering file by file
(stormblock#356):

| event | system | partner, customer |
|---|---|---|
| install | kept | kept |
| demote / reset | kept: the node stays debuggable and its hardware record follows it | cleared |
| factory wipe | an explicit, separate step | cleared |

What a customer wants launched (`config/apps/`, their App definitions, #448)
lives in the customer class, so a reinstalled node brings its customer's apps
back on its own. App data and launch config are Kubernetes objects (CRDs), with
stormconsole as their UI.

## The system class: `system-data`

One kept volume, `system-data`, in the data half (more volumes when a part
grows large), made and mounted by stormblock before services start
(stormblock#355). Its paths carry no class prefix: the partition is the
class.

**Where it is on a node:** `/init` mounts it at **`/run/stormblock/system-data`**
(its device in `/run/stormblock/system-data.dev`), and it stays there across
the switch to the root. It exists **only on a node with a local data half**: a
diskless boot has none, and the directory is absent. Its writers and readers:

| who | sees it as | how | state |
|---|---|---|---|
| stormpump (PID 1, the host) | `/run/stormblock/system-data` | directly, once it is a mount point | stormpump#138 (in `golden-stormpump-cece9b1a3b6b` and later) |
| stormdrive | `/system-data`, read-write | its unit binds `/run/stormblock/system-data` there with `mount … optional` (stormpump#172): a diskless boot skips the bind and never makes `/system-data`, so stormdrive keeps history off | in the stormpump golden from a39f9ee; an older stormpump refuses an optional mount, and the golden carries its own |
| stormconsole (history API, API history) | `/system-data`, read-only | its unit binds `/run/stormblock/system-data` there, `ro optional` (#525); `[health] history_dir` = `/system-data/history/api` (stormconsole#123). Its `/run/stormblock` bind shows it too, at the longer path | stormconsole#121 |
| any unit binding `/run/stormblock` read-only | the same, read-only | as the console | |

| path | what | written by |
|---|---|---|
| `config/` | the node's config: the mount list (the release's, plus the node's own additions), consoles, anything that used to ride the kernel command line | stormblock (copies the release's at install), the admin |
| `history/installs/` | one record per install: release, time, disk verdict (`local_disk`), inventory, result | stormblock (#355) |
| `history/boots/` | one record per boot: release, cmdline, boot-phase timings, controllers and drives seen, flow-over, verdict | stormblock (#355) and stormpump (stormpump#122) |
| `history/drives/` | SMART and health snapshots per drive (by WWN or serial), each counter over time | stormdrive (stormdrive#64) |
| `assets/` | the hardware inventory each boot: CPU, memory, NICs, controllers, shelves, bays, BMC, and what changed | stormdrive (stormdrive#64) |
| `logs/kernel/` | each boot's kernel log (kmsg), the last N boots | stormpump (stormpump#122) |
| `logs/kernel/crash/<boot-id>/` | a kernel panic's record: its last dmesg from pstore (UEFI variables, by default), the kernel n-v-r, release and boot id; a vmcore only when engineering opts a machine in (kdump). Collected on the next boot, recorded in `history/boots/`, aged out like the rest of our debug data (stormcluster#43) | stormpump (stormpump#128; the kernel side is in, #461) |

## The kernel command line

It carries only what the kernel and initramfs need to find the root
(`stormblock.volume=`, `root=`, `console=` defaults). **No mount list:** the
initramfs reads the mounts from a file (`/etc/stormblock/mounts`, from the
release, #259), so their number is not limited by the 2047-byte line. #259's
second phase takes `rd.stormblock.mount=` off `deploy/image.toml` once compose
refuses an initramfs that cannot read the file (stormcentral#496).

## Reading it

A history view on the node: `stormpump --boots` on the node, and the node API's
`history/{installs,boots,drives,assets}` served read-only by stormconsole, so a
check like "did the command line fit" is a file read. stormpump writes the
boots as `history/boots/<boot_id>/stormpump.jsonl` (JSON lines: boot header,
phases with ms, service starts and exits) and `logs/kernel/<boot_id>.log` (every
kmsg record; the last 32 boots kept). And
stormcentral pulls it into its asset and performance history for regression
across installs (stormcentral#566).

## Getting it off the node: must-gather (stormgather)

Debug data leaves a node only through **must-gather**, which is its own
component, [glennswest/stormgather](https://github.com/glennswest/stormgather)
(public, MIT; owner's choice on stormcos_qa#48, #518). The owner's design (#461):

- **At the next boot after a crash**, PID 1 seals the crash record and its
  debug data as a read-only `debug-crash-<boot-id>` image in the data area,
  with a manifest (kernel n-v-r, release, boot id, panic line) and its digest
  recorded (stormpump#128).
- **must-gather** collects the node's debug data: crash records, logs, kernel
  logs, boot history and earlier installs' service state. Once it is safely
  collected, `--delete-after` removes the node copies, and the deletion is
  recorded in the machine's history (stormgather#1). Anything never collected
  ages out on its own.
- **At a customer site the forge collects** every node's sealed crash and debug
  images (stormgather#2), and **the customer submits the bundle** (an archive
  with a manifest and digests) to support, by upload or as a file. Nothing
  leaves the site unless they send it, and the forge's copy ages out under the
  site's retention.
- stormcentral, where it is present, pulls summaries into the machine's history.
  It is never required.

`sc must-gather` is a thin front end to it, with no logic of its own.
