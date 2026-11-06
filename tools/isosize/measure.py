#!/usr/bin/env python3
"""Measure what a release ISO weighs and where the bytes are (stormcos#817).

Reads sealed volumes from forge's engine, read-only, nothing else:
  GET /api/v1/volumes/{id}/legs     the mapped extents
  GET /api/v1/volumes/{id}/content  the bytes, by Range

  measure.py export 12.58 12.61 > members.json     (stormcentral's records; needs a token)
  measure.py fetch    members.json  [--work DIR]   sparse copies, checked against the recorded digest
  measure.py chunks   members.json                 chunk, hash and compress every volume
  measure.py files    members.json                 debugfs each ext4 volume: files, ELF sections
  measure.py report   members.json                 the tables, as text and report.json
  measure.py recipe   members.json 12.58 --mode alloc   a stormdist recipe, in --work/raw
  measure.py savings  members.json 12.58           each saving, in raw and zstd bytes; savings.json

Everything is cached under --work (default ./tmp/isosize): a later step or a
rerun reads the cache. No root. stdlib only (Python >= 3.14 for zstd), debugfs
and dumpe2fs from e2fsprogs.
"""
import argparse, collections, compression.zstd as zstd, concurrent.futures as cf
import hashlib, json, mmap, os, pickle, shutil, stat, struct, subprocess, sys, tempfile, urllib.request

FORGE = os.environ.get("FORGE", "http://forge.g16.lo:9090")
SC = os.environ.get("STORMCENTRAL_URL", "http://stormcentral.g8.lo")
MiB = 1 << 20
CHUNK = 4 * MiB  # stormdist format.rs CHUNK_SIZE
FINER = [MiB, 256 << 10, 64 << 10, 4 << 10]  # dedup at device-aligned sizes stormdist could choose
ZERO4K = bytes(4096)


def get(url, headers=None, tries=4):
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers=headers or {}), timeout=300) as r:
                return r.read()
        except OSError:
            if i == tries - 1:
                raise


def export(a):
    token = open(os.environ["STORMCENTRAL_TOKEN_FILE"]).read().strip()
    out = {"releases": {}, "volumes": {}}
    sizes = {v["id"]: v for v in json.loads(get(f"{FORGE}/api/v1/volumes"))["items"]}
    for number in a.numbers:
        for suffix, flavour in (("", "cilium"), ("-flowsdn", "flowsdn")):
            r = json.loads(get(f"{SC}/api/v1/releases/{number}{suffix}", {"Authorization": f"Bearer {token}"}))
            rel = out["releases"].setdefault(number, {})
            members = {}
            for member, v in r["goldens"].items():
                members[member] = v["name"]
                out["volumes"][v["name"]] = {"id": v["id"], "digest": v["digest"], "part": "golden", "member": member, "commit": v.get("commit") or "", "size": sizes[v["id"]]["virtual_size_bytes"], "len": v.get("len") or sizes[v["id"]]["virtual_size_bytes"]}
            boot = {"esp": r["esp"], **{k.split("/")[-1]: b for k, b in r["blobs"].items()}}
            for k, v in boot.items():
                members["boot:" + k] = v["name"]
                out["volumes"][v["name"]] = {"id": v["id"], "digest": v["digest"], "part": "boot", "member": k, "commit": v.get("commit") or "", "size": sizes[v["id"]]["virtual_size_bytes"], "len": v.get("len") or sizes[v["id"]]["virtual_size_bytes"]}
            rel[flavour] = members
    json.dump(out, sys.stdout, indent=1, sort_keys=True)


def load(a):
    m = json.load(open(a.members))
    for d in ("legs", "raw", "chunks", "files"):
        os.makedirs(os.path.join(a.work, d), exist_ok=True)
    return m


