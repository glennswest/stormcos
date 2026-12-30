#!/usr/bin/env python3
"""Compose a stormcos release out of volumes, copying nothing.

The old path built an image by writing every golden's bytes into a 32 GB file
and then writing that file into a volume — so a release that changed one binary
still moved eleven gigabytes, and four near-identical releases were four
near-identical copies.

This composes instead. Every input becomes a volume named by its content
digest, written **once, ever**; pallets are composed over those volumes and the
disk is composed over the pallets. `compose_pallet` says it plainly: a member is
"a volume, by id or name — shared in by its map, never copied".

The two slabs — the goldens the node clones and runs from, and the identity
partition an install keeps — are composed the same way (`compose/slab`): the
slab's header, slot table and volume record are written, every golden's slots
are the blob volume's slots shared in by the map, and each first clone is a
CoW snapshot inside the slab. `image build` wrote every golden into the slab a
second time; that was the last copy, and it is gone.

What a release costs after the first is therefore what actually changed. The
measurement in stormpump#20, on this appliance:

    free slots before composing:  790901
    free slots after:             790901
    a 32 GB disk composed over an 11 GB volume: 0 slots

Blob volumes are immutable and are never deleted: a z-stream rebuild of an old
release needs the exact bytes it was made from, and "rebuild from the same
commits and hope" is not the same thing.
"""

import argparse, hashlib, json, os, re, subprocess, sys, time, tomllib, urllib.request


def engine_token():
    """The engine's API token, found the way stormblock's own CLI finds it
    (stormblock#107, stormcos#89): $STORMBLOCK_API_TOKEN, then the file named
    by $STORMBLOCK_TOKEN_FILE, then /etc/stormblock/api_token, then
    /var/lib/stormblock/api_token. None: send no header, which an engine
    with `require_auth = false` (forge, as of 2026-09-30) still accepts."""
    t = os.environ.get("STORMBLOCK_API_TOKEN", "").strip()
    if t:
        return t
    for p in (os.environ.get("STORMBLOCK_TOKEN_FILE"), "/etc/stormblock/api_token",
              "/var/lib/stormblock/api_token"):
        if not p:
            continue
        try:
            with open(p) as f:
                t = f.read().strip()
        except OSError:
            continue
        if t:
            return t
    return None


NO_TOKEN_HINT = ("the engine wants a token: set STORMBLOCK_API_TOKEN, or "
                 "STORMBLOCK_TOKEN_FILE, or put it in /etc/stormblock/api_token")


class Engine:
    def __init__(self, base):
        self.base = base.rstrip("/")
        if "://" not in self.base:
            self.base = "http://" + self.base
        self.api = self.base + "/api/v1"
        self.token = engine_token()

    def _req(self, method, path, body=None):
        url = self.api + path
        data = json.dumps(body).encode() if body is not None else None
        req = urllib.request.Request(url, data=data, method=method)
        if data:
            req.add_header("Content-Type", "application/json")
        if self.token:
            req.add_header("Authorization", f"Bearer {self.token}")
        try:
            with urllib.request.urlopen(req, timeout=300) as r:
                text = r.read().decode()
                return json.loads(text) if text else {}
        except urllib.error.HTTPError as e:
            hint = f" ({NO_TOKEN_HINT})" if e.code == 401 and not self.token else ""
            raise RuntimeError(f"{method} {path}: {e.code}: {e.read().decode()[:300]}{hint}") from None

    get = lambda self, p: Engine._req(self, "GET", p)
    post = lambda self, p, b=None: Engine._req(self, "POST", p, b if b is not None else {})
    delete = lambda self, p: Engine._req(self, "DELETE", p)

    def volume_named(self, name):
        for v in self.get("/volumes").get("items", []):
            if v.get("name") == name:
                return v
        return None

    @property
    def host(self):
        return self.base.split("://", 1)[1].split(":")[0]


def digest_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def human(n):
    for u in ("B", "KB", "MB", "GB"):
        if n < 1024 or u == "GB":
            return f"{n:.1f} {u}" if u != "B" else f"{n} B"
        n /= 1024


def parse_size(s):
    """Binary units, as the engine reads them: 8G is 8 GiB."""
    s = str(s).strip()
    for suffix, mult in (("T", 1 << 40), ("G", 1 << 30), ("M", 1 << 20), ("K", 1 << 10)):
        if s.upper().endswith(suffix):
            return int(float(s[:-1]) * mult)
    return int(s)


def align_up(v, a):
    return (v + a - 1) // a * a


def run(cmd, check=True):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    if check and r.returncode != 0:
        raise RuntimeError(f"{cmd}: {r.stderr.strip()[:300]}")
    return r.stdout.strip()


_PLACEMENT = {}

def placement(engine):
    """Which side of the role boundary this engine keeps volumes on.

    An appliance is data-slab only; a node has system slabs. The engine
    derives a composed volume's role from its first member, and a member
    whose role was recorded wrongly — a restored volume, an upload that
    failed — would carry that mistake into everything composed over it. So
    the role is stated from what the engine actually has, on every request.
    """
    if not _PLACEMENT:
        roles = {s.get("role") for s in engine.get("/slabs").get("items", [])}
        _PLACEMENT["role"] = "system" if "system" in roles else "data"
    return dict(_PLACEMENT)


# Where the kernel lists block devices; a test points it at a fake tree.
SYS_BLOCK = "/sys/block"


def nvme_device_for(subsystem, nsid, sys_block=None):
    """The block device of namespace `nsid` *in subsystem `subsystem`*, or None.

    A namespace id is unique only within one NVMe subsystem: the machine's own
    NVMe drive is nsid 1, and so is the first namespace of every other
    subsystem it is connected to. Matching on nsid alone picked the first
    nvme*n<nsid> the kernel listed, which could be a local disk or another
    target's volume, and the compose then wrote a slab over it (finding
    ddc62177b282, #1469). So the namespace's own subsystem NQN must be ours:
    a namespace's `device` link leads to its controller (or, with native
    multipath, its subsystem), and both carry `subsysnqn`.
    """
    root = sys_block or SYS_BLOCK
    for blk in sorted(os.listdir(root)):
        if not re.fullmatch(r"nvme\d+n\d+", blk):  # namespaces, not nvmeXcYnZ paths
            continue
        try:
            if open(f"{root}/{blk}/nsid").read().strip() != str(nsid):
                continue
            nqn = open(f"{root}/{blk}/device/subsysnqn").read().strip()
        except OSError:
            continue
        if nqn == subsystem:
            return f"/dev/{blk}"
    return None


def attach(engine, volume_id, subsystem):
    """Export a volume and attach it here. Returns (device, export_id).

    The engine serves exports through one subsystem and distinguishes volumes
    by namespace id, so the device is the namespace with that nsid **in that
    subsystem** (nvme_device_for): never by enumeration order, and never by
    nsid alone, which a local NVMe drive or another target shares (#1469).
    """
    ex = engine.post("/exports", {"volume_id": volume_id, "protocol": "nvmeof"})
    nsid = ex.get("nsid")
    if not nsid:
        # Guessing 1 is exactly the id a local NVMe drive has.
        detach(engine, ex["id"])
        raise RuntimeError(f"the engine's export {ex.get('id')} names no nsid; refusing to guess one")
    run(f"nvme connect -t tcp -a {engine.host} -s 4420 -n {subsystem}", check=False)
    for _ in range(40):
        time.sleep(0.5)
        dev = nvme_device_for(subsystem, nsid)
        if dev:
            return dev, ex["id"]
    # Nothing appeared: withdraw the export, or the volume is left served by
    # nobody and cannot be deleted or rebuilt next time.
    detach(engine, ex["id"])
    raise RuntimeError(f"no namespace {nsid} of {subsystem} appeared")


