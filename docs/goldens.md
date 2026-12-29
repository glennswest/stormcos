# Building goldens

> Engineering document: a **golden** is what users see as an **image**, and a
> **CoW clone** of one is a **container** or **instance** ([GLOSSARY.md](GLOSSARY.md), #253).

A golden is a sealed, read-only volume that nodes clone. `deploy/build-goldens.sh`
makes them; `deploy/compose-release.py` assembles them into a release image.
This is what those two do, in what order, and which parts are load-bearing.

**This is the one authority for the process, and it lives here because stormcos
is the product.** The build system was in the stormpump repo until 2026-09-22,
which was backwards: stormpump is one component of a node, and a component
repo owning the build that assembles every *other* component's golden is an
inversion that showed. rustkube-node grew a second golden builder that
disagrees with this one; nine repos that ship a binary in a golden say nothing
about how it gets there; and this document, when it was written in stormpump,
was referenced by no file in the workspace at all.

Do not add a second builder beside this one. If it cannot do something you
need, change it here.

## The one-line version

Goldens and releases go through stormcentral; nobody runs this script as root
by hand any more (cross-project `CLAUDE.md`):

```bash
U=--url=http://stormcentral.g8.lo
stormcentral component build stormlb $U             # a service golden (stormcentral's own recipe)
stormcentral component stage stormpump fedora $U    # special goldens: this script, in stage mode
stormcentral release compose --pick stormlb $U      # the next release: base + picks (the master)
stormcentral release publish <v> $U
```

A service component (stormlb, stormdrive, …) is built by stormcentral from its
component registry (`component export`): stormdbase plus the binary plus the
config text there. **Special** goldens (stormpump, fedora, the control plane,
the kernel goldens, stormblock, registry, blanks) come from this script in
**stage mode** (below), which stormcentral drives. A **base** release (every
golden, composed by `compose-release.py` onto forge) is the old full build: it
needs root on dev for NVMe attach and mounts, and only the master does it.

Everything below is what the script does and how it fails.

**It runs on a Linux build host through `sc-build` (the build box, or a build
VM with `SC_BUILD_VM=1`), never on the Mac.** The target is Linux and most of
the storage path is behind `cfg(target_os = "linux")`, so a macOS build skips
the code most likely to be wrong. See the top-level `CLAUDE.md`.

## What a golden is

A named volume in the golden engine (`golden-<name>`), made by `mkfs_golden`,
filled as an ordinary mounted directory, then `seal`ed — after which it is
immutable and nodes clone it copy-on-write. There are three kinds:

| kind | example | holds |
|---|---|---|
| service | `stormlb` | one static binary and its data |
| `-data` | `stormlb-data` | state that must survive an install |
| `-logs` | `stormlb-logs` | logs |

The split matters: **`-data` goes in the data slab, never the system one.**
The system pallet is replaced wholesale by the next install, so state placed
there is destroyed by an upgrade. `scripts/test-add-component.py` asserts this,
because it is not visible in a diff.

## The phases

### 1. Preflight — decide before writing anything

`preflight()` resolves every component in the `COMPONENTS` table (name, source
dir, binaries it must produce, required yes/no, and optionally the packages to
build with `-p`, as flowsdn's agent and CNI), builds it, and prints one
table of what this image will contain.

It exists because the old behaviour was to discover a missing binary component
by component, skip it, print a reason naming the wrong cause, and build an
image out of whatever stale goldens were lying around.

Two guards run here:

- **`audit_source`** refuses a *dirty* source tree. An image built from
  uncommitted work cannot be reproduced, cannot be rolled back to, and is not
  described by the commit the manifest records. `ALLOW_DIRTY=1` overrides and
  stamps the manifest so the image is never mistaken for a clean one.
  An uncommitted `Cargo.lock` warns instead of failing — it is usually a
  release commit that forgot it.
- **`git_deps`** records which commit of a sibling repo each component was
  *compiled against*, from its `Cargo.lock`. `branch = "main"` in `Cargo.toml`
  does not mean you get main: a fix committed to stormvm does not reach
  rustkube-node until somebody runs `cargo update`. This cost an afternoon
  once — a fix that was in the release, in a component pinned three commits
  behind it.

If a required component fails to compile, `PREFLIGHT_BROKEN` is set and
**nothing is written**. Before that guard existed a build printed `build
FAILED` and then `ok=yes`, and shipped the previous binary.

Builds use `cargo build --locked` (`deploy/test/locked-builds.sh` guards it,
#181). Without it cargo silently updates the lock
when a dependency has moved, so the build both dirties the tree it is building
and picks up versions nobody chose.

Each golden ships its crate's **ship profile** (#169): `--profile dist` when
the crate's `Cargo.toml` defines `[profile.dist]`, else `--release`
(`cargo_profile`). That is stormcentral's rule for component builds too, so a
staged golden and a component golden of one commit carry the same bytes.

### 2. Build each golden

Roughly in order: stormpump (PID 1), stormblock, registry, a Fedora userland
(fedora-base, fedora), kernel + initramfs + modules (and the optional `gpu`
and `misc`), qemu and cloud-hypervisor, fastetcd, the rustkube control plane,
fips-base and irondirectory (staged only on request: not in releases for now, #1724), busybox/stormbox, the CNI for this edition,
CoreDNS, rustkube-node, the node services (`service_golden`), then the blanks
(below).

Each one follows the same shape:

```bash
GOLDEN_KEY="$(srckey foo)@32M@ro@$(recipe_at $LINENO)"
if ! golden_unchanged foo "$GOLDEN_KEY"; then
    MNT=$(mkfs_golden foo 32M ro)
    ...fill $MNT...
    stamp_golden foo "$GOLDEN_KEY"
    seal "$MNT"
fi
report foo
```

**The key decides rebuilds.** It hashes the component's commit and binary
digests plus the recipe text itself, so editing the recipe rebuilds the golden.
Anything the key does not cover — a base image republished under the same tag,
a file edited in place — will *not* trigger a rebuild. That is what
`REBUILD_ALL=1` is for.

`report` refuses a golden that cannot say where it came from. A digest says the
bytes are these bytes; it does not say which source produced them, and that is
the question asked when something is wrong.

**Blanks** are empty journaled ext4 filesystems (`blank_golden <name>
<size>`), sparse, so a clone costs only what is written. The sizes, as
`build-goldens.sh` gives them:

| blank | size | slab |
|---|---|---|
| `pvc-ext4j-<mib>m`: the PVC classes 1M, 16M, 64M, 256M, 1G | as named | data |
| `kubelet-data` (`/var/lib/kubelet`, #231) | 4G | data |
| `registry-data` (the node registry's blobs, #122; a node a sync targets grows it day 2, #1042) | 4G | data |
| `fastetcd-data` / `fastetcd-backup` (#132, #648) | 1G / 3G | data |
| `stormcert-data`, `stormblock-state`, `stormblock-data`, `stormcos-state` (made with an empty `/config`) | 64M each | data |
| `stormcert-escrow` (the CA escrow, #1726) | 16M | data |
| `control-data` (the control container's `/root` 0700 and `/maint`, #968; an optional mount until every release carries it) | 1G | data |
| `<service>-data` for each node service | 64M | data |
| `pod-logs` (`/var/log/pods`, #231) | 2G | system |
| `cni-bin` (`/opt/cni/bin`) | 256M | system |
| `cni-netd` (`/etc/cni/net.d`, #470) | 16M | system |
| `flowsdn-state` (`/var/lib/flowsdn`, flowsdn edition, #470) | 64M | system |
| `<service>-logs`, and the control plane's `-logs` | 64M | system |

### 3. Manifest, ledger, audit

Every artefact is recorded in `build/manifest.tsv` as
`kind, name, sha256, bytes, provenance` — full digest, not a prefix, because
the manifest is what a node is checked against and a 64-bit prefix is fine for
noticing staleness and useless when the question is adversarial.

Three rows say what the build is, each a `key<TAB>value` (#272):

| row | values | read by |
|---|---|---|
| `edition` | `cilium`, `flowsdn` | compose (which spec entries apply); kept until the network type moves to the node manifest (#245) |
| `network` | the same value | stormcluster (the network type must match across a cluster), and any new reader |
| `formfactor` | `server` (default), `laptop` (`FORMFACTOR=`) | stormcluster: a laptop never forms or joins a cluster (stormcluster#19) |

"Edition" means the pod network here. The owner's "laptop edition" (#254)
is the form factor, which is why it has a row of its own. The stormpump
golden carries this manifest as `/etc/stormcos/build-manifest.tsv`.

Each build is kept in `build/ledger/<timestamp>-<commit>.tsv`, and
`audit_goldens` re-reads every golden and checks it against the manifest.

The manifest also ships *inside the release* as a sealed volume
(`/etc/stormcos/release/manifest.json`), so a node **can** verify itself
against it. That verifier is sectionsystems (#49), on every node once the
registry places its image (#227), with `sc verify` as its front (#45).

**stormcos's content golden is the stormpump root (#1659, option A, the
master 2026-11-26).** As each member's recipe moves to its own repo
(stormcentral#1836), what was stormcos's inside those goldens moves into the
`stormpump` root: the static pods, the manifests, the cert plane's config and
the mirror-namespace map. The root keeps its name and its volume, which the
initramfs mounts. Its own programs, PID 1 and stormport, are the `stormpump-bin`
golden, built in stormpump's repo as static musl (#1667): taken from
`$STAGE_IN/stormpump-bin` when it is mounted, else made by stormpump's own
`deploy/build-image.sh`. The root carries no libc or loader. Its other
inputs are mounted at `$STAGE_IN`. So a stormcos-only commit rebuilds this one
golden and no member. Done so far: fastetcd's `etcd.json`/`.env`, generated
from `$STAGE_IN/fastetcd` (`gen-static-pod.py … <out dir>`). The node's
`static-pod` takes the root's `/etc/kubernetes/static/<pod>.json` first and the
member golden's copy after it. The control plane's (#1665): the cluster
manifests (`/usr/share/stormcos/kubernetes/manifests.d`), the certificate
plane's config (`/usr/share/stormcos/stormcert`, from `deploy/stormcert/`,
bound over the apiserver image's `/etc/stormd` by boot.d's `stormcert`), and
the kube-* pods from `$STAGE_IN/rustkube-*` once stormcentral mounts them
(stormcentral#1859). stormcert's binaries are still the apiserver image's until
a `stormcert` image exists (stormcentral#1846). The kubelet's
mirror-namespace map (#1666) is `/usr/share/stormcos/kubelet`, bound at the
rustkube-node image's `/etc/kubernetes`.

### 4. Compose

`compose-release.py` reads `deploy/image.toml` and assembles the goldens into
pallets and slabs, deriving the kernel cmdline mount list from what it actually
composed. Edition filtering is applied on **every** pass over the spec — a
missed one shipped a cilium release that claimed a flowsdn golden.

Two limits compose enforces, each with a test that fails before a compose does:
- **The command line fits in 2047 bytes** (x86's `COMMAND_LINE_SIZE`; the EFI
  stub drops whole words past it, `rd.stormblock.mount=` first, #236). compose
  refuses a longer line and warns when fewer than the 106 bytes stormuefi 0.8+
  appends are left; `deploy/test/cmdline-fits.sh` fails under 140 (its two
  GUIDs, `stormuefi.version=` and the SPCR `console=`, #381). The line is 169 bytes in both editions since the mount list
  moved to image.toml's `[mounts]` and the stormpump image's
  `/etc/stormblock/mounts` (#259), so a new component's mounts no longer cost
  command-line bytes.
  `deploy/test/cmdline-fits.sh`.
- **The data slab holds its goldens.** A slab reserves each golden's full size,
  not what it occupies, so `[data_slab]` needs an explicit size (21G in
  `image.toml`, #227; 20G from #523) and the data goldens must add up to
  less (about 17.3 GiB today). `deploy/test/slab-fits.sh` adds them up from the
  sizes above (#122).

**Every member names where it came from** (#447, owner 2026-10-08: not
necessarily built from source, but traced). A golden that is not our own source
declares its source in the stage manifest as a row stormcentral's supply-chain
gate reads, `source <TAB> <golden> <TAB> fedora|upstream|ours <TAB> k=v;…`
(`golden_origin` in build-goldens.sh):
- **upstream release:** cloud-hypervisor, `deploy/members/cloud-hypervisor.sh`
  takes the static asset pinned in `deploy/upstream-pins.txt` (tag, the tag's
  commit, URL, sha256) and refuses any other bytes; the same line rides in the
  golden as `PROVENANCE`. It also carries upstream's UEFI firmware
  `CLOUDHV.fd` (#930: edk2 `ch-1e1b96f126`, the release cloud-hypervisor v53.0's
  own tests use), pinned and sha256-checked the same way, at
  `/pallets/cloud-hypervisor/CLOUDHV.fd`, where stormvm's `--kernel` names it;
  without it a UEFI guest exits "Cannot open kernel file". `PROVENANCE` has a
  line per asset, and the stage checks the firmware's sha256 and its line.
  **cni-bin** (#495) the same way: `deploy/members/cni-plugins.sh` takes
  containernetworking/plugins' static tarball (and also refuses a dynamically
  linked plugin), and the cni-bin golden carries them, so `/opt/cni/bin` has
  the standard plugins for NetworkAttachmentDefinitions from every install,
  with nothing copied at boot.
- **Fedora packages:** qemu, copied from the build VM's Fedora release (the
  kernel's). `deploy/members/qemu-provenance.sh` maps every file to its signed
  package, refuses an unowned file, and records one row per package (release,
  NVR, key, Koji build, the .rpm's sha256, fetched from Koji when the repos have
  moved on), with the list in the golden as `share/qemu-rpms.tsv`.
- **passt** (#565), the same way (`PROV_MEMBER=passt`): Fedora's `passt` and
  `passt.avx2` with their libc closure and the loader, mounted at
  `/pallets/passt` for stormvm's `pod:passt` NICs, which start it through the
  pallet's own loader (stormvm#7). The list is `share/passt-rpms.tsv`. A
  stormpump that mounts `/p/passt` ships with a passt golden (`@@SHIPS_WITH`).
- **When the kernel moves**, qemu and passt move with it, though the recipe
  never reads `KERNEL`: their stage keys at stormcentral carry the kernel's
  n-v-r, so a plain `release wave` restages both for a new kernel set, and
  compose refuses a qemu recorded for another kernel rather than falling back
  to an older one (stormcentral#1058, #630). A kernel in the same Fedora release
  (7.2.8 → 7.2.9, both fc44) changes no package. Moving to a new Fedora release
  needs a build VM of that release, since the packages are the build VM's own.
- **Upstream images:** busybox and the cilium images are pinned by digest in
  `deploy/pinned-images.txt`, whose `upstream= commit= built-by= notes=` columns
  the gate reads (`deploy/test/image-pins.sh` refuses a pin without them).
- `deploy/test/upstream-watch.sh` reports any member behind its upstream; a new
  upstream release is an issue and a reviewed pin change, never a silent pull.

**Firmware comes from Fedora's packages, not a host** (#465). A kernel fetch
also takes every package built from the `linux-firmware` source package for
that kernel's release, checks each against the release's key, and extracts it
beside the kernel. The modules image lists them, and the kernel's own RPMs, in
`lib/firmware/.fedora-packages.tsv` (role, NEVRA, signature, header sha256,
build time, the .rpm's sha256), so it stays traceable after the mirrors drop
them (Koji keeps them). A staged
build never reads the build host's `/usr/lib/firmware`: build VMs have none,
and a host's disk traces to nothing. The core keeps the fleet's firmware (NIC,
storage) at about 63 MB; GPU firmware goes to `gpu`, and wireless, audio,
media, Qualcomm SoC and Mellanox switch-ASIC firmware to `misc` (`FW_GPU`,
`FW_MISC`, which may name a subdirectory such as `intel/iwlwifi`).

**Where a pinned kernel's RPMs come from** (#578, owner 10-14). The mirrors
keep only the newest kernel, and 7.2.8-200.fc44 left them while releases still
ran it. For `KERNEL=<n-v-r>` the stage takes, in order:
1. the `kernel-rpms` input golden for that n-v-r, when the platform mounts one
   at `$STAGE_IN/kernel-rpms/<nvr>/` (`kernel/` and `firmware/`): no network;
2. the configured mirrors;
3. Fedora's updates archive,
   `https://fedoraproject-updates-archive.fedoraproject.org/fedora/<releasever>/<arch>/`,
   every past update of a supported release;
4. Koji's signed copies, `kojipkgs…/packages/kernel/<v>/<r>/data/signed/<key id>/<arch>/`.

Every RPM, whatever the source, is checked against the release's Fedora key,
and the build log says which source it came from. `ONLY=kernel-rpms` stages the
verified kernel and firmware RPMs as their own golden (`<nvr>/kernel`,
`<nvr>/firmware`, `SHA256SUMS`, `SOURCE`, a fedora origin row per package), so
a rebuild of that kernel never depends on a mirror again. Giving it to later
stages as an input is stormcentral's (stormcentral#897).

**Another architecture** (#666). `GOLDEN_ARCH` is `x86_64` (default) or `aarch64`
(`arm64`). For aarch64 only the kernel set stages (`kernel-rpms`, `modules`,
`gpu`, `misc`): the RPM arch, `--forcearch`, the archive and Koji URLs and the
Fedora key file follow it, the build prints `@@ARCH aarch64`, the kernel is
checked against `deploy/kernel-requirements.txt` plus
`deploy/kernel-requirements-aarch64.txt` (the Radxa Orion O6N: CIX SoC, ACPI/EFI,
SCMI, r8169, NVMe/TCP), and the harness checks every module is an aarch64 ELF.
Every other golden, and the initramfs, is refused for aarch64 by name until
stormcentral stages them (stormcentral#1153, stormblock#514).

**One kernel, three module images** (#254). `deploy/kernel/modsplit.py` moves
the GPU drivers to `extra/gpu` and the wireless, sound and media drivers to
`extra/wireless`, keeps in the core anything a core module depends on, and
`depmod` runs once over the whole tree. `modules` (what a server release
carries) links `extra/gpu` and `extra/wireless`, and the moved firmware, to
`/usr/lib/kernel-gpu` and `/usr/lib/kernel-wireless`, where the optional `gpu`
and `misc` images mount; where one is not mounted its links dangle. The
modules image is refused without `lib/modules/<kver>/modules.dep` (#246).

**A server takes `gpu` or `misc` on day 2, only when asked** (#276, owner
2026-10-09). The node manifest's `[kernel] optional = ["gpu"]`
(`/state/config/stormcos.toml`, stormcos-manifest) is the ask; sc, the console
or stormcluster writes it, and `kernel-optional`, a task in the stormpump image,
asks the engine for it (#571; the engine's `[kernel]` config names the enrolled client pair on system-data and forge's apiserver CA, all absent, and answered 409, until the node has enrolled). A node whose PCI devices match a module in an image
it does not take offers it as a Node condition, as stormdrive offers a blank
drive. Pulling the image from the forge into the node's slab is stormblock's,
mounting it at runtime and on later boots (following the kernel on an A/B
switch) stormpump's, the offer stormcluster's. A laptop image would carry both;
there is no laptop edition yet.

**The kernel does not move unless asked** (#56). Before writing anything,
compose reads the kernel this build packs (`build/manifest.tsv`, `kernel
<uname -r>`) and the kernel of the newest earlier published release (its
manifest's `vmlinuz` entry), and refuses a difference unless `--kernel
<version>` names the kernel being composed:

```
kernel 6.17.1-300.fc43, and the previous release 11.29 ran 7.2.5-100.fc43: a kernel
change nobody asked for. --kernel 6.17.1-300.fc43 to move deliberately, or build
with KERNEL=7.2.5-100.fc43 to stay
```

11.29 and 11.30 went 7.2.5 → 6.17.1 → 7.2.5 this way when the build moved
hosts, and nothing said so. The build already refuses modules that do not
match its own kernel; this is the same refusal one release up. The boot
pallet is labelled with that kernel too (#57). Tested by
`deploy/test/kernel-move.sh`.

## Editions

`EDITION=cilium` (default) or `EDITION=flowsdn` selects the pod network.
`flowsdn` replaces 944 MB of distribution image with 6.7 MB of static binary
and pulls nothing.

Editions share `$GOLDEN_STATE`, so a golden from the other edition can be
sitting there looking current. `drop_stale_golden` removes those. Without it a
cilium release recorded a flowsdn golden and the row count told the story:
83 → 105 → 147.

## The failure modes worth knowing

Nearly every bad day here has been **a step that quietly did nothing**, not a
step that failed:

- `[ -d X ] && cp ... 2>/dev/null` on a host without `X` copies nothing and
  returns success. The qemu golden shipped without its VGA ROMs this way, and
  the symptom was `failed to find romfile vgabios-stdvga.bin` on a node, a day
  later. The build now asserts the ROMs are present before sealing.
- `grep` exits 1 when it matches nothing. Under `set -e` with `pipefail` that
  ends the script mid-phase with no message — including on the path where the
  check has *succeeded*.
- `cmd | tail` returns tail's status, so a failed build reads as a pass.
- `pgrep -f build-goldens.sh` matches the shell running the `pgrep`. A wait
  loop written that way waits on itself, forever. Use `pgrep -f '[b]uild-goldens.sh'`.

## Useful switches

| variable | does |
|---|---|
| `EDITION` | `cilium` (default) or `flowsdn` |
| `FORMFACTOR` | `server` (default) or `laptop`: the manifest's `formfactor` row (#272) |
| `REBUILD_ALL=1` | ignore every stamp and rebuild |
| `ALLOW_DIRTY=1` | build from uncommitted work, and say so in the manifest |
| `ALLOW_BEHIND=1` | build from a tree behind its remote |
| `NO_FETCH=1` | do not `git fetch` each source before the behind-origin check (the default in stage mode) |
| `PROFILE` | what boot.d starts: `sno` (default: the control plane and every service, stormipmi included since #269), `node` (no control plane or kubelet). There is no `bastion` profile (retired, #269: every SNO starts stormipmi) and no `storage` profile (retired, #77): storage is a day-2 role (stormcluster#25). Every image carries every golden |
| `STORMCONSOLE_START=0` | the console is carried but not started |
| `FW_PROFILE` | no longer used (#254): every firmware set is built, and the release picks which it carries |
| `STAGE_DIR`, `ONLY`, `STAGE_OUT` | a staged build, below |
| `STAGE_IN` | stage mode: golden inputs the platform mounted (stormd, fedora-base, CLI goldens; for stormpump, the fastetcd golden, from which its static pod is generated into the root: #1659 option A, stormcentral#1859) |
| `STORMD_STATIC` | a stormd binary to use instead of compiling one (stage mode: from `STAGE_IN`) |
| `KERNEL` | `keep` (default: the tree a previous run fetched), `running` (the build host's own), a Fedora releasever, or an exact n-v-r (`7.2.9-200.fc44`, fetched from that release's repos) |
| `FEDORA_RELEASE` | fedora-base's and fips-base's Fedora release (default 44: the kernel's and the build VMs', #685); installed from Fedora's own `fedora` + `updates` for it, never the build host's repo files |
| `ABSENT` | under `ONLY`: services the release does not carry (empty by default) |
| `USE_UPSTREAM_COREDNS=1` | skip stormcoredns; builds nothing in its place, so the release has no cluster DNS |
| `STAGE_ASSET_CACHE` | stage mode: where downloaded assets are cached (default `~/.cache/stormcos-assets`) |

## Staged builds: one golden, from a commit, without root

A builder (stormcentral) that fixes one component does not rebuild the image.
It fetches that component at a commit and runs this script in stage mode,
which writes each golden **straight into a volume the platform provides**
(stormcentral#128) — no archive, and the build never touches forge itself:

```bash
ONLY="stormpump fedora rustkube-apiserver rustkube-controller-manager rustkube-scheduler" \
STAGE_DIR=<scratch on the build's drive> STAGE_OUT=/build/out/<job> \
STORMPUMP_SRC=… RUSTKUBE_SRC=… STORMCERT_SRC=… STORMD_STATIC=<stormd golden>/bin/stormd \
SSH_PUBKEY_FILE=<keys> KERNEL=keep EDITION=cilium PROFILE=sno \
  deploy/build-goldens.sh
```

- **The two go together.** `ONLY` without `STAGE_DIR` would truncate the golden
  map a release is composed from; `STAGE_DIR` without `ONLY` would reach the
  goldens the registry converts straight into forge. Either alone is refused,
  and `STAGE_DIR` needs `STAGE_OUT`.
- **As the build user.** The script re-execs under `unshare --map-root-user
  --map-auto`: uid 0 in the user's own namespace, with its subuid range for
  every other owner, so a userland keeps its modes and owners (`/root` 0550,
  `/etc/shadow` 0000, setuid binaries) with no real root. It needs a subuid
  range (`stormbuild` has one on dev). **No podman**: nothing in a build is a
  container.
- **Out:** for each golden, `mkfs_golden` prints `@@NEED
  {name,size,kind}` and waits until the platform has mounted it (idmapped) at
  `$STAGE_OUT/<name>`; the recipe writes into it; `seal` flushes it and prints
  `@@CONTENT {name,content_sha256}`, a deterministic digest of the tree. The
  platform then checks, digests, detaches and seals it. `$STAGE_DIR/manifest.tsv`
  has this run's `binary`, `gitdep` and `golden` rows. Every name in `ONLY`
  must come out, or the build fails.
- **stormd is an input.** With `STORMD_STATIC` (the stormd golden's
  `bin/stormd`, mounted read-only by the platform) stormd is never compiled here.
- **fedora is fedora-base plus four files.** Together they are **the control
  container** (#968, [CONTROL.md](CONTROL.md)), where ssh lands; the golden
  names stay, because the platform stages and checks them by name.
  `fedora-base` is Fedora's own packages, installed by the build host's
  `dnf5 --installroot` straight into the golden (release `FEDORA_RELEASE`,
  default 44; the list in `FEDORA_PACKAGES`, no weak deps, no docs), with the
  manuals and locales stripped and **no package manager** inside. Its size is
  printed (326 MiB before #968). Built once and reused. `fedora` is a copy-on-write **clone** of it (`@@NEED` kind
  `clone`), with the platform's CLIs (stormblock, sbregistry, stormdrive, sc)
  copied into `/usr/local/bin` from their own goldens, which the platform
  mounts read-only in `$STAGE_IN`. A new CLI golden is a new fedora in seconds.
  (A `stormcos-util` golden mounted into fedora was tried and replaced,
  32fcdb4.)
- **Sources are fetched trees.** In stage mode a `*_SRC` that is not passed is
  a component this build does not have, never `/root/<name>`. Preflight builds
  only what the named goldens need; the apiserver needs `STORMCERT_SRC`, and
  refuses to stage without it (an apiserver without stormcert never binds a
  port).
- **What the release carries.** stormpump's boot.d starts each node service
  whose golden is in the release. Under `ONLY` every service counts as carried,
  so a staged stormpump starts what a full build's does; `ABSENT="stormipmi"`
  says otherwise.
- **Not stageable:** `busybox`, `cilium`, `cilium-operator`, `hubble-relay`.
  They are upstream images, and sbregistry converts each pinned digest
  (`deploy/pinned-images.txt`) into a golden itself — the platform's
  operation, not a build's. The golden is the image's root filesystem
  **without its OCI config**, so a pod that runs one must name its binary in
  `command:` (the upstream Entrypoint); with `args:` alone it fails with "no
  known config, so its Entrypoint is unknown" (#619).
  `deploy/test/pinned-commands.py` checks every manifest for it. `KERNEL=keep` reads the release
  build's kernel tree, and the kernel and modules are only resolved when
  `modules`, `gpu` or `misc` is named.
- **Test:** `sc-build deploy/test/stage-build.sh` fetches each component at
  `main` (or `PIN="rustkube=<sha> …"`) and plays the platform's part itself:
  in a user and mount namespace of its own it answers each `@@NEED` with a
  bind-mounted directory, then checks each golden's tree, its size, its
  content digest, its applet links, and the recipe's specifics (boot.d units,
  certificates, liveness). Default `ONLY` is `stormpump` and the three control
  plane goldens; `fedora` needs `STAGE_IN` (its base and CLI goldens), which
  only the platform has.

## Orphaned ublk devices (#125)

An unstaged build calls a system-wide `sync`. If a ublk device's daemon has
died (a failed engine test, stormblock#135), that `sync` waits on it for ever:
on 2026-09-24 a golden build sat behind one for four hours. So an unstaged
build first runs `deploy/ublk-orphans.sh`, which names every device whose
`/dev/ublkc<N>` no process holds open (`ublk del -n <N>` clears one), and
refuses to start while any is left. A staged build flushes only its own
filesystem (`sync -f`), so it does not need the check.

## "Did this change?": the content digest, not the device digest (#175)

Two builds of the same inputs give two different **device** digests: ext4 puts
a fresh UUID and timestamps in every filesystem it makes. The device digest
answers "did this arrive intact", which the platform checks when it seals,
and it keeps answering that. "Did this change" is answered by the **content
digest**, and the build only rebuilds what changed:
- `tree_digest` hashes every path with its type, mode, owner, group and link
  target, then every file's bytes, in sorted order. It leaves out the UUID,
  mtimes and inode order, so two builds of the same tree agree. Each staged
  golden reports it as `@@CONTENT … content_sha256`.
- stormcentral compares it, so a build whose content matches a sealed golden
  says `unchanged, golden-<name>-… already holds this content` and makes no
  new one.
- Before the build, `stamp_golden`/`golden_unchanged` key each hand-assembled
  golden on its inputs (sources, recipe, stormd), and `blank_golden` keys a
  blank on its size and format. An unchanged input is skipped outright.

A byte-identical device image (a fixed UUID, zeroed timestamps in
mkfs.ext4.rs) is not pursued: the question it would answer is already
answered, and a golden's own UUID is a different thing from the per-clone one
stamped at clone time.

## Kernel requirements (#266)

The kernel goldens are Fedora's signed kernel, with no custom config. What a
release needs from that config is listed in `deploy/kernel-requirements.txt`:
- ublk and io_uring for the storage engine;
- `INET_DIAG` with TCP, UDP and `INET_DIAG_DESTROY` for flowsdn's socket
  termination (SOCK_DIAG SOCK_DESTROY, flowsdn#3);
- `PSTORE` and `EFI_VARS_PSTORE` so a panic's dmesg survives the reboot, and
  `KEXEC_FILE`, `CRASH_DUMP`, `PROC_VMCORE` for an opt-in vmcore (#461). The
  stormpump golden loads `efi_pstore` at boot (`modules-load.d`).

When the build fetches a kernel, `deploy/check-kernel-config.sh` reads that
kernel's own `lib/modules/<kver>/config` against the list. It refuses the
kernel before it becomes a modules golden, naming each missing option and who
needs it. Adding a requirement is one line in the list.

## The engine's token

From stormblock v17 (stormblock#107) an engine answers 401 to its management
API without `Authorization: Bearer <token>`. What stays open is health and
a machine's own boot path: the claim (`POST …/boothost/<tag>/claim`), and since
v20 (stormblock#148) its intent (`GET …/boothost/<tag>/intent`) and its install
report (`POST …/boothost/<tag>/installed`); stormblock `src/serve/api.rs`
`is_boot_claim`. Everything here that talks to forge's engine sends one:
`build-goldens.sh` (`gv_api`, and sbregistry's conversions through
`STORMBLOCKMK_API_TOKEN`), `compose-release.py` and `boothost.py`,
`publish-to-forge.sh`, `scripts/which-release.py` and `scripts/release-notes.py`.
They find it the way stormblock's own CLI does:

1. `$STORMBLOCK_API_TOKEN`
2. the file named by `$STORMBLOCK_TOKEN_FILE`
3. `/etc/stormblock/api_token`
4. `/var/lib/stormblock/api_token`

With none of them the scripts send no header, which an engine that still runs
open (`require_auth = false`; forge, as of 2026-09-30) accepts. A 401 with no
token says where to put one. `build-goldens.sh` hands the token to curl on
stdin, so it is never in a process listing. Tested by
`deploy/test/engine-token.sh` (#89).

On a node, every caller of the local engine reads the engine's own token from
`/run/stormblock/engine/api_token` (read-only bind of the host's
`/run/stormblock`, `STORMBLOCK_TOKEN_FILE`; #104).

## Checking a build

```bash
./deploy/verify-build.sh           # every asset kind, full sha256
python3 deploy/check-image-spec.py # image.toml is self-consistent
```

## Adding a component

Use `scripts/add-component.py` — there are fourteen edit sites across
two files and the `-data`/`-logs` placement traps above are easy to get wrong.
`scripts/test-add-component.py` checks the generator still matches the shape
the tree already uses.

## Where the outputs live

A staged build writes its goldens into the volumes the platform mounted at
`$STAGE_OUT`, keeps its scratch in `STAGE_DIR` on the job's own drive, and that
drive is deleted when the job ends (owner, 2026-09-28: "private drive per
build, and nothing kept"). What persists is the goldens stormcentral records.

A base (full) release build: `/build/stormcos` on dev, holding the golden stamps (`$GOLDEN_STATE`), the
manifest and the ledger. It was `/build/stormpump`, and the script still uses
that name when it is the directory that exists: the stamps decide what gets
rebuilt, so renaming the directory blind would orphan all 61 of them, rebuild
everything, and lose the build history. Moving it is a deliberate `mv`.

Per the cross-project rule, nothing that persists goes on dev's SSD root —
`/build` is the 2 TB spinning drive.