def legs(a, name, v):
    path = os.path.join(a.work, "legs", name + ".json")
    if os.path.exists(path):
        return json.load(open(path))
    mapped, start = [], 0
    while True:
        p = json.loads(get(f"{FORGE}/api/v1/volumes/{v['id']}/legs?start={start}&limit=4096"))
        ext = p["extent_bytes"]
        for e in p["extents"]:
            leg = e["legs"][0] if e["legs"] else {}
            mapped.append((e["extent"], bool(e.get("shared")), leg.get("slab"), leg.get("slot")))
        if p.get("next") is None:
            break
        start = p["next"]
    out = {"extent_bytes": ext, "size": v["size"], "mapped": mapped}
    json.dump(out, open(path, "w"))
    return out


def ranges(l):
    """The mapped extents as sorted byte ranges, as stormdist's recipe would name them."""
    out = []
    for e, *_ in sorted(l["mapped"]):
        off = e * l["extent_bytes"]
        if off >= l["size"]:
            continue
        end = min(off + l["extent_bytes"], l["size"])
        if out and out[-1][1] == off:
            out[-1][1] = end
        else:
            out.append([off, end])
    return out


def fetch_one(a, name, v):
    l = legs(a, name, v)
    raw = os.path.join(a.work, "raw", name + ".raw")
    ok = raw + ".ok"
    if os.path.exists(ok):
        return name, open(ok).read()
    with open(raw + ".part", "wb") as f:
        f.truncate(v["size"])
        for off, end in ranges(l):
            while off < end:
                n = min(16 * MiB, end - off)
                b = get(f"{FORGE}/api/v1/volumes/{v['id']}/content", {"Range": f"bytes={off}-{off + n - 1}"})
                if len(b) != n:
                    raise SystemExit(f"{name}: {off}+{n}: read {len(b)}")
                f.seek(off)
                f.write(b)
                off += n
    # The recorded digest covers the recorded length: a blob or ESP's volume is
    # rounded up to whole extents, and the padding is outside it.
    h, left = hashlib.sha256(), v["len"]
    with open(raw + ".part", "rb") as f:
        while left and (b := f.read(min(16 * MiB, left))):
            h.update(b)
            left -= len(b)
    os.rename(raw + ".part", raw)
    verdict = "ok" if h.hexdigest() == v["digest"] else f"MISMATCH {h.hexdigest()} != {v['digest']}"
    open(ok, "w").write(verdict)
    return name, verdict


def fetch(a):
    m = load(a)
    bad = 0
    with cf.ThreadPoolExecutor(a.jobs) as ex:
        for name, verdict in ex.map(lambda kv: fetch_one(a, *kv), m["volumes"].items()):
            print(f"{verdict:10.10} {name}", flush=True)
            bad += verdict != "ok"
    print(f"{len(m['volumes'])} volumes, {bad} not matching their recorded digest")


def zs(b, level=3):
    return len(zstd.compress(b, level))


def cut_allocated(rs):
    """stormdist format.rs: from each range's start, at most 4 MiB at a time."""
    for off, end in rs:
        while off < end:
            n = min(end - off, CHUNK)
            yield off, n
            off += n


def chunks_one(a, name, v):
    path = os.path.join(a.work, "chunks", name + ".pickle")
    if os.path.exists(path):
        return name
    l = json.load(open(os.path.join(a.work, "legs", name + ".json")))
    rs = ranges(l)
    out = {"mapped": sum(e - o for o, e in rs), "whole": [], "alloc": [], "nonzero4k": 0, "finer": {}}
    fd = os.open(os.path.join(a.work, "raw", name + ".raw"), os.O_RDONLY)
    m = mmap.mmap(fd, v["size"], prot=mmap.PROT_READ)
    dig = lambda b: hashlib.blake2b(b, digest_size=16).digest()
    # Today's recipe (stormcentral stormdist.rs): one range, the whole device.
    for off in range(0, v["size"], CHUNK):
        b = m[off:off + CHUNK]
        if b.count(0) == len(b):
            out["whole"].append((off, len(b), b"zero", 0, 0))
        else:
            out["whole"].append((off, len(b), dig(b), zs(b), zs(b, 19) if a.level19 else 0))
    # Once the engine exports its allocation map (stormblock#442).
    for off, n in cut_allocated(rs):
        b = m[off:off + n]
        out["alloc"].append((off, n, dig(b), zs(b), 0))
    for s in FINER:
        rows = []
        for o, e in rs:
            for off in range(o, e, s):
                b = m[off:off + s]
                if b.count(0) == len(b):
                    continue
                rows.append((len(b), dig(b), zs(b) if s >= 64 << 10 else 0))
        out["finer"][s] = rows
    out["nonzero4k"] = sum(r[0] for r in out["finer"][4 << 10])
    pickle.dump(out, open(path + ".part", "wb"))
    os.rename(path + ".part", path)
    m.close()
    os.close(fd)
    return name


