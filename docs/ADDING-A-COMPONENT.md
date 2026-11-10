# Adding a component to the node image

This is the recipe that previously existed only as an example to copy, where
you had to already know which example and which lines (stormcos#43).

It lives here because the build lives here. That was not always true: the
build system was in the stormpump repo until 2026-09-22, and this document
already sat in stormcos because adding a component spans three repos' models —
the build, stormcos's pallets, stormblock's goldens — and none of them owned it
alone. The build has since moved to the repo that owns the product, so the
files you edit are now in this one: `deploy/build-goldens.sh` and
`deploy/image.toml`. See [goldens.md](goldens.md).

**Read §The two traps before you start.** Both are invisible until a node
boots, and one of them destroys a service's state on the next install.

---

## What a component is

A component is a thing the node image carries. Every component becomes a
**golden**: a sealed, read-only ext4 filesystem built once and cloned onto
each node. `docs/RUNTIME.md` gives the pipeline:

```
source → container image → stormblock golden → pallet → image
```

A node carries every golden. What makes a node *run* one is a `start` line in
`/etc/stormpump/boot.d/*`, and nothing else. That is the whole promotion
model: **promotion is more `start` lines, not an install.** A worker and a
control-plane node are the same image with different `start` lines, which is
why a sno can become any node type without being rebuilt.

---

## The three ways in — choose one

| You have | Use | Example in the tree |
|---|---|---|
| A Rust daemon that runs under `stormd` | `service_golden` | `stormlb`, `stormdrive`, `stormconsole`, `cadvisor` |
| A released container image | `golden_from_registry` | `cilium`, `busybox`, `hubble-relay` |
| A directory you assemble | `golden_from_dir` | `coredns`, `flowsdn` |

**`service_golden` is the common case and the rest of this document.** It is
also the one that does the most for you: it builds the musl binary, stages a
`stormdbase` root, writes the service's config and a `stormd` config to
supervise it, and creates the `-data` and `-logs` volumes.

If you are adding a released image instead, the only decisions are a line in
`deploy/pinned-images.txt` — **by digest, never a tag** — and a
`golden_from_registry <name> <size>` call. A tag is a name someone else
controls and can move under you; the cilium 1.18.1→1.20.1 upgrade sat
half-done for days because a version variable and the golden it produced both
looked exactly like success.

---

## The name triple

A service is three goldens, and they do not all go to the same place:

| Golden | Holds | Pallet | Slab | Mounted at |
|---|---|---|---|---|
| `<name>` | the binary and its config — read-only | `system1` | `[[slab.golden]]` | `/pallets/<name>` |
| `<name>-logs` | what it writes to `/var/log/stormd` | `system1` | `[[slab.golden]]` | `/logs/<name>` |
| `<name>-data` | its state, in `/var/lib/<name>` | **`data1`** | **`[[data_slab.golden]]`** | `/data/<name>` |

### The two traps

Both are about `-data`, both are invisible until a node boots, and neither is
guessable.

**1. `-data` goes in a different pallet from the code.** `<name>` and
`<name>-logs` are `system1`; `<name>-data` is `data1`. Put `-data` in
`system1` and **the next install destroys the service's state**, because the
system slab is the part an install re-clones and the data slab is the part it
keeps. That is the entire reason the data slab exists (stormpump#12).

**2. `-data` goes in a different slab list.** `[[data_slab.golden]]`, not
`[[slab.golden]]` — the same reasoning, spelled separately, and the two lists
sit about 150 lines apart in `image.toml`.

The rule underneath both: **a volume that cannot be recreated does not live in
the half that gets re-cloned.**

One more that is not a trap but a rule: **one writer per volume.** Several
containers writing one ext4 filesystem at once corrupts it. That is why every
service gets its own `-data` and `-logs` rather than sharing.

---

## The generator

Most of what follows is mechanical, so it is generated:

```bash
scripts/add-component.py mything --port 9300 --health /healthz
```

**Dry run is the default** and printing the diff is as much the point as
making it — fourteen edits scattered over 4,300 lines of shell and 600 of TOML
is hard to hold in your head, and the diff is the only view that shows all of
them at once. `--write` applies them; nothing is ever committed, and the TODO
comments it leaves are yours to write.

It refuses a hyphenated name, a name already in the build, and a port already
in use — see §7 (the blanks loop) for why the first of those matters. After
`--write` it runs `check-image-spec.py` for you.

Read the rest of this section anyway. The generator makes the edits; it does
not tell you which decisions were yours, and the two traps are decisions.

### Optional components: bundled, not started

```bash
scripts/add-component.py mything --port 9300 --health /healthz --optional
```

`--optional` makes every edit **except the start line** (§5). The golden, the
`spec` stanza and the `-data`/`-logs` blanks are all in every standard image,
and nothing runs it. A node that should run it is given

```
start   mything
```

in a boot.d file (stormipmi was added this way; the bastion profile starts it) — the same "promotion is more `start` lines" rule as every
role, so enabling it is not an install and disabling it is not an uninstall.
The stanza carries a comment saying so, because a `spec` with no `start`
otherwise reads like a forgotten line.

Use it for components a cluster opts into (bare-metal host management, for
instance) — never for something another component depends on, since an image
without the start line must still boot and work.

**stormipmi: one leader.** Since stormipmi#3 its copies elect a leader
through a Lease and only the leader acts on BMCs (power, boot device), so two
nodes running it no longer both act (`leader.enabled: false` turns that off and
means one copy only). Check the component you make optional for the same
thing: "optional" says whether a node runs it, not how many may.

## The walkthrough

Fourteen edits in two files (eight in `build-goldens.sh`, six in `image.toml`), in the order the build reads them. `stormlb` is the
reference implementation — it is small, it is a plain daemon, and it is
complete. Grep it when a step is unclear. Line numbers are not given because they drift:
`grep -n stormlb deploy/build-goldens.sh deploy/image.toml` finds every site's
neighbour.

### `deploy/build-goldens.sh`

**1 — where the source is** (with the other `*_SRC` lines)

```bash
MYTHING_SRC="${MYTHING_SRC:-$SRC_DEFAULT/mything}"
```

**2 — the components table**. `name|dir|binaries|required`, with an
optional fifth field naming the packages to build (`-p`, as flowsdn's). `no`
means the image still builds when this source tree is absent.

```
mything|$MYTHING_SRC|mything|no
```

The build **refuses a dirty or stale source tree**. An image built from
uncommitted work cannot be reproduced, rolled back to, or described by the
commit the manifest records. `ALLOW_DIRTY=1` and `ALLOW_BEHIND=1` exist and
you should not use them for anything you intend to ship.

**3 — the built flag**. Read by every guard after it.

```bash
MYTHING_BUILT="$HAVE_mything"
```

**4 — the boot.d stanza**, inside the stormpump golden (beside
stormlb's). This is what PID 1 reads to know the workload exists:

```
volume  myt      /pallets/mything
volume  mytdata  /data/mything
volume  mytlogs  /logs/mything
spec    mything
  domain    container
  root      myt
  profile   host
  share     uts
  mount     mytdata /var/lib/mything
  mount     mytlogs /var/log/stormd
  logs      combined
  argv      /stormd
```

**5 — the `start` line**. Declaring a spec does not run it.

```bash
[ -n "${MYTHING_BUILT:-}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   mything
UNIT
```

Put it inside the `if [ "$PROFILE" = sno ]` block if it should follow the
control plane, or outside it if every node runs it — stormdrive starts
everywhere because a node's drives are worth watching regardless; the console
does not, because a console on every node is three consoles disagreeing.

**6 — the golden, and the `else` branch**:

```bash
if [ -n "${MYTHING_BUILT:-}" ] && [ -x "$STORMD_STATIC" ]; then
    service_golden mything 32M "$MYTHING_SRC" 9300 \
'[server]
listen = "0.0.0.0:9300"' /healthz
else
    drop_stale_golden mything
    drop_stale_golden mything-data
    drop_stale_golden mything-logs
fi
```

`drop_stale_golden` is not optional. Without it, removing a component leaves
its golden behind and the image carries something no longer built from
anything — which is the class of failure the build audit exists to catch.

**7 — the blanks loop**. This is what actually *cuts* the `-data` and
`-logs` filesystems:

```bash
for who in stormdrive stormstorage stormconsole cadvisor stormlb vmimages stormvm stormimds stormipmi stormrdp stormcluster mything; do
```

**And the carried-services loop** under `ONLY` (`for _svc in … ; do`, beside
`ABSENT`): a staged stormpump treats each service named there as carried by
the release. Leave it out and a staged stormpump defines no unit and starts
nothing for the component (#69, where stormrdp was missed this way).

Forget the blanks loop and the `-data` golden is a pallet member that does not
exist. `check-image-spec.py` cannot catch it — it validates the spec, and the
spec is correct; the golden is simply never made.

**Your component's name must uppercase into a valid shell variable.** That
loop derives the guard by uppercasing the name:

```bash
var="$(echo "$who" | tr "[:lower:]" "[:upper:]")_BUILT"
[ -n "${!var:-}" ] || continue
```

so `mything` becomes `MYTHING_BUILT` and works, while `my-thing` becomes
`MY-THING_BUILT`, which is not a variable name — the guard silently never
matches and the blanks are never cut. Every service in that list is a single
word for exactly this reason. If your daemon's name has a hyphen, either give
the golden a one-word name or add it to the loop by hand instead.

### `deploy/image.toml`

**8, 9 — members of `system1`**:

```toml
{ name = "mything",      role = "service", kind = "raw", file = "build/goldens/mything.img" },
{ name = "mything-logs", role = "logs",    kind = "raw", file = "build/goldens/mything-logs.img" },
```

**10 — member of `data1`** — *not* `system1`:

```toml
{ name = "mything-data", role = "data", kind = "raw", file = "build/goldens/mything-data.img" },
```

**11 — the system slab**:

```toml
[[slab.golden]]
name = "mything"
from = "pallet:system1/mything"

[[slab.golden]]
name = "mything-logs"
from = "pallet:system1/mything-logs"
```

**12 — the data slab** — *not* `[[slab.golden]]`:

```toml
[[data_slab.golden]]
name = "mything-data"
from = "pallet:data1/mything-data"
```

**And the cmdline.** Three mounts appended to `rd.stormblock.mount=` on the
single `cmdline` line:

```
,mything:/p/mything,mything-data:/d/mything,mything-logs:/l/mything
```

Short paths on purpose: the stormpump root links `pallets -> p`, `data -> d`
and `logs -> l`, so the manifest still says `/pallets/mything`. The whole
command line has to fit in **2047 bytes** — x86's limit, and the EFI stub
silently drops whole words past it, `rd.stormblock.mount=` first: 11.68 at
2208 bytes mounted nothing and started no workload (#236). compose refuses a
line over the limit, and `deploy/test/cmdline-fits.sh` checks every edition.
It is 2,034 bytes in the cilium edition now (1,971 flowsdn), and stormuefi
0.8+ appends about 106 more, so a new component's three mounts do not fit
until the mount list leaves the command line (#259 phase 2, after
stormcentral#496).

That line is long. A missing comma, or a name that does not
match the pallet member, is a volume that silently is not mounted — and if
stormblock cannot find one it exits during early boot, which means no root
device either, so the node dies entirely for a missing log volume.

---

## Sizing

Goldens are ext4 and **cannot grow after they are sealed.** Size is the
argument to `service_golden`, and it is the filesystem size, not the content
size — a golden currently costs about **2.2× its contents** in filesystem
overhead (stormpump#24). A 10 MB binary does not fit in a 16 MB golden.

Start at `32M` for a single Rust daemon. If the build says the filesystem is
full, raise it; there is no cost to a golden being larger than needed beyond
the image, because the disk is composed by sharing extents and an unwritten
block occupies nothing.

---

## The health probe

`service_golden`'s sixth argument is the health path, and **it is not
assumed**:

| Service | Path |
|---|---|
| stormdrive, stormstorage | `/api/v1/health` |
| stormconsole | `/healthz` (#102) |
| stormlb | `/healthz` |

The default is `/api/v1/health`. A probe against a path your service does not
have fails for ever and **restarts a working process** — and the symptom, a
service that will not stay up, points at the service rather than at the probe.

If your daemon takes flags rather than a TOML config, pass the argv as the
seventh argument. cadvisor does: assuming `--config` gave it an argument it
did not understand, and a service that exits on its own command line looks
like a service that is broken.

---

## Check before you build, then build it through stormcentral

**Check the spec and the generator's result** (after `--write`, commit and
push first: sc-build builds what is on GitHub):

```bash
sc-build 'python3 deploy/check-image-spec.py deploy/image.toml && python3 scripts/test-add-component.py'
```

`check-image-spec.py` catches the errors whose symptom names a consumer rather
than the thing that was never created: a volume in `rd.stormblock.mount=` with
no slab golden, a `pallet:` reference that resolves to nothing, an identity or
state volume left in the system slab. Two of those happened in one afternoon
adding Cilium and stormconsole, and both cost a full build and a boot to find.
It validates the **spec**, so it cannot tell you that you forgot step 7. The
generator doesn't forget it.

**Register the component in stormcentral** (#185). Service goldens are built
by stormcentral from its component registry, not by `build-goldens.sh`'s
`service_golden`: the registry entry is the golden's recipe (repo, binaries,
port, health path, argv, the config text, sizes). Mirror what the generator
wrote into `build-goldens.sh`, the same way `stormlb`'s entry mirrors its
stanza (`stormcentral component export` shows every entry):

```bash
U=--url=http://stormcentral.g8.lo
stormcentral component add mything --repo glennswest/mything --kind service \
    --set port=9300 --set health=/healthz --set 'binaries=["mything"]' \
    --set golden_size=32M --set data_size=64M --set logs_size=64M $U
stormcentral component edit mything --set 'config=…' $U   # the TOML the service reads
```

**Build its golden, then the stormpump golden that starts it:**

```bash
stormcentral component build mything $U        # golden-mything-<sha12>, release request filed
sc-build 'ONLY=stormpump deploy/test/stage-build.sh'   # the boot.d stanza, checked (optional)
stormcentral component stage stormpump $U      # the stormpump golden with the new stanza
```

**Shipping:** a release picks the goldens (`release compose --pick mything
--pick stormpump`). compose reads the current `image.toml` (stormcentral#86,
closed), so a pallet member or slab golden new to it is carried once a release
picks its golden.

Never `ssh root@dev.g8.lo`, and never build on the stormcentral VM: see the
cross-project `CLAUDE.md`.

---

## What the build will refuse

- **a dirty source tree** — commit it, or the manifest's commit is a claim
  rather than a fact
- **a source tree behind `origin/main`** — an image built from a stale
  checkout is missing the commit the build was for, and the symptom is
  indistinguishable from the fix not working
- **a golden with no provenance** — every golden records what it was built
  from, and one that cannot say is rebuilt rather than skipped

---

## Related

- `docs/RUNTIME.md` §Build pipeline — the shape, one level up
- `docs/STORAGE.md` — goldens, slabs, clones and why nothing is copied
- `docs/CLUSTER.md` — what `start` lines mean for a node's role
- stormcos#43 — this document, and `scripts/add-component.py`, which makes the
  edits (`scripts/test-add-component.py` checks it against the tree)