def detach(engine, export_id):
    """Withdraw the export. The connection stays: one subsystem serves every
    volume, so disconnecting it would drop the others a concurrent step is
    using."""
    try:
        engine.delete(f"/exports/{export_id}")
    except RuntimeError:
        pass


BLOB_DIGESTS = {}


def default_build_root():
    """Where the build writes, resolved exactly as `build-goldens.sh` does.

    Kept identical to that script on purpose. Two places deciding this
    independently is what let a build and a compose disagree about which
    goldens a release was made from.
    """
    for p in ("/build/stormcos", "/build/stormpump"):
        if os.path.isdir(p):
            return p
    return "/build/stormcos" if os.path.isdir("/build") else os.getcwd()


def built_goldens(build_root, engine):
    """The goldens this build wrote, as volumes.

    `build-goldens.sh` generates every golden straight into the volume that
    holds it — there is no image file at any point — and records what it made
    in `build/golden-volumes.tsv`. This reads that: the golden is the volume,
    so a release composes over it and nothing is uploaded.

    The map is written fresh per run, so a golden that did not build this time
    is not in it, and the compose fails naming it rather than quietly reaching
    for whatever a previous build left behind.
    """
    path = os.path.join(build_root, "build", "golden-volumes.tsv")
    if not os.path.exists(path):
        return {}
    have = {v["name"]: v for v in engine.get("/volumes").get("items", [])}
    found = {}
    for line in open(path, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) < 2:
            continue
        vol = have.get(parts[1])
        if vol:
            found[parts[0]] = vol
    return found


def sealed_goldens(spec_dir, engine):
    """The goldens the build already wrote onto the appliance.

    `build-goldens.sh` converts every pinned container image with
    `sbregistry golden`, which creates the volume, streams the layers into it
    over NVMe, seals it and verifies that a clone reproduces its content
    digest. That volume *is* the golden. The `.img` file beside it exists only
    because the file-backed `image build` cannot consume a volume — a second
    write of the same layers, and the commit that added it says the step
    disappears once a release composes (stormpump#20, #25).

    A release composes now, so it composes over those. Uploading the file
    would put the same image on the appliance a second time, which is the
    copy this whole path exists to remove.

    Keyed on the pin, because the pin is what the volume is named for: the
    registry names it by the *manifest* digest it was asked for, so the name
    is a statement about which upstream artefact this is.
    """
    pins = os.path.join(spec_dir, "pinned-images.txt")
    if not os.path.exists(pins):
        return {}
    have = {v["name"]: v for v in engine.get("/volumes").get("items", [])}
    found = {}
    for line in open(pins, encoding="utf-8"):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        if len(parts) < 3 or not parts[2].startswith("sha256:"):
            continue
        name, digest = parts[0], parts[2].split(":", 1)[1]
        vol = have.get(f"fstemplate-img-{digest[:12]}-raw")
        if vol and vol.get("sealed"):
            found[name] = vol
    return found


def blob_volume(engine, path, subsystem, verbose=True):
    """The volume holding this file's bytes, written at most once ever.

    Named by content, so the same bytes are the same volume no matter which
    release asked for them, and a release that changes one binary uploads one
    binary.
    """
    d = digest_of(path)
    size = os.path.getsize(path)
    name = f"blob-{d[:16]}"
    BLOB_DIGESTS[path] = (d, size)
    existing = engine.volume_named(name)
    if existing:
        # A blob is trusted by name only once it is sealed with content in it.
        # An upload that failed halfway leaves a volume of this name that is
        # empty and open, and reusing that composes a pallet around nothing —
        # which is how a kernel1 pallet came to carry a 17 MB kernel of zeros.
        if existing.get("sealed") and existing.get("allocated_bytes", 0) > 0:
            if verbose:
                print(f"    {os.path.basename(path):<24} {name}  reused")
            return existing["id"], size
        print(f"    {os.path.basename(path):<24} {name}  found unsealed and empty; rebuilding it")
        # The failed upload also left its export standing, and a served
        # volume cannot be deleted.
        for ex in engine.get("/exports").get("items", []):
            if ex.get("volume_id") == existing["id"]:
                detach(engine, ex["id"])
        engine.delete(f"/volumes/{existing['id']}")

    # Round up to the block: a volume is whole blocks and the content's own
    # length is recorded separately by the pallet member.
    alloc = (size + 4095) // 4096 * 4096
    vol = engine.post("/volumes", {"name": name, "size": str(alloc), "tier": "hot", **placement(engine)})
    dev, ex = attach(engine, vol["id"], subsystem)
    try:
        # Skip the holes. A golden is an ext4 filesystem sized with room to
        # spare, so most of the file is zeros - `fedora` is a gigabyte holding
        # 410 MB - and the file on the build box is sparse, which is why 8.3 GB
        # of members occupy 2.4 GB there. Writing it with a plain `dd` put
        # every one of those zeros on the wire and allocated a slot for each:
        # 8.49 GB of blobs on the appliance for 2.36 GB of content.
        #
        # `conv=sparse` seeks over a block that is all zeros instead of writing
        # it, and an extent nothing wrote reads back as zeros with no device
        # I/O at all - so the volume holds the same bytes and pays for the ones
        # that are there. Block size is the engine's slot, because a slot is
        # the unit that gets allocated: a smaller block would skip runs the
        # allocator cannot skip, and a larger one would miss holes it could.
        #
        # This is not taken on trust: `compose/pallet` digests every member by
        # reading it back through the reader a consumer uses, so a hole that
        # did not read as zero would fail the compose rather than ship.
        run(f"dd if={path} of={dev} bs=1M conv=sparse,fsync status=none")
    finally:
        detach(engine, ex)
    # `force`, because a blob is content and not a filesystem. The seal's
    # default check looks for something mountable, which a kernel image or a
    # golden's raw bytes will never be; sealing it still does the thing that
    # matters, which is making it immutable so everything sharing it can trust
    # that it does not move.
    engine.post(f"/volumes/{vol['id']}/seal", {"force": True})
    if verbose:
        print(f"    {os.path.basename(path):<24} {name}  written {human(size)}")
    return vol["id"], size


# The ESP's sector size: the engine's volumes have 4096-byte logical blocks,
# and mkfs.vfat takes the sector size from the device.
ESP_SECTOR = 4096


def esp_mkfs_args(size):
    """mkfs.vfat's options for an ESP of `size` bytes on 4096-byte sectors (#188).

    The FAT spec fixes a filesystem's type by its cluster count alone: under
    4,085 clusters it is FAT12, under 65,525 FAT16, else FAT32, whatever the
    BPB says. `-F 32` on the 64 MiB ESP made 16,384 clusters with a FAT32 BPB,
    which EDK2/OVMF and stormbootx read as a FAT16 with no root directory
    (Linux mounts it anyway). So FAT16 below 256 MiB and FAT32 from 512 MiB,
    one sector per cluster: 64 MiB is ~16,350 clusters, the layout
    stormbootx's espprobe booted under OVMF. `esp_fat` checks the result.
    """
    if size < 256 << 20:
        fat = 16
    elif size >= 512 << 20:
        fat = 32
    else:
        raise RuntimeError(f"an ESP of {size} bytes is between FAT16 and FAT32 at one {ESP_SECTOR}-byte sector per cluster; use under 256M or from 512M")
    return f"-F {fat} -S {ESP_SECTOR} -s 1"