def chunks(a):
    m = load(a)
    os.nice(10)
    with cf.ProcessPoolExecutor(a.jobs) as ex:
        fs = [ex.submit(chunks_one, a, n, v) for n, v in m["volumes"].items()]
        for f in cf.as_completed(fs):
            print(f.result(), flush=True)


def elf_removable(b):
    """(bytes strip would remove, of which debug). Non-alloc sections, as `strip -s` drops them."""
    if b[:4] != b"\x7fELF" or b[4] != 2 or b[5] != 1:
        return None
    shoff, = struct.unpack_from("<Q", b, 0x28)
    shentsize, shnum, shstrndx = struct.unpack_from("<HHH", b, 0x3a)
    if not shoff or not shnum or shoff + shnum * shentsize > len(b) or shstrndx >= shnum:
        return (0, 0, [])
    secs = [struct.unpack_from("<IIQQQQIIQQ", b, shoff + i * shentsize) for i in range(shnum)]
    stroff = secs[shstrndx][4]
    rem, dbg, cut = 0, 0, []
    for i, (nm, typ, flags, _addr, off, size, *_rest) in enumerate(secs):
        if flags & 2 or typ == 8 or i == 0 or i == shstrndx:  # SHF_ALLOC, NOBITS, null, the name table
            continue
        name = b[stroff + nm:b.index(b"\0", stroff + nm)].decode("latin1")
        if name.startswith((".note.", ".gnu_debuglink")):
            continue
        rem += size
        cut.append((off, size))
        if name.startswith((".debug", ".zdebug")):
            dbg += size
    return (rem, dbg, cut)


def z_slices(parts):
    """zstd -3 of bytes as stormdist would compress them, 4 MiB at a time."""
    b = b"".join(parts)
    return sum(zs(b[o:o + CHUNK]) for o in range(0, len(b), CHUNK))


def files_one(a, name, v):
    path = os.path.join(a.work, "files", name + ".json")
    if os.path.exists(path):
        return name
    raw = os.path.join(a.work, "raw", name + ".raw")
    out = {"fs": None, "files": [], "links": 0}
    with open(raw, "rb") as f:
        f.seek(1024)
        sb = f.read(512)
    if len(sb) == 512 and sb[56:58] == b"\x53\xef":
        d = subprocess.run(["dumpe2fs", "-h", raw], capture_output=True, text=True).stdout
        kv = dict(x.split(":", 1) for x in d.splitlines() if ":" in x)
        num = lambda k: int(kv.get(k, "0").strip() or 0)
        out["fs"] = {"block": num("Block size"), "blocks": num("Block count"), "free": num("Free blocks"), "inodes": num("Inode count"), "free_inodes": num("Free inodes")}
        tmp = tempfile.mkdtemp(dir=os.path.join(a.work, "files"))
        subprocess.run(["debugfs", "-R", f"rdump / {tmp}", raw], capture_output=True)
        for root, dirs, fns in os.walk(tmp):
            for d_ in dirs:
                try:
                    os.chmod(os.path.join(root, d_), 0o755)
                except OSError:
                    pass
            for fn in fns:
                p = os.path.join(root, fn)
                st = os.lstat(p)
                if stat.S_ISLNK(st.st_mode):
                    out["links"] += 1
                    continue
                if not stat.S_ISREG(st.st_mode):
                    continue
                os.chmod(p, 0o600)
                b = open(p, "rb").read()
                row = {"path": os.path.relpath(p, tmp), "size": len(b), "sha": hashlib.blake2b(b, digest_size=12).hexdigest()}
                try:
                    e = elf_removable(b)
                except (struct.error, ValueError):
                    e = None
                if e is not None:
                    row["elf"] = True
                    row["strip"], row["debug"] = e[0], e[1]
                    if e[0] >= 64 << 10:
                        keep, at = [], 0
                        for off, size in sorted(e[2]):
                            keep.append(b[at:off])
                            at = off + size
                        keep.append(b[at:])
                        row["z_full"], row["z_stripped"] = z_slices([b]), z_slices(keep)
                out["files"].append(row)
        shutil.rmtree(tmp, ignore_errors=True)
    json.dump(out, open(path + ".part", "w"))
    os.rename(path + ".part", path)
    return name


