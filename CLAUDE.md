# stormcos

The product. The build that assembles it lives here too — see
[docs/goldens.md](docs/goldens.md), which is the one authority for how a
release is built and composed. Do not add a second builder beside it.

```bash
ssh root@dev.g8.lo
cd /root/stormcos && git pull
EDITION=cilium ./deploy/build-goldens.sh            # or EDITION=flowsdn
python3 deploy/compose-release.py --version <v> --publish --boothost <tag>
```

Builds run on `dev.g8.lo`, never on the Mac. See the cross-project `CLAUDE.md`.

## Where things stand — 2026-09-22

**11.28** is the last release booted and verified on the Dell (`C2NR0Q2`,
`192.168.30.2`). **11.29 is built and published but has never booted**, and
`boothost/C2NR0Q2` is deliberately still pointing at 11.28 so that tomorrow's
first test — a boot from local disk — is not confounded by a new release
arriving underneath it. Repoint it only after that test has an answer.

The node is **powered off** and is to stay off.

11.29 carries **rustkube b694194 (v0.14.0 + Cross.toml)**, which is a large
step for the VM story and has not been exercised at all:

- a **VirtualMachine controller** with start/stop/restart verbs (`66b774b`) —
  until now nothing turned a definition into an instance, which is what the
  console's "wanted running, no instance" detail was reporting
- the **scheduler places VirtualMachineInstances** (`b3337a0`)
- **custom resources are keyed by API group, with migration** (`2cc19ec`) —
  this rewrites `/registry/...` key layout, so it interacts directly with the
  persistence question below and should be kept in mind when reading it
- a CRD written by apply is registered and established (`9837250`)

It also carries the qemu display fix: the golden now has six display modules
rather than two.

Landed today: the build system moved here from stormpump; `--locked` builds; a
secrets pre-commit gate; VGA ROMs and `virtio-vga` (display works); stormlb's
loopback bind; `/api/version` and `StormCOS <release>` in the masthead, sourced
from `nodeInfo.osImage`; one row per machine in the console; the display,
secure boot, node pin and network binding all editable; Console on the row with
right-click for doors and full screen; stormrfb selectable beside noVNC.

## Next — in order

### 1. Does anything survive a boot? (blocking everything else)

**Diagnosis settled 2026-09-23 (stormblock#118, comment of that date). Read that before anything below.** The node
does not run from its disk. Every slab, goldens *and* data, lives inside a
per-boot `boothost-C2NR0Q2` CoW claim on forge, so each boot starts from the
release as it was built. `sda` is zeroed at both ends with no GPT: the
flow-over is chosen (`assimilate=any` picks it) but fails, and the reason is
printed only on the initramfs console, which has never been captured. Next:
capture a boot with SOL attached *before* power-on, and read the
`Flow-over: not taking /dev/sda — ...` line. The two candidate causes below are
superseded. Also: superseded claim clones are not collected (about 60 on forge).


**Nothing persists across a power cycle today.** A marker ConfigMap written and
then cycled on the *same* release (11.28 → 11.28) was gone afterwards, along
with every VM, VMI and Secret.

Two candidate causes, not yet separated:

1. **The install re-clones blank data volumes every boot.** Every release
   composes a blank `fastetcd-data` golden; if the install clones it over the
   existing volume, etcd starts empty and fastetcd is behaving correctly. This
   would be a bug here, in the install path.
2. **fastetcd does not read back its raft state.** On start it logs
   `get_initial_state ... last_applied=None committed=None last_log_id=None`
   and then `Initialize`s a fresh cluster, while
   `/data/fastetcd/fastetcd/fastetcd.redb` is 8.1 MB on a slab that does
   persist (sibling directories carry mtimes from earlier boots).

**This machine has never booted from local disk** — every power cycle is a
network boot that installs the release fresh, so "reboot" and "reinstall" have
so far been the same event. The test that separates the two causes is a boot
from local disk with no install. Run that first.

Tracked as fastetcd#25, with the attribution corrected in a comment: do not
treat it as fastetcd's bug until (1) is ruled out.

### 2. Upgrades have never been tested

No release has ever been installed over a running node as an upgrade — every
release so far has been a fresh install after a power cycle. Untested:
whether a golden clone swap preserves the data slab, whether the previous
pallet remains bootable, and whether the ladder falls back when the new one
fails verification.

### 3. Still open

- stormrfb is selectable but noVNC remains the default, per stormrfb's own
  gate: a Linux guest and a Windows installer driven through the stormconsole
  relay. The framebuffer works now, so the gate can finally be attempted.
- The console cache kept showing a VM the apiserver had already deleted, and
  Delete then 404'd on it. Root cause not established.
- IP per machine now falls back to the node's neighbour table; unverified on a
  guest that actually takes a lease.
- SPICE, and a native RFB endpoint for thin clients, are unbuilt (browser
  clients work today). Note that installing the display modules pulled in
  `qemu-ui-spice-core`, so the qemu side of SPICE is now present in the golden
  even though nothing offers it.
- `virtio-gpu-pci` works from 11.29 onward. It had been unavailable for weeks
  because `qemu-device-display-virtio-gpu-pci` was never installed on the
  build host — each Fedora display is its own package, and a missing module is
  silently not copied. Worked around by rendering `virtio-vga` (a better
  console adapter, so that stays the virtio default) which left the original
  gap in place. The build now refuses to seal a qemu golden missing a module
  for any display stormvm can render.

## Operational

The test node is powered from its **BMC on the `g11` network**, not from the
node's own address, and never from inside the node — `reboot` there lands in a
container and refuses, `kill -HUP 1` does not take, and `/proc/sysrq-trigger`
is an unclean reset of a stormblock node. The address and credentials are in
the session memory file, not here.