def esp_fat(dev):
    """Read a FAT's boot sector and check its type is the one its cluster count
    makes it (#188). Returns (fat, clusters, bytes per sector); raises if the
    BPB's type and the count disagree, or it is FAT12."""
    with open(dev, "rb") as f:
        b = f.read(512)
    u16 = lambda o: int.from_bytes(b[o:o + 2], "little")
    u32 = lambda o: int.from_bytes(b[o:o + 4], "little")
    bps, spc, rsvd, nfats, rootent = u16(11), b[13], u16(14), b[16], u16(17)
    total = u16(19) or u32(32)
    fatsz = u16(22) or u32(36)
    if not bps or not spc:
        raise RuntimeError(f"{dev}: no FAT boot sector")
    root = (rootent * 32 + bps - 1) // bps
    clusters = (total - rsvd - nfats * fatsz - root) // spc
    by_count = 12 if clusters < 4085 else 16 if clusters < 65525 else 32
    declared = 32 if u16(22) == 0 else 16
    if by_count != declared:
        raise RuntimeError(f"{dev}: a FAT{declared} BPB with {clusters} clusters, which firmware reads as FAT{by_count}")
    if by_count == 12:
        raise RuntimeError(f"{dev}: FAT12 ({clusters} clusters): too small for an ESP")
    return by_count, clusters, bps


def esp_volume(engine, spec_dir, esp, subsystem):
    """The ESP, as a volume.

    A FAT filesystem built from a directory, so its identity is the digest of
    everything in it — change BOOTX64.EFI and it is a different ESP and a
    different volume, leave it alone and every release shares one.
    """
    src = os.path.join(spec_dir, esp["from_dir"])
    mkfs_args = esp_mkfs_args(parse_size(esp["size"]))
    h = hashlib.sha256()
    # The format is part of its identity: the FAT32-on-4K ESPs every release
    # carried until #188 have the same files and must not be reused.
    h.update(f"mkfs.vfat {mkfs_args}\n".encode())
    for root, dirs, files in os.walk(src):
        dirs.sort()
        for f in sorted(files):
            p = os.path.join(root, f)
            h.update(os.path.relpath(p, src).encode())
            h.update(digest_of(p).encode())
    name = f"esp-{h.hexdigest()[:16]}"
    # The loader is what firmware boots; an ESP without one is refused before
    # anything is made (#1486).
    loaders = esp_loaders(src)
    if not loaders:
        raise RuntimeError(f"esp: {src} has no .EFI loader; refusing to build a boot partition firmware cannot boot")
    existing = engine.volume_named(name)
    if existing:
        # Trusted by name only once sealed with content in it (#1486, finding
        # b1f023b660ea): the name is taken before mkfs and the copy, so an
        # interrupted build leaves a volume of this name that is open and
        # empty or half written. That is rebuilt, never reused.
        if existing.get("sealed") and existing.get("allocated_bytes", 0) > 0:
            print(f"    esp {name} reused")
            return existing["id"]
        print(f"    esp {name} found unsealed (an interrupted build); rebuilding it")
        discard_volume(engine, existing["id"])

    vol = engine.post("/volumes", {"name": name, "size": esp["size"], "tier": "hot", **placement(engine)})
    try:
        dev, ex = attach(engine, vol["id"], subsystem)
        try:
            run(f"mkfs.vfat {mkfs_args} -n {esp.get('label', 'EFI')} {dev}")
            fat, clusters, bps = esp_fat(dev)
            print(f"    esp {name}: FAT{fat}, {clusters} clusters of {bps}-byte sectors")
            mnt = f"/tmp/esp-{os.getpid()}"
            os.makedirs(mnt, exist_ok=True)
            run(f"mount {dev} {mnt}")
            try:
                run(f"cp -a {src}/. {mnt}/")
                run("sync")
                bad = esp_tree_problems(src, mnt)
            finally:
                run(f"umount {mnt}", check=False)
                os.rmdir(mnt)
            if bad:
                raise RuntimeError(f"esp {name}: the copy does not read back: " + "; ".join(bad[:5]))
            r = subprocess.run(["fsck.fat", "-n", dev], capture_output=True, text=True)
            if r.returncode != 0:
                raise RuntimeError(f"esp {name}: fsck.fat -n: {(r.stdout + r.stderr).strip()[:300]}")
        finally:
            detach(engine, ex)
        engine.post(f"/volumes/{vol['id']}/seal", {})
    except BaseException:
        # Nothing half made is left under the ESP's name (#1486).
        discard_volume(engine, vol["id"])
        raise
    print(f"    esp {name} written ({', '.join(loaders)}), checked and sealed")
    return vol["id"]


def esp_loaders(src):
    """The EFI loaders in an ESP's source: every *.EFI file, by its path in the
    ESP (EFI/BOOT/BOOTX64.EFI where firmware looks by default). An ESP with
    none boots nothing."""
    out = []
    for root, _, files in os.walk(src):
        for f in files:
            if f.upper().endswith(".EFI"):
                out.append(os.path.relpath(os.path.join(root, f), src))
    return sorted(out)


def esp_tree_problems(src, mnt):
    """Every file of the source, read back from the written FAT: missing or
    different is a problem (#1486). FAT names are case-insensitive, so a
    name is matched as the filesystem stores it."""
    bad = []
    for root, _, files in os.walk(src):
        for f in sorted(files):
            p = os.path.join(root, f)
            rel = os.path.relpath(p, src)
            q = os.path.join(mnt, rel)
            if not os.path.isfile(q):
                bad.append(f"{rel} missing")
            elif digest_of(q) != digest_of(p):
                bad.append(f"{rel} differs")
    return bad


def discard_volume(engine, volume_id):
    """Withdraw a volume's exports (a served volume cannot be deleted) and
    delete it. Best effort: what is left is said, never hidden."""
    try:
        for e in engine.get("/exports").get("items", []):
            if e.get("volume_id") == volume_id:
                detach(engine, e["id"])
        engine.delete(f"/volumes/{volume_id}")
    except Exception as e:  # noqa: BLE001 - said, and the caller's error is the one raised
        print(f"    could not discard volume {volume_id}: {e}")


# The edition this run is composing, set from the build manifest in main().
# Module-level because the spec filters are called from several places and
# threading it through every one of them would be noise.
EDITION = "cilium"