def files(a):
    m = load(a)
    os.nice(10)
    with cf.ProcessPoolExecutor(a.jobs) as ex:
        fs = [ex.submit(files_one, a, n, v) for n, v in m["volumes"].items()]
        for f in cf.as_completed(fs):
            print(f.result(), flush=True)


class Pool:
    """A set of chunks, each counted once."""

    def __init__(self):
        self.c = {}

    def add(self, rows):
        for dig, n, z, z19 in rows:
            self.c.setdefault(dig, (n, z, z19))

    def totals(self, minus=None):
        keys = self.c.keys() - (minus.c.keys() if minus else set())
        return {
            "chunks": len(keys),
            "bytes": sum(self.c[k][0] for k in keys),
            "zstd3": sum(self.c[k][1] for k in keys),
            "zstd19": sum(self.c[k][2] for k in keys),
        }


def report(a):
    m = load(a)
    vols = m["volumes"]
    data = {n: pickle.load(open(os.path.join(a.work, "chunks", n + ".pickle"), "rb")) for n in vols}
    fls = {n: json.load(open(os.path.join(a.work, "files", n + ".json"))) for n in vols}

    def rows(name, mode):
        d = data[name]
        if mode == "whole":
            return [(r[2], r[1], r[3], r[4]) for r in d["whole"] if r[2] != b"zero"] + ([(b"zero", CHUNK, 0, 0)] if any(r[2] == b"zero" for r in d["whole"]) else [])
        if mode == "alloc":
            return [(r[2], r[1], r[3], r[4]) for r in d["alloc"]]
        return [(r[1], r[0], r[2], 0) for r in d["finer"][mode]]

    def pool(names, mode):
        p = Pool()
        for n in names:
            p.add(rows(n, mode))
        return p

    res = {"releases": {}, "diffs": {}, "goldens": {}}
    MODES = ["whole", "alloc", *FINER]
    names_of = lambda number, flavours, boot: sorted({n for f in flavours for k, n in m["releases"][number][f].items() if boot or not k.startswith("boot:")})
    for number, rel in m["releases"].items():
        res["releases"][number] = {}
        for label, fl, boot in [("cilium", ["cilium"], False), ("flowsdn", ["flowsdn"], False), ("both", list(rel), False), ("both+boot", list(rel), True)]:
            names = names_of(number, fl, boot)
            res["releases"][number][label] = {str(mode): pool(names, mode).totals() for mode in MODES}
            res["releases"][number][label]["sum_mapped"] = sum(data[n]["mapped"] for n in names)
            res["releases"][number][label]["sum_virtual"] = sum(vols[n]["size"] for n in names)
            res["releases"][number][label]["members"] = len(names)
    numbers = list(m["releases"])
    for x in numbers:
        for y in numbers:
            if x == y or numbers.index(x) > numbers.index(y):
                continue
            base, target = names_of(x, list(m["releases"][x]), True), names_of(y, list(m["releases"][y]), True)
            res["diffs"][f"{x}->{y}"] = {str(mode): pool(target, mode).totals(pool(base, mode)) for mode in ("whole", "alloc", MiB, 64 << 10, 4 << 10)}
            res["diffs"][f"{x}->{y}"]["changed"] = sorted(set(target) - set(base))
    # One golden's share: its own bytes, and what only it holds (dropping it frees that).
    first = numbers[0]
    names = names_of(first, list(m["releases"][first]), True)
    count = collections.Counter(r[0] for n in names for r in {x[0]: x for x in rows(n, "alloc")}.values())
    for n in names:
        d = data[n]
        own = {r[0]: r for r in rows(n, "alloc")}
        fs = fls[n]["fs"]
        res["goldens"][n] = {
            "member": vols[n]["member"], "part": vols[n]["part"], "virtual": vols[n]["size"], "mapped": d["mapped"],
            "nonzero": d["nonzero4k"], "alloc_chunks": len(own), "alloc_bytes": sum(r[1] for r in own.values()),
            "alloc_zstd3": sum(r[2] for r in own.values()),
            "exclusive": sum(r[1] for k, r in own.items() if count[k] == 1),
            "exclusive_zstd3": sum(r[2] for k, r in own.items() if count[k] == 1),
            "fs_used": (fs["blocks"] - fs["free"]) * fs["block"] if fs else None,
            "file_bytes": sum(f["size"] for f in {x["sha"]: x for x in fls[n]["files"]}.values()),
            "files": len(fls[n]["files"]),
        }
    # Across the first release: the same file in several goldens, and what strip removes.
    bysha = collections.defaultdict(list)
    for n in names:
        for f in fls[n]["files"]:
            bysha[f["sha"]].append((n, f))
    dups = []
    # Across goldens only: debugfs rdump writes a hard link as a copy of its own
    # (coreutils 115 times), so repeats inside one golden prove nothing here.
    for sha, where in bysha.items():
        size = where[0][1]["size"]
        goldens = sorted({n for n, _ in where})
        if len(goldens) > 1 and size >= 64 << 10:
            dups.append({"path": where[0][1]["path"], "size": size, "copies": len(goldens), "extra": size * (len(goldens) - 1), "goldens": goldens})
    dups.sort(key=lambda d: -d["extra"])
    res["dup_files"] = {"extra_bytes_ge64k": sum(d["extra"] for d in dups), "extra_bytes_all": sum(w[0][1]["size"] * (len({n for n, _ in w}) - 1) for w in bysha.values()), "top": dups[:40]}
    strip = []
    for n in names:
        for f in fls[n]["files"]:
            if f.get("strip"):
                strip.append({"golden": n, "path": f["path"], "size": f["size"], "strip": f["strip"], "debug": f["debug"], "z_full": f.get("z_full"), "z_stripped": f.get("z_stripped")})
    strip.sort(key=lambda s: -s["strip"])
    res["strip"] = {"bytes": sum(s["strip"] for s in strip), "debug": sum(s["debug"] for s in strip),
                    "z_saved": sum((s["z_full"] or 0) - (s["z_stripped"] or 0) for s in strip), "top": strip[:40]}
    # Largest paths per golden, by top two directory levels: what is in each.
    res["contents"] = {}
    for n in names:
        tree = collections.Counter()
        for f in fls[n]["files"]:
            parts = f["path"].split("/")
            tree["/".join(parts[:3]) if len(parts) > 3 else "/".join(parts[:-1]) or "/"] += f["size"]
        res["contents"][n] = {"dirs": tree.most_common(12), "largest": sorted(((f["size"], f["path"]) for f in fls[n]["files"]), reverse=True)[:12]}
    json.dump(res, open(os.path.join(a.work, "report.json"), "w"), indent=1, default=str)
    print_report(res)


