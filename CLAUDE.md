# stormcos

#1698 plan (2026-11-29): the owner assigned the Rust control programs and candidate root to separate project `stormshell-admin` (#1). StormCOS owns golden assembly, mounts, release tests and cutover. `docs/RUST-CONTROL.md` records the current Fedora-based surface and integration gates. Next: settle shell/script compatibility, inventory each executable and hardware operation with the new project, test its candidate without replacing the shipped login image, then cut over only after VM and hardware proof. No replacement image or runtime proof is claimed by this documentation batch.

The product. The build that assembles it lives here too — see
[docs/goldens.md](docs/goldens.md), which is the one authority for how a
release is built and composed. Do not add a second builder beside it.

This session never builds as root and never ssh's to dev or a node. Goldens:
`stormcentral component build <c>` (service) or `component stage <golden>`
(special, this repo's `build-goldens.sh` in stage mode). Tests: `sc-build
'<command>'` after pushing. Releases, installs and power are the master's.
See the cross-project `CLAUDE.md` and the README (what a node is, its ports).

## Driving the platform from this session (stormcentral)

This session is **stormcos's master session in stormcentral**
(<http://stormcentral.g8.lo>). stormcos drives testing and checks for every
component. Every component has its own Claude session and checkout on the
stormcentral VM (`~stormcentral/src/<name>`). These commands talk to
stormcentral with this session's token and are allowed from here:

```bash
U=--url=http://stormcentral.g8.lo
# Build a component into a NEW golden on forge. Goldens are immutable and never
# overwritten, and are named by content: golden-<name>-<sha12>. The build fetches
# the pushed commit onto the build box (stormbuild@dev.g8.lo), runs
# `cargo build --release --locked` (musl), stages stormdbase + the binary exactly
# as build-goldens.sh's service_golden did, seals, and records every sha256. On
# success it files "Release request: <name>@<sha7>" here in stormcos. On failure
# it files a P1 build-failure issue on the component.
stormcentral component build stormlb $U           # only builds if there is a new commit
                                                  # (component, stormd or stormblock);
                                                  # --commit <sha> for one; --force to rebuild
stormcentral component list $U                    # every component + its latest golden
stormcentral component goldens stormlb $U         # a component's goldens, newest first

# Priorities on any component's issues (P0 blocks a release … P3 when there is time)
stormcentral prioritize --project rustkube --issue 78 --priority P1 --why "…" $U

# Releases: every release composes every flavor (cilium, flowsdn, …) from the
# newest release of that flavor plus picks. Everything not picked is the base's
# own volume, verified by digest, so a z-stream changes only what it names.
# stormcentral records every member's volume and sha256.
stormcentral release compose --pick stormlb $U              # latest golden of stormlb
stormcentral release compose --pick stormlb=golden-stormlb-… $U
stormcentral release list $U ; stormcentral release show 11.40 $U   # show = release notes
stormcentral release publish 11.40 $U                       # publish (per flavor version)
# Repointing a machine (--boothost TAG) is a person's decision, from the UI or CLI.
# Ask a component's own session to validate its open issues. It closes what is
# fixed or obsolete, with evidence, prioritises the rest, and fixes nothing.
stormcentral validate --project stormblock $U     # --issue N for one; no --project = all
# Propose work for a component's session. Your proposals at P0/P1 are approved by
# rule (the autopilot); others wait for a person. --after holds it until those
# issues are closed. The scheduler hands work off when the session is free,
# one task per session, highest priority first.
stormcentral propose --project rustkube --issue 78 --why "…" --after stormcert#5 $U
# The watcher types "[stormcentral watcher]" reports into this session when a
# component session stops working. Spot undeclared dependencies there: file the
# blocking issue, prioritise it, re-propose the blocked work with --after.
```

**Service components** (stormdrive, stormstorage, stormconsole, cadvisor,
stormlb, vmimages, stormvm, stormimds, stormipmi, stormrdp, minismbd, …) are
built by stormcentral from its registry (`component export`). **Special**
goldens (stormpump, stormblock, registry, fedora, the control plane,
rustkube-node, flowsdn, the kernel goldens, blanks) come from
`deploy/build-goldens.sh` in stage mode (`component stage`). Releases are
composed by stormcentral (`release compose`); `compose-release.py` only makes a
base, as root on dev, which is the master's.

## Where things stand — 2026-11-20

Releases are composed and published by stormcentral, every flavor (cilium, flowsdn) at once.
Releases through 12.97 are composed (12.74 is the newest published) (12.62 tombstoned, #814; installs of 12.61 to 12.78 verified on pvetest1/2); 11.89 onward sit on the 11.88 base
(12.03 also carries cni-bin, stormcos-state, stormblock-state and the five small PVC blanks).
Test machines (C2NR0Q2, pvetest1, pvetest2, server3, server8) are installed by the master
through `stormcentral testhost`. Builds and stage runs go to build VMs since the owner retired dev (10-07).
Since 11-13: node services run in their own `storm-<component>` projects (#1240), boot.d has start tiers (#810), ironprom runs on every node (#1019), stormd is carried once per release (#822, `docs/STORMD-SHARED.md`), and #227 (sectionsystems) was reverted from main because the data slab is full. `CHANGELOG.md` has each one. The rest of this section is the 2026-09-23 record, still true where not
superseded.

### 2026-09-23

**Persistence works.** The Dell (`C2NR0Q2`, `192.168.30.2`) runs **11.33**,
installed on its own `sda`, and boots from it without claiming from forge. A
ConfigMap written 15 s before a hard BMC power cut survived, and fastetcd reads
back its raft state. `boothost/C2NR0Q2` → 11.33.

What it took (stormblock v16.0.1, #118 closed): the survey refused a drive with
a lone system slab; a seeded data half's records were never written locally;
`volumes.dat` could not decode a volume with no owner; seeding persisted per
extent (383 s, past the 300 s root wait); ublk devices were write-through, so
`fsync` never flushed (fastetcd's redb corrupted on the first real power cut).

11.29 and 11.30 were built on kernel 6.17.1 by accident (#56). compose now
refuses an unasked kernel change, and the kernel goldens are staged from
`KERNEL=<n-v-r>` by stormcentral (Fedora's signed RPMs, no `/build/cache`).

Watching a boot: `/build/assets/sol/capture.sh` on dev (one capture at a time;
a leftover session exhausts the iDRAC and even `chassis power` is refused).
`/build/assets/sol/type.sh` types into the console. The ssh session on the node
is a container: the real disk is `/proc/<adopt-ublk pid>/root/dev/sda`, and
PID 1's mounts are under `/proc/1/root`. Never `pgrep -f`/`pkill -f` a string
that is in your own command line.

fastetcd's corrupted DB from the first test is kept at
`/data/fastetcd/corrupt-20260923-152848`.

## Work plan and history

Moved to [docs/work-plan.md](docs/work-plan.md) (CLAUDE.md is loaded into every session; its size made the session's context thrash). Nothing was dropped. Not loaded by default: `grep -n '^##' docs/work-plan.md`, then read only the section you need. Write new intentions and progress there, not here.

## Operational

The test node is powered from its **BMC on the `g11` network**, not from the
node's own address, and never from inside the node — `reboot` there lands in a
container and refuses, `kill -HUP 1` does not take, and `/proc/sysrq-trigger`
is an unclean reset of a stormblock node. The address and credentials are in
the session memory file, not here.