def cmdline_for(text, spec, edition):
    """The kernel command line this edition actually needs.

    `rd.stormblock.mount=` is a list of `<golden>:<path>`, written out by
    hand in the spec — which is exactly one edition's list. An image built
    with EDITION=flowsdn does not have a `cilium-operator` golden, and a
    command line that asks to mount one is asking for a volume that is not
    there.

    So the list is filtered against the goldens this edition composes, and
    the ones that exist only here are added. The spec keeps naming every
    mount once; which of them apply is derived rather than maintained in a
    second place, which is what makes a third edition a matter of tagging
    entries rather than editing a 2 kB string.
    """
    m = re.search(r"rd\.stormblock\.mount=(\S+)", text)
    if not m:
        return text

    # Every golden this edition will have, from both slabs.
    have = set()
    for section in ("slab", "data_slab"):
        for g in for_edition(spec.get(section, {}).get("golden", []), edition):
            have.add(g["name"])

    kept, dropped = [], []
    for pair in m.group(1).split(","):
        name = pair.split(":", 1)[0]
        # Unknown names are kept rather than dropped: the mount list carries
        # entries the slab spec does not name (`modules`, the pallets), and
        # silently removing one would be a node with a missing filesystem and
        # nothing to explain it. Only a name the spec knows about *and* this
        # edition excludes is removed.
        known = any(
            g["name"] == name
            for section in ("slab", "data_slab")
            for g in spec.get(section, {}).get("golden", [])
        )
        if known and name not in have:
            dropped.append(name)
        else:
            kept.append(pair)

    # The release manifest, mounted read-only. Added here because the volume
    # it names is made at compose time: the spec cannot name a volume that
    # does not exist until this script runs.
    if not any(p.startswith("release:") for p in kept):
        kept.append("release:/etc/stormcos/release")

    if dropped:
        print(f"    cmdline: dropped {', '.join(dropped)} — not in the {edition} edition")
    return text[: m.start(1)] + ",".join(kept) + text[m.end(1) :]


# x86's COMMAND_LINE_SIZE, the terminating NUL included. The EFI stub cuts a
# longer line at the last whole word that fits and boots anyway: 11.68's 2208
# bytes lost all of rd.stormblock.mount=, so nothing was mounted and no
# workload started (#236).
CMDLINE_MAX = 2047
# What stormuefi 0.8 appends: ` stormuefi.pallet=<guid> stormuefi.disk=<guid>`.
STORMUEFI_IDENTITY = 1 + len("stormuefi.pallet=") + 36 + 1 + len("stormuefi.disk=") + 36


def cmdline_fits(text):
    """Refuse a command line the kernel would truncate (#236)."""
    n = len(text.encode())
    if n > CMDLINE_MAX:
        raise RuntimeError(
            f"the kernel command line is {n} bytes; x86 takes {CMDLINE_MAX} and the "
            f"EFI stub drops whole words past it, rd.stormblock.mount= first (#236)")
    room = CMDLINE_MAX - n
    note = "" if room >= STORMUEFI_IDENTITY else (
        f" — less than the {STORMUEFI_IDENTITY} stormuefi 0.8+ appends")
    print(f"    cmdline: {n} bytes, {room} to spare{note}")
    return n


def build_edition(build_root):
    """Which edition this build is, from its own manifest.

    Read rather than passed, because it is a fact about the build that has
    already happened. A `--edition` argument here could disagree with what was
    built, and the one place that cannot be wrong is the build's own record.
    """
    tsv = os.path.join(build_root, "build", "manifest.tsv")
    if os.path.isfile(tsv):
        for line in open(tsv, encoding="utf-8"):
            parts = line.rstrip("\n").split("\t")
            if parts and parts[0] == "edition" and len(parts) > 1:
                return parts[1]
    # A build from before editions existed is a cilium build; that is what
    # every release up to 11.11 is, and guessing anything else would make
    # those unreproducible.
    return "cilium"


def for_edition(items, edition):
    """Spec entries that belong in this edition.

    An entry with no `edition` is in every image — which is almost all of
    them. An entry that names one is only in that one, so `EDITION=flowsdn`
    does not fail the compose looking for a cilium-operator golden nothing
    built, three steps after the build that quietly did not build it.
    """
    return [i for i in items if i.get("edition") in (None, edition)]


def manifest_volume(engine, version, manifest, components, subsystem):
    """The release manifest, as a volume the node carries.

    **The point of the whole exercise.** Every asset in a release has had a
    sha256 since the beginning, and until now all of them lived on the build
    box: the node ran a release and had no way to say which one, let alone
    whether what it was running still matched. Verification that only happens
    where the artefact is produced is not sovereignty — it is a promise the
    machine itself cannot check.

    So the manifest ships *in the image*, as a small read-only volume mounted
    at `/etc/stormcos/release`. The node can then answer "am I what I claim to
    be" from its own disk, at boot and whenever it is asked, with no registry,
    no network and nobody's word for it.

    It does not record its own digest — a file cannot contain its own hash —
    so this volume is covered by the slab it sits in and by the release record
    on the registry, not by itself.
    """
    doc = {
        "version": version,
        "created_unix": int(time.time()),
        "components": components,
        "assets": manifest,
    }
    body = json.dumps(doc, indent=2, sort_keys=True).encode()
    # Content-addressed like everything else: two releases with identical
    # manifests share one volume, and any change is a different volume.
    name = f"release-{hashlib.sha256(body).hexdigest()[:16]}"
    existing = engine.volume_named(name)
    if existing:
        print(f"    manifest {name} reused ({len(manifest)} assets)")
        return existing["id"]

    vol = engine.post("/volumes", {"name": name, "size": "16M", "tier": "hot", **placement(engine)})
    dev, ex = attach(engine, vol["id"], subsystem)
    mnt = f"/tmp/relman-{os.getpid()}"
    try:
        run(f"mkfs.ext4 -q -L release {dev}")
        os.makedirs(mnt, exist_ok=True)
        run(f"mount {dev} {mnt}")
        try:
            with open(os.path.join(mnt, "manifest.json"), "wb") as f:
                f.write(body)
            # A plain-text copy, so a person on a node with no tooling can
            # still read what it is running.
            with open(os.path.join(mnt, "version"), "w") as f:
                f.write(version + "\n")
            run("sync")
        finally:
            run(f"umount {mnt}")
    finally:
        detach(engine, ex)
        try:
            os.rmdir(mnt)
        except OSError:
            pass
    # Sealed: the manifest is what the release *is*, and a writable copy of it
    # is not evidence of anything.
    engine.post(f"/volumes/{vol['id']}/seal", {"force": True})
    print(f"    manifest {name} written ({len(manifest)} assets, {len(body)} bytes)")
    return vol["id"]


def slab_volume(engine, spec, section, role, name, size, blob_of, version, edition="cilium"):
    """A slab as a composed volume: nothing but its record is written.

    The spec names each golden as `pallet:<pallet>/<member>`; the member is a
    blob volume already on the appliance, so that is what the golden's slots
    are mapped onto. The clone names, the template flag and any explicit size
    travel through unchanged — they are what the kernel command line and the
    boot manifest refer to.
    """
    goldens = []
    for g in for_edition(section.get("golden", []), edition):
        src = g.get("from", "")
        if src.startswith("volume:"):
            volume = src[len("volume:"):]
        elif src.startswith("pallet:"):
            pallet, member = src[len("pallet:"):].split("/", 1)
            volume = blob_of.get((pallet, member))
            if volume is None:
                sys.exit(f"{name}: golden '{g['name']}' names {src}, which no pallet member in the spec provides")
        else:
            sys.exit(f"{name}: golden '{g['name']}' has no pallet: or volume: source ({src!r}); "
                     "a composed slab shares volumes and cannot take a file")
        entry = {"name": g["name"], "volume": volume, "template": bool(g.get("template", False))}
        # owner (#1455, stormblock#670, engine >= 24.39.0): the clone is born
        # claimed by its service.
        for k in ("golden_name", "clone", "size", "owner"):
            if g.get(k) is not None:
                entry[k] = g[k]
        if g.get("clones"):
            entry["clones"] = list(g["clones"])
        goldens.append(entry)
    req = {
        "name": name,
        "size": str(size),
        "role": role,
        "tier": section.get("tier", "hot"),
        "goldens": goldens,
        "placement": placement(engine)["role"],
    }
    if section.get("meta_size"):
        req["meta_size"] = section["meta_size"]
    r = engine.post("/volumes/compose/slab", req)
    rep = r.get("slab", {})
    print(f"    {name:<26} {len(goldens)} golden(s), {len(rep.get('volumes', []))} volumes  "
          f"shared {human(rep.get('shared_bytes', 0))}  written {human(rep.get('written_bytes', 0))}")
    return r["id"], r.get("virtual_size_bytes", size)