def h(n):
    return f"{n / MiB:10.1f}"


def print_report(res):
    for number, rel in res["releases"].items():
        print(f"\n== {number}: MiB, each chunk once (zstd level 3 per chunk)")
        for label, r in rel.items():
            print(f"{label:10} members {r['members']:3}  virtual {h(r['sum_virtual'])}  mapped {h(r['sum_mapped'])}")
            for mode, t in r.items():
                if isinstance(t, dict):
                    print(f"   {mode:>9}  chunks {t['chunks']:8}  raw {h(t['bytes'])}  zstd3 {h(t['zstd3'])}" + (f"  zstd19 {h(t['zstd19'])}" if t["zstd19"] else ""))
    print("\n== diffs (MiB, chunks of the target not in the base, both flavours + boot)")
    for k, d in res["diffs"].items():
        print(k, "changed volumes:", len(d["changed"]))
        for mode, t in d.items():
            if isinstance(t, dict):
                print(f"   {mode:>9}  chunks {t['chunks']:8}  raw {h(t['bytes'])}  zstd3 {h(t['zstd3'])}")
    print("\n== goldens of the first release, by allocated bytes (MiB)")
    print(f"{'golden':52} {'virtual':>10} {'mapped':>10} {'nonzero':>10} {'fs used':>10} {'files':>10} {'only it':>10} {'zstd3':>10}")
    for n, g in sorted(res["goldens"].items(), key=lambda kv: -kv[1]["mapped"]):
        print(f"{n[:52]:52} {h(g['virtual'])} {h(g['mapped'])} {h(g['nonzero'])} {h(g['fs_used'] or 0)} {h(g['file_bytes'])} {h(g['exclusive'])} {h(g['alloc_zstd3'])}")
    print(f"\n== same file in several goldens: {res['dup_files']['extra_bytes_all'] / MiB:.1f} MiB of extra copies")
    for d in res["dup_files"]["top"][:20]:
        print(f"{h(d['extra'])} {d['copies']:3}x {h(d['size'])} {d['path']}")
    s = res["strip"]
    print(f"\n== strip: {s['bytes'] / MiB:.1f} MiB removable ({s['debug'] / MiB:.1f} debug), zstd3 saving {s['z_saved'] / MiB:.1f} MiB on files with >=64 KiB removable")
    for t in s["top"][:25]:
        print(f"{h(t['strip'])} of {h(t['size'])} {t['golden'][:36]:36} {t['path']}")


# What each named part of a golden holds, by path prefix: measured on the files.
PATHS = {
    "fedora": {
        "usr/local/bin (stormblock, sbregistry, stormdrive, sc, ...)": ["usr/local/bin/"],
        "locale": ["usr/share/locale/"],
        "python": ["usr/lib64/python3.14/", "usr/lib64/libpython3.14"],
        "mstflint data and tools": ["usr/share/mstflint/", "usr/lib64/mstflint/", "usr/bin/mst"],
        "hwdata": ["usr/share/hwdata/"],
        "doc, man, info, licenses": ["usr/share/doc/", "usr/share/man/", "usr/share/info/", "usr/share/licenses/"],
        "rpmdb and dnf": ["usr/lib/sysimage/", "usr/lib64/libdnf5", "usr/bin/dnf5", "usr/lib64/librpm"],
    },
    "modules": {
        "vmlinuz (the boot blob, byte for byte)": ["/vmlinuz"],
        "System.map": ["/System.map"],
        "kheaders.ko": ["/kheaders.ko"],
        "firmware": ["lib/firmware/"],
        "module .ko.xz": [".ko.xz"],
    },
    "cilium": {
        "clang, llc": ["usr/local/bin/clang", "usr/local/bin/llc"],
        "cilium-dbg": ["usr/bin/cilium-dbg"],
        "hubble CLI": ["usr/bin/hubble"],
        "gops": ["usr/bin/gops"],
        "cilium-agent": ["usr/bin/cilium-agent"],
        "cilium-envoy": ["usr/bin/cilium-envoy"],
    },
    "flowsdn": {"libcrypto, libssl (three real copies)": ["/libcrypto", "/libssl"]},
}