def kernel_version(build_root):
    """The kernel this build packs, as the build recorded it (#57).

    build-goldens.sh records `build/vmlinuz` in `build/manifest.tsv` as a
    `kernel` row whose provenance is `kernel <uname -r>`. The architecture
    suffix is dropped, so the label reads like a package's version-release
    (`7.2.5-100.fc43`). None when the build recorded no kernel.
    """
    tsv = os.path.join(build_root, "build", "manifest.tsv")
    if not os.path.exists(tsv):
        return None
    for line in open(tsv, encoding="utf-8"):
        parts = line.rstrip("\n").split("\t")
        if len(parts) > 4 and parts[0] == "kernel":
            m = re.search(r"(?:^|\s)kernel (\S+)", parts[4])
            if m:
                return re.sub(r"\.(x86_64|aarch64)$", "", m.group(1))
    return None


def _kernel_of_manifest(manifest):
    """A published release's kernel, from its manifest's `kernel` entry: the
    build's `kernel <uname -r>` provenance, or failing that the entry's
    `version` (older releases), arch dropped. None when it has none."""
    kernels = [e for e in manifest or [] if e.get("kind") == "kernel"]
    # The build's own record first: releases up to 11.5x also carry a second
    # `kernel` entry whose `version` is the spec's hand-written label (#57).
    for e in kernels:
        m = re.search(r"(?:^|\s)kernel (\S+)", str(e.get("provenance", "")))
        if m:
            return re.sub(r"\.(x86_64|aarch64)$", "", m.group(1))
    for e in kernels:
        if e.get("version"):
            return re.sub(r"\.(x86_64|aarch64)$", "", str(e["version"]))
    return None


def previous_kernel(engine, version, look=10):
    """(release, kernel) of the newest published release before `version`
    that records a kernel, or (None, None)."""
    def key(v):
        try:
            return [int(x) for x in str(v).split(".")]
        except ValueError:
            return [0]
    d = engine.get("/releases")
    items = d.get("items", d if isinstance(d, list) else [])
    versions = sorted({str(r.get("version")) for r in items if r.get("version")}, key=key, reverse=True)
    versions = [v for v in versions if key(v) < key(version)][:look]
    for v in versions:
        d = engine.get(f"/releases/{v}")
        k = _kernel_of_manifest(d.get("release", d).get("manifest"))
        if k:
            return v, k
    return None, None


def kernel_move(built, prev_release, prev_kernel, asked):
    """Refuse a kernel the release did not ask for (#56).

    11.29 and 11.30 shipped 6.17.1 after 11.28 ran 7.2.5: the build had moved
    to a box whose module tree was older, and nothing compared a release's
    kernel with the one before it. The build already refuses modules that do
    not match its own kernel; this is the same refusal one level up. A move is
    allowed only when `--kernel` names the kernel being composed. Returns the
    line to print; raises RuntimeError to stop.
    """
    if not built:
        raise RuntimeError("build/manifest.tsv records no kernel, so this release's kernel cannot be checked")
    if asked and asked != built:
        raise RuntimeError(f"--kernel {asked}, and the build packs {built}")
    if not prev_kernel:
        return f"kernel {built} (no earlier release records one)"
    if built == prev_kernel:
        return f"kernel {built}, as {prev_release}"
    if asked == built:
        return f"kernel {prev_kernel} ({prev_release}) -> {built}, as asked (--kernel)"
    raise RuntimeError(f"kernel {built}, and the previous release {prev_release} ran {prev_kernel}: "
                       f"a kernel change nobody asked for. --kernel {built} to move deliberately, "
                       f"or build with KERNEL={prev_kernel} to stay")


def pallet_label(pallet, kver):
    """A pallet's version label (#57).

    A pallet that carries a kernel is labelled with that kernel's version,
    taken from what the build packed rather than from the spec: a label
    written by hand in image.toml said 6.17.1-300.fc43 for weeks while the
    pallet booted 7.2.5, and stormuefi's boot ladder and an operator both
    read the label. A spec label that disagrees is refused,
    so the two cannot drift silently again. Any other pallet keeps its spec
    label.
    """
    label = pallet.get("version_label")
    if not any(m.get("role") == "kernel" for m in pallet.get("members", [])):
        return label
    if not kver:
        raise RuntimeError(f"pallet {pallet['name']} carries a kernel, and build/manifest.tsv records "
                           "no kernel version to label it with")
    if label and label != kver:
        raise RuntimeError(f"pallet {pallet['name']}: the spec labels it {label}, and the kernel it "
                           f"carries is {kver}. Drop version_label: a kernel pallet is labelled from its kernel")
    return kver


def manifest_entries(build_root, spec):
    """What is *in this release*, digest by digest.

    Two sources, and they have to agree. `build/manifest.tsv` is the build's
    record of what it produced, and it carries the provenance — the commit,
    the package version — that a digest alone cannot. `BLOB_DIGESTS` is what
    this run actually read off the disk and uploaded.

    Where both describe the same file the digests are compared and a
    disagreement fails the release. That is the whole point of a manifest: an
    image built from a stale golden reported as fresh is the failure this
    exists to prevent, and it has happened here twice.

    Where only the blobs know — the kernel and the initramfs, which
    `build-goldens.sh` does not record because it does not make them — the
    entry is written from the file itself rather than left out. 10.38 shipped
    a manifest describing 69 components and neither of the two that actually
    boot the machine.
    """
    tsv = os.path.join(build_root, "build", "manifest.tsv")
    entries, by_name = [], {}
    if os.path.exists(tsv):
        for line in open(tsv, encoding="utf-8"):
            parts = line.rstrip("\n").split("\t")
            if len(parts) < 4 or parts[0] in ("build", "dirty"):
                continue
            kind, name, digest, size = parts[:4]
            prov = parts[4] if len(parts) > 4 else ""
            e = {"kind": kind, "name": name, "digest": digest}
            try:
                e["size_bytes"] = int(size)
            except ValueError:
                pass
            if prov:
                e["provenance"] = prov
                m = re.match(r"^[^@\s]+@(v?\d[\w.\-]*)$", prov.split()[0])
                if m:
                    e["version"] = m.group(1)
            entries.append(e)
            by_name[name] = e

    described = set()
    mismatched = []
    for p in sorted(BLOB_DIGESTS):
        digest, size = BLOB_DIGESTS[p]
        stem = os.path.basename(p)
        stem = stem[:-4] if stem.endswith(".img") else stem
        described.add(p)
        e = by_name.get(stem)
        if e is None:
            continue
        if e["digest"] not in ("", digest) and not digest.startswith(e["digest"]):
            mismatched.append(f"{stem}: manifest says {e['digest'][:16]}, the image carries {digest[:16]}")
        e["size_bytes"] = size
        e["digest"] = digest
    if mismatched:
        sys.exit("the manifest does not describe what is being composed:\n  " + "\n  ".join(mismatched))

    # The two the build does not record, named by the roles they hold in the
    # spec rather than by their filenames.
    roles = {}
    for pal in spec.get("pallet", []):
        for m in pal.get("members", []):
            if m.get("file") and m.get("role") in ("kernel", "initramfs"):
                roles[m["file"]] = (m["role"], pal.get("version_label", ""))
    for p, (role, label) in roles.items():
        # Recorded by the build already under its file's name (`vmlinuz`):
        # an entry by role as well gave every release a second `kernel`
        # entry, labelled from the spec (6.17.1 while it shipped 7.2.5, #57).
        stem = os.path.basename(p)
        stem = stem[:-4] if stem.endswith(".img") else stem
        if p not in BLOB_DIGESTS or role in by_name or stem in by_name:
            continue
        digest, size = BLOB_DIGESTS[p]
        e = {"kind": role, "name": role, "digest": digest, "size_bytes": size,
             "provenance": p}
        if label:
            e["version"] = label
        entries.append(e)
    return entries