def group_of(path, groups):
    for label, keys in groups.items():
        for k in keys:
            if path.startswith(k) or (k[0] in "/." and k in path):
                return label
    return None


def savings(a):
    m = load(a)
    rel = m["releases"][a.number]
    vols = m["volumes"]
    names = sorted({n for f in rel.values() for n in f.values()})
    data = {n: pickle.load(open(os.path.join(a.work, "chunks", n + ".pickle"), "rb")) for n in names}
    fls = {n: json.load(open(os.path.join(a.work, "files", n + ".json"))) for n in names}

    def pool(ns, mode):
        c = {}
        for n in ns:
            for r in data[n][mode]:
                c.setdefault(r[2], (r[1], r[3], r[4]))
        return {"raw": sum(v[0] for v in c.values()), "zstd3": sum(v[1] for v in c.values()), "zstd19": sum(v[2] for v in c.values()), "chunks": len(c)}

    def without(drop):
        out = {}
        for mode in ("whole", "alloc"):
            full, rest = pool(names, mode), pool([n for n in names if n not in drop], mode)
            out[mode] = {k: full[k] - rest[k] for k in full}
        return out

    out = {"baseline": {mode: pool(names, mode) for mode in ("whole", "alloc")}, "drop": {}, "paths": {}, "shared_files": {}}
    blanks = [n for n in names if fls[n]["fs"] and not fls[n]["files"]]
    out["blanks"] = blanks
    out["drop"]["every blank"] = {"members": len(blanks), **without(blanks)}
    pvc = [n for n in blanks if "pvc-ext4j" in n]
    out["drop"]["pvc-ext4j blanks"] = {"members": len(pvc), **without(pvc)}
    only = {f: set(x.values()) for f, x in rel.items()}
    out["drop"]["what only cilium carries"] = {"members": len(only["cilium"] - only["flowsdn"]), **without(only["cilium"] - only["flowsdn"])}
    out["drop"]["what only flowsdn carries"] = {"members": len(only["flowsdn"] - only["cilium"]), **without(only["flowsdn"] - only["cilium"])}
    for n in names:
        if data[n]["mapped"] >= 40 * MiB and n not in blanks:
            out["drop"][n] = {"members": 1, **without([n])}
    # Named parts: rdump the golden again and compress the parts as chunks would.
    want = {k: next((n for n in names if vols[n]["member"] == k), None) for k in PATHS}
    for member, groups in PATHS.items():
        n = want[member]
        raw = os.path.join(a.work, "raw", n + ".raw")
        tmp = tempfile.mkdtemp(dir=os.path.join(a.work, "files"))
        subprocess.run(["debugfs", "-R", f"rdump / {tmp}", raw], capture_output=True)
        parts = collections.defaultdict(list)
        seen = set()
        for root, dirs, fns in os.walk(tmp):
            for d_ in dirs:
                try:
                    os.chmod(os.path.join(root, d_), 0o755)
                except OSError:
                    pass
            for fn in sorted(fns):
                p = os.path.join(root, fn)
                st = os.lstat(p)
                if not stat.S_ISREG(st.st_mode):
                    continue
                os.chmod(p, 0o600)
                b = open(p, "rb").read()
                sha = hashlib.blake2b(b, digest_size=12).digest()
                if sha in seen:  # rdump's hard links
                    continue
                seen.add(sha)
                parts[group_of(os.path.relpath(p, tmp), groups) or "(rest)"].append(b)
        shutil.rmtree(tmp, ignore_errors=True)
        out["paths"][member] = {k: {"files": len(v), "raw": sum(map(len, v)), "zstd3": z_slices(v)} for k, v in parts.items()}
    # The same file in several goldens, compressed once.
    bysha = collections.defaultdict(list)
    for n in names:
        for f in fls[n]["files"]:
            bysha[f["sha"]].append((n, f))
    for label, want_path in (("stormd", "stormd"),):
        rows = [w for w in bysha.values() if w[0][1]["path"] == want_path and len({n for n, _ in w}) > 1]
        rows.sort(key=lambda w: -len(w))
        out["shared_files"][label] = [{"copies": len({n for n, _ in w}), "size": w[0][1]["size"], "goldens": sorted({n for n, _ in w})} for w in rows]
        versions = [f for w in bysha.values() for _, f in w[:1] if f["path"] == want_path]
        out["shared_files"][label + "_versions"] = len(versions)
    json.dump(out, open(os.path.join(a.work, "savings.json"), "w"), indent=1, default=str)
    pr = lambda t: f"{t['raw'] / MiB:9.1f} {t['zstd3'] / MiB:9.1f}"
    print("baseline (MiB raw, zstd3)", {k: pr(v) for k, v in out["baseline"].items()})
    print("\ndropped from the pool: alloc raw, zstd3 | whole raw, zstd3")
    for k, v in sorted(out["drop"].items(), key=lambda kv: -kv[1]["alloc"]["raw"]):
        print(f"{k[:50]:50} {v['members']:3} {pr(v['alloc'])} | {pr(v['whole'])}")
    for member, g in out["paths"].items():
        print("\n", member)
        for k, v in sorted(g.items(), key=lambda kv: -kv[1]["raw"]):
            print(f"{k[:58]:58} {v['files']:6} {pr(v)}")
    print("\nstormd copies", [(r["copies"], r["size"]) for r in out["shared_files"]["stormd"]], "versions", out["shared_files"]["stormd_versions"])


def recipe(a):
    """The recipe stormcentral's stormdist.rs writes (--mode whole), or what it
    will write once stormblock#442 exports allocation maps (--mode alloc)."""
    m = load(a)
    rel = m["releases"][a.number]
    lines = [f'version = "{a.number}"', 'kind = "full"', ""]
    names = set()
    for flavour, members in sorted(rel.items()):
        goldens = sorted(n for k, n in members.items() if not k.startswith("boot:"))
        names |= set(goldens)
        lines += ["[[flavour]]", f'name = "{flavour}"', f"members = {json.dumps(goldens)}", ""]
    for n in sorted(names):
        v = m["volumes"][n]
        rs = ranges(legs(a, n, v)) if a.mode == "alloc" else [[0, v["size"]]]
        rows = ", ".join(f"{{ offset = {o}, length = {e - o} }}" for o, e in rs)
        lines += ["[[volumes]]", f'name = "{n}"', f'component = "{v["member"]}"', f'commit = "{v["commit"] or "unrecorded"}"',
                  f'image = "{n}.raw"', f"size = {v['size']}", f'device_sha256 = "{v["digest"]}"', f"ranges = [{rows}]", ""]
    path = os.path.join(a.work, "raw", f"{a.number}-{a.mode}.toml")
    open(path, "w").write("\n".join(lines))
    print(path)


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("export")
    e.add_argument("numbers", nargs="+")
    for name in ("fetch", "chunks", "files", "report", "savings"):
        s = sub.add_parser(name)
        s.add_argument("members")
        if name == "savings":
            s.add_argument("number")
        s.add_argument("--work", default="tmp/isosize")
        s.add_argument("--jobs", type=int, default=2 if name == "fetch" else 4)
        s.add_argument("--no-level19", dest="level19", action="store_false")
    r = sub.add_parser("recipe")
    r.add_argument("members")
    r.add_argument("number")
    r.add_argument("--mode", choices=["whole", "alloc"], default="alloc")
    r.add_argument("--work", default="tmp/isosize")
    a = p.parse_args()
    a.work = getattr(a, "work", "")
    {"export": export, "fetch": fetch, "chunks": chunks, "files": files, "report": report, "recipe": recipe, "savings": savings}[a.cmd](a)


if __name__ == "__main__":
    main()