def components_of(manifest):
    """Which source commit each component in this release was built from.

    The manifest already records `stormblock@7b5a50f` on every asset that came
    from a repo, but it records it per *asset* — 77 rows, several of them for
    the same component, and 39 with no commit at all because a blank
    filesystem or a converted container image has no repo behind it. Asking
    "does this release have the fix I landed in stormblock yesterday" meant
    reading all 77 and doing the grouping by eye.

    This is that grouping, once, at the release: component -> commit. It is
    what makes a fix traceable to a version, which is the question asked
    after every incident and the one nothing here could answer.

    A component appearing at two commits in one release is a real fault —
    two assets built from different checkouts of the same repo — so it is
    recorded rather than collapsed, and `conflicts` names it.
    """
    seen = {}
    for e in manifest:
        prov = str(e.get("provenance", ""))
        # `name@commit`, and `name@commit:fulldigest` where a stamp carries
        # both. Anything else is a tar digest or a container reference, which
        # has no commit by nature.
        m = re.match(r"^([A-Za-z0-9_.-]+)@([0-9a-f]{7,40})\b", prov)
        if not m:
            continue
        name, commit = m.group(1), m.group(2)
        seen.setdefault(name, {}).setdefault(commit, []).append(e.get("name"))

    components, conflicts = {}, {}
    for name, commits in sorted(seen.items()):
        if len(commits) == 1:
            commit = next(iter(commits))
            components[name] = {"commit": commit, "assets": sorted(commits[commit])}
        else:
            # Two checkouts of one repo in one image. Whichever asset is
            # wrong, the release cannot be described by a single commit and
            # saying so is the only honest answer.
            components[name] = {
                "commit": sorted(commits, key=lambda c: -len(commits[c]))[0],
                "assets": sorted(a for v in commits.values() for a in v),
            }
            conflicts[name] = {c: sorted(v) for c, v in commits.items()}
    return components, conflicts


def set_boothost(engine, tag, volume_name, label, deadline_s=240):
    """Point boothost/<tag> at a release, and prove it.

    Retried, and verified by reading it back. Right after a publish the
    engine's API stalls for a minute or two, and a single PUT with a long
    timeout either hung the build or failed it -- twice a release was built,
    the node wiped and power-cycled, and it booted the *previous* release
    because the repoint had silently not happened. Success is only ever a
    read-back that names the new label.
    """
    import urllib.request as _u
    # The release has to exist before anything points at it. The read-back
    # below only proves the *label* moved: a repoint to a release whose build
    # had failed passed it, the node was wiped, and it booted the previous
    # release while everything reported the new one.
    if engine.volume_named(volume_name) is None:
        raise RuntimeError(f"no volume {volume_name} on {engine.base}: release {label} is not published")
    path = f"/synonyms/boothost/{tag}"
    body = json.dumps({"volume": volume_name, "label": label}).encode()
    start, wait, last = time.time(), 2, "no attempt"
    while time.time() - start < deadline_s:
        try:
            req = _u.Request(engine.api + path, data=body, method="PUT")
            req.add_header("Content-Type", "application/json")
            back = _u.Request(engine.api + path)
            if engine.token:
                for r in (req, back):
                    r.add_header("Authorization", f"Bearer {engine.token}")
            _u.urlopen(req, timeout=20).read()
            with _u.urlopen(back, timeout=20) as r:
                got = json.loads(r.read().decode()).get("label")
            if got == label:
                print(f"  boothost/{tag} -> {label}  (verified after {time.time() - start:.0f}s)")
                return
            last = f"read back {got!r}"
        except Exception as e:  # timeouts and 5xx while the engine is busy
            last = str(e)
        time.sleep(wait)
        wait = min(wait * 2, 20)
    raise RuntimeError(f"boothost/{tag} was not repointed to {label} within {deadline_s}s: {last}")


def publish(engine, version, volume_name, notes, build_root, boothost, demote, spec):
    manifest = manifest_entries(build_root, spec)
    components, conflicts = components_of(manifest)
    body = {
        "version": version,
        "volume": volume_name,
        "created_unix": int(time.time()),
        "manifest": manifest,
        # The cross-check: which commit of each repo this release carries.
        "components": components,
    }
    if conflicts:
        body["component_conflicts"] = conflicts
        for name, commits in conflicts.items():
            print(f"  WARNING: {name} appears at {len(commits)} different commits in one image:")
            for c, assets in commits.items():
                print(f"             {c}  {', '.join(assets)}")
    if notes:
        body["notes"] = notes
    if demote:
        body["demote_previous"] = demote
    engine.post("/releases", body)
    print(f"  published:   /api/v1/releases/{version}  ({len(body['manifest'])} manifest entries)")
    if components:
        print(f"  built from:  {len(components)} component(s)")
        for name, c in sorted(components.items()):
            print(f"     {name:<22} {c['commit']}")
    if boothost:
        set_boothost(engine, boothost, volume_name, version)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--spec", default="deploy/image.toml")
    ap.add_argument("--engine", default=os.environ.get("STORMBLOCK_ENGINE", "http://forge.g16.lo:9090"))
    ap.add_argument("--version", required=True, help="release version, e.g. 10.36")
    ap.add_argument("--size", default="32G")
    # Paths in the spec are relative to where the build wrote its outputs, not
    # to where the spec is kept. The spec lives in git; the outputs live on the
    # build drive.
    # The subsystem the engine serves exports through. Named here rather than
    # assumed, so a second appliance with a different NQN needs an argument and
    # not an edit.
    ap.add_argument("--subsystem",
                    default=os.environ.get("STORMBLOCK_NQN", "nqn.2026-09.lo.g16:stormcos"))
    # The root the build actually wrote to, resolved the same way it resolves
    # it. These were two separate constants -- the build preferring
    # /build/stormcos and this defaulting to /build/stormpump -- and they
    # diverged silently the moment the first directory came into existence:
    # the build wrote its goldens and its map to one root while the compose
    # read a map from the other, left over from the previous day. A release
    # then composed from stale goldens and said nothing, because every name it
    # looked up was present in the old map.
    ap.add_argument("--build-root", default=os.environ.get("STORM_BUILD_ROOT", default_build_root()))
    ap.add_argument("--layout", choices=("full", "slim"), default="full",
                    help="slim: lay down only the pallet firmware reads, and put "
                         "everything else in the slabs once")
    ap.add_argument("--publish", action="store_true",
                    help="record the composed disk as a release: manifest from build/manifest.tsv, notes from --notes")
    ap.add_argument("--notes", help="file holding the release notes")
    ap.add_argument("--boothost", metavar="TAG",
                    help="re-point boothost/<TAG> at the new release (implies --publish)")
    ap.add_argument("--demote", default="cool",
                    help="tier the release this one replaces is moved to; '' leaves it")
    ap.add_argument("--kernel", metavar="VERSION",
                    help="the kernel this release moves to (e.g. 7.2.5-100.fc43); without it, a "
                         "kernel different from the previous release's is refused (#56)")
    args = ap.parse_args()

    # Which edition the build produced. Read from its manifest rather than
    # taken as an argument: an argument could disagree with what was built,
    # and the build's own record is the one thing that cannot.
    global EDITION
    EDITION = build_edition(args.build_root)
    print(f"== edition: {EDITION} ==")

    if args.boothost:
        args.publish = True
    notes = open(args.notes, encoding="utf-8").read() if args.notes else None

    engine = Engine(args.engine)
    spec_dir = os.path.dirname(os.path.abspath(args.spec)) or "."
    spec = tomllib.load(open(args.spec, "rb"))
    if not os.path.isdir(args.build_root):
        sys.exit(f"no build root at {args.build_root} - nothing to compose from")
    os.chdir(args.build_root)

    # The kernel, against the release before this one, before anything is
    # written (#56).
    try:
        print("== " + kernel_move(kernel_version(args.build_root), *previous_kernel(engine, args.version),
                                  args.kernel) + " ==")
    except RuntimeError as e:
        sys.exit(str(e))

    before = engine.get("/slabs")
    free_before = sum(s.get("free_slots", 0) for s in before.get("items", []))

    print(f"== inputs, as volumes ==")
    # Every member of every pallet, whether or not its pallet is laid down:
    # the slab goldens name their content as `pallet:<pallet>/<member>`, and
    # that is a reference to the *declaration*, not to a partition.
    blobs = {}          # path -> (volume_id, byte length)
    blob_of = {}        # (pallet, member) -> volume id, for the slabs
    member_vol = {}     # (pallet, member) -> (volume id, len or None)
    # What the build wrote as volumes, then the pinned images it converted.
    # The first covers everything once build-goldens.sh is fileless; the
    # second is what it fell back to while only the registry path was.
    already = sealed_goldens(spec_dir, engine)
    already.update(built_goldens(args.build_root, engine))
    for p in spec.get("pallet", []):
        # The same edition filter as the pallet composition below.
        #
        # It was applied there and not here, so a cilium build walked every
        # member in the spec — including flowsdn's — and went looking for a
        # `flowsdn.img` that a cilium build has no reason to produce. The
        # filter has to be on every pass over the spec, not on the pass that
        # happens to build something.
        for m in for_edition(p.get("members", []), EDITION):
            f = m.get("file")
            if not f:
                continue
            g = already.get(m["name"])
            if g:
                print(f"    {m['name']:<24} {g['name']}  the golden itself, not a copy")
                member_vol[(p["name"], m["name"])] = (g["id"], None)
                blob_of[(p["name"], m["name"])] = g["id"]
                continue
            # A golden is a volume. There is no image file to fall back to.
            #
            # `build-goldens.sh` writes every golden straight into its volume;
            # nothing produces `build/goldens/<name>.img` any more. So a golden
            # missing from the map means the build did not make it -- and
            # reaching for the file turned that into `FileNotFoundError:
            # build/goldens/stormipmi.img`, which names a path that is not
            # supposed to exist and sends you looking for a missing file
            # instead of a missing golden.
            #
            # It hid a worse thing than it reported: the build and the compose
            # had diverged about which root they use, so the map being read was
            # the previous day's. Every name still in that map resolved
            # happily, and only the one golden added since failed -- as a file
            # error. A release composed from stale goldens and said nothing.
            if "/goldens/" in f or os.path.basename(os.path.dirname(f)) == "goldens":
                sys.exit(
                    f"golden '{m['name']}' is not in {args.build_root}/build/"
                    f"golden-volumes.tsv, so this build did not make it.\n"
                    f"  A golden is a volume; there is no image file to use instead.\n"
                    f"  Either build it, or check that the build wrote to the root this\n"
                    f"  compose is reading -- they must be the same one."
                )
            if f not in blobs:
                blobs[f] = blob_volume(engine, f, args.subsystem)
            member_vol[(p["name"], m["name"])] = (blobs[f][0], blobs[f][1])
            blob_of[(p["name"], m["name"])] = blobs[f][0]

    # Which pallets are laid down as partitions.
    #
    # Every golden is declared twice in the spec and meant both times: once as
    # a pallet member, once as a slab golden cloned from it. Measured on 10.39
    # that is 8.35 GB of pallets and 8.29 GB of slabs for 8.41 GB of distinct
    # content - the image describes itself 1.98 times.
    #
    # Only two of those partitions are ever read. Firmware reads the ESP, and
    # then the boot pallet, for a kernel, an initramfs and a command line.
    # Everything after that comes out of the slab: `rd.stormblock.mount=` names
    # slab volumes, and the `/pallets/...` paths it mounts them at are mount
    # points, not partitions. Nothing opens system1, kube1 or data1 at any
    # point in a boot; they are a staging area that `image build` copies into
    # the slab.
    #
    # So a slim layout composes the boot pallet and lets the slabs be the only
    # copy of the rest. The spec does not change - which is the point. The
    # layout was always a composition choice waiting for compositions to
    # exist.
    BOOT_ROLES = ("kernel", "initramfs", "cmdline")
    def is_boot_pallet(p):
        return any(m.get("role") in BOOT_ROLES for m in p.get("members", []))

    if args.layout == "slim":
        composed = [p for p in spec.get("pallet", []) if is_boot_pallet(p)]
        if not composed:
            sys.exit("--layout slim: no pallet carries a kernel, so firmware would have nothing to read")
        print(f"== layout: slim — {', '.join(p['name'] for p in composed)} laid down, "
              f"{len(spec.get('pallet', [])) - len(composed)} pallet(s) live only in the slabs ==")
    else:
        composed = list(spec.get("pallet", []))

    # Every label settled before any pallet is written: a spec that
    # mislabels a kernel stops the compose here, not half-way (#57).
    kver = kernel_version(args.build_root)
    try:
        for p in composed:
            pallet_label(p, kver)
    except RuntimeError as e:
        sys.exit(str(e))

    print("== pallets, composed over those volumes ==")
    pallet_vols = {}
    pallet_sizes = {}
    for p in composed:
        members = []
        digest_parts = []
        for m in for_edition(p.get("members", []), EDITION):
            # A slim boot pallet carries what firmware reads and nothing else.
            # `modules`, `gpu` and `misc` are members of it so they version
            # with the kernel, and they are mounted from their slab clones -
            # so in a slim image they are in the slab, once, and still ship
            # and roll back with the kernel because they ship in the release.
            if args.layout == "slim" and m.get("role") not in BOOT_ROLES:
                continue
            entry = {"name": m["name"], "role": m["role"], "kind": m.get("kind", "raw")}
            # What this member contributes to the pallet's identity, captured
            # here so it cannot drift from what is actually composed. Content,
            # never a volume id: ids differ per run for identical bytes, and a
            # pallet that can never be reused would recompose the kernel on
            # every release.
            part = f"{m['name']}\0{m['role']}\0{m.get('kind', 'raw')}\0"
            if m.get("file"):
                vid, length = member_vol[(p["name"], m["name"])]
                part += BLOB_DIGESTS.get(m["file"], (str(vid),))[0]
                entry["volume"] = vid
                # A sealed golden's length is its own; only a blob, which is a
                # file written into a rounded-up volume, has to say where the
                # content stops.
                if length is not None:
                    entry["len"] = str(length)
            elif m.get("text") is not None:
                text = m["text"]
                # The manifest is mounted read-only at /etc/stormcos/release.
                #
                # Appended here rather than written into image.toml because
                # the volume is made at compose time: the spec cannot name a
                # volume that does not exist until this script runs.
                if m.get("role") == "cmdline":
                    text = cmdline_for(text, spec, EDITION)
                    cmdline_fits(text)
                entry["text"] = text
                part += hashlib.sha256(text.encode()).hexdigest()
            digest_parts.append(part)
            members.append(entry)
        # Named by what is in it, not by the release that first wanted it.
        #
        # A pallet is a function of its members: the same kernel, initramfs
        # and command line compose the same pallet, and a release that changes
        # none of them should not produce a second one. Naming it
        # `kernel1-10.41` guaranteed a new volume every release even when
        # nothing in it moved - the members were shared, so the bytes were
        # not copied, but the pallet header was rewritten and a fresh artifact
        # appeared for every release for the life of a kernel.
        #
        # This is what the ESP has always done (`esp-<digest>`, "reused"), and
        # a pallet has the same property. The digest covers everything the
        # pallet header records, so a change to a member's content, its name,
        # its role, the pallet's kind or its version label all produce a
        # different pallet - and nothing else does.
        # Digested from the members being composed, not from the spec.
        #
        # This walked `p["members"]` and hashed `m["text"]` — the *spec's*
        # text — while the entries actually written come from `members`,
        # built above. Anything decided at compose time therefore did not
        # reach the digest, an older pallet matched, and "reused" handed back
        # a pallet whose command line was the one from before the change.
        #
        # It is silent, which is the worst part: the release is composed, the
        # node boots, and the edit is simply not there. The first thing
        # composed at compose time — the release manifest's mount — was
        # dropped exactly this way, and it took a node that could not find
        # /etc/stormcos/release to notice.
        label = pallet_label(p, kver)
        h = hashlib.sha256()
        h.update(f"{p['name']}\0{p.get('kind')}\0{label}\0".encode())
        for part in digest_parts:
            h.update(part.encode())
            h.update(b"\0")
        pname = f"{p['name']}-{h.hexdigest()[:16]}"

        existing = engine.volume_named(pname)
        if existing and existing.get("sealed"):
            pallet_vols[p["name"]] = existing["id"]
            pallet_sizes[p["name"]] = existing["virtual_size_bytes"]
            print(f"    {p['name']:<10} {len(members)} member(s)  {pname}  reused")
            continue

        req = {
            "name": pname,
            "pallet": p["name"],
            "kind": p.get("kind"),
            "version_label": label,
            "members": members,
            "sealed": True,
            **placement(engine),
        }
        r = engine.post("/volumes/compose/pallet", req)
        pallet_vols[p["name"]] = r["id"]
        pallet_sizes[p["name"]] = r.get("virtual_size_bytes") or r.get("pallet", {}).get("virtual_size", 0)
        print(f"    {p['name']:<10} {len(members)} member(s)  {pname}  {r.get('allocated_human', '?')} written")

    print("== the ESP ==")
    esp_id = esp_volume(engine, args.build_root, spec["esp"], args.subsystem)

    # The slabs. The data slab is sized by the spec; the system slab takes the
    # rest of the disk, which is what `size = "rest"` means in image.toml.
    # The disk is laid out on slot boundaries with a GPT slot at each end, so
    # the rest is what those and every partition before it leave.
    slot = max((s.get("slot_size", 0) for s in before.get("items", [])), default=1 << 20) or (1 << 20)
    total = parse_size(args.size)
    used = 2 * slot + align_up(parse_size(spec["esp"].get("size", "64M")), slot)
    used += sum(align_up(int(pallet_sizes[p["name"]]), slot) for p in composed)
    print("== the release manifest, carried by the node ==")
    rel_manifest = manifest_entries(args.build_root, spec)
    rel_components, _ = components_of(rel_manifest)
    manifest_vid = manifest_volume(engine, args.version, rel_manifest, rel_components, args.subsystem)

    print("== the slabs, composed over the same volumes ==")
    slab_parts = []
    data = spec.get("data_slab")
    if data:
        dsize = data.get("size")
        if not dsize or str(dsize).lower() == "rest":
            sys.exit("[data_slab] needs an explicit size; it is laid before the system slab")
        dsize = align_up(parse_size(dsize), slot)
        used += dsize
        did, _ = slab_volume(engine, spec, data, "data", f"stormblock-data-{args.version}", dsize,
                             blob_of, args.version, EDITION)
        slab_parts.append({"volume": did, "name": data.get("name", "stormblock-data"), "type": "data-slab"})
    system = spec.get("slab")
    if system:
        ssize = system.get("size")
        if not ssize or str(ssize).lower() == "rest":
            ssize = total - used
        else:
            ssize = align_up(parse_size(ssize), slot)
        if ssize < 64 * slot:
            sys.exit(f"the system slab would be {human(ssize)}: the disk is too small for what precedes it")
        used += ssize
        # The manifest goes in the system slab beside the goldens it
        # describes, so it is replaced wholesale by an install exactly as they
        # are. A manifest in the data half would survive an image it no longer
        # describes, which is worse than not having one.
        system = dict(system)
        system["golden"] = list(system.get("golden", [])) + [
            {"name": "release", "from": f"volume:{manifest_vid}"}
        ]
        sid, _ = slab_volume(engine, spec, system, "system", f"stormblock-{args.version}", ssize,
                             blob_of, args.version, EDITION)
        slab_parts.append({"volume": sid, "name": system.get("name", "stormblock"), "type": "slab"})

    print("== the disk, composed over all of it ==")
    parts = [{"volume": esp_id, "name": "esp", "type": "esp"}]
    for p in composed:
        parts.append({
            "volume": pallet_vols[p["name"]],
            "name": p["name"],
            "type": "pallet",
            "priority": p.get("priority"),
        })
    parts.extend(slab_parts)
    disk_name = f"stormcos-sno-{args.version}"
    disk = engine.post("/volumes/compose/disk", {
        "name": disk_name,
        "size": args.size,
        "lba": 4096,
        "partitions": parts,
        **placement(engine),
    })
    vol = disk.get("volume", disk)
    disk_id = vol.get("id") or disk.get("id")
    # A release is immutable: every boot claims a clone of it, and a rebuild
    # is a new version beside it, never a write into it.
    engine.post(f"/volumes/{disk_id}/seal", {"force": True})

    after = engine.get("/slabs")
    free_after = sum(s.get("free_slots", 0) for s in after.get("items", []))
    vol = engine.get(f"/volumes/{disk_id}")
    print(f"\n  {vol.get('name')}  {vol.get('virtual_size_human', args.size)}")
    print(f"  allocated:   {vol.get('allocated_human', '?')}")
    print(f"  slots spent: {free_before - free_after}")
    print(f"  partitions:  {len(parts)}")
    for d in disk.get("disk", {}).get("partitions", []):
        print(f"    {d.get('index', '?'):>2}  {d.get('name', ''):<16} {human(d.get('size_bytes', 0)):>10}  at {d.get('start_bytes', 0)}")

    if args.publish:
        publish(engine, args.version, disk_name, notes, args.build_root, args.boothost,
                args.demote or None, spec)


if __name__ == "__main__":
    main()
