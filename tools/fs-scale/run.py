#!/usr/bin/env python3
"""The #91 measurement: ext4 (ours and e2fsprogs) and XFS, format and check,
from 1 TiB to 1 PiB. Run on the build box:

    sc-build 'tools/fs-scale/run.py'

- mkfs.ext4.rs (the formatter stormcos ships) on a sparse in-memory device,
  every size: `fs-scale <size>` in its own process.
- mke2fs/e2fsck and mkfs.xfs/xfs_repair on sparse files, up to 16 TiB: the
  build box's scratch filesystem is ext4, whose files stop at 16 TiB.

SKIP_OURS=1 runs only the comparison. Each run is capped at MEM_CAP_GIB of address space: the box is shared, and a
checker that needs more than that at a size is itself the finding.
"""
import json, os, resource, subprocess, sys, time

HERE = os.path.dirname(os.path.abspath(__file__))
MEM_CAP_GIB = int(os.environ.get("MEM_CAP_GIB", "32"))
SIZES = os.environ.get("SIZES", "1T 16T 64T 256T 1P").split()
TIMEOUT = int(os.environ.get("RUN_TIMEOUT", "1800"))

def cap():
    b = MEM_CAP_GIB << 30
    resource.setrlimit(resource.RLIMIT_AS, (b, b))

def measure(cmd):
    """Run cmd in a child that measures it: seconds, peak RSS KiB, exit, output tail."""
    code = r'''
import resource, subprocess, sys, time, json
t = time.time()
try:
    p = subprocess.run(sys.argv[1:], capture_output=True, text=True, timeout=%d)
    rc, out = p.returncode, (p.stdout + p.stderr)
except subprocess.TimeoutExpired:
    rc, out = "timeout", ""
s = time.time() - t
rss = resource.getrusage(resource.RUSAGE_CHILDREN).ru_maxrss
print(json.dumps({"s": round(s, 2), "rss_kib": rss, "rc": rc, "tail": out.strip()[-300:]}))
''' % TIMEOUT
    p = subprocess.run([sys.executable, "-c", code, *cmd], capture_output=True, text=True, preexec_fn=cap)
    try:
        return json.loads(p.stdout.strip().splitlines()[-1])
    except Exception:
        return {"s": None, "rss_kib": None, "rc": "harness", "tail": (p.stdout + p.stderr)[-300:]}

def gib(kib):
    return "-" if kib in (None, 0) else f"{kib / 1048576:.2f}"

def main():
    subprocess.run(["cargo", "build", "--release", "--quiet"], cwd=HERE, check=True)
    tdir = os.environ.get("CARGO_TARGET_DIR", os.path.join(HERE, "target"))
    bench = os.path.join(tdir, "release", "fs-scale")
    rows = []

    print("== mkfs.ext4.rs v4.1.0 (after #9, #10), sparse in-memory device, 4 KiB blocks, lazy itable init")
    for variant, extra in (("default", []), ("inode-ratio 1 MiB", ["--inode-ratio", "1048576"])):
        for size in ([] if os.environ.get("SKIP_OURS") else SIZES):
            p = subprocess.run([bench, size, *extra], capture_output=True, text=True, preexec_fn=cap, timeout=TIMEOUT * 2)
            line = (p.stdout.strip().splitlines() or [""])[-1]
            try:
                r = json.loads(line)
                if r.get("stage") == "mkfs":
                    raise ValueError("only the format finished")
            except Exception:
                r = {"size": size, "crash": p.stderr.strip()[-300:], "rc": p.returncode}
            if "crash" in r:
                # The format finished if it printed its line; the checker is what died.
                for l in p.stdout.splitlines():
                    if '"stage":"mkfs"' in l:
                        r.update({k: v for k, v in json.loads(l).items() if k != "stage"})
            r["variant"] = variant
            rows.append(("ours", r))
            print(json.dumps(r), flush=True)

    print("== e2fsprogs and xfsprogs, sparse files (<= 16 TiB)")
    img = os.path.join(os.getcwd(), "fs-scale.img")
    for size in [s for s in SIZES if s.endswith("T") and int(s[:-1]) <= 16]:
        for fs, mk, ck in (
            ("ext4 (mke2fs)", ["mke2fs", "-F", "-q", "-t", "ext4", "-b", "4096",
                               "-E", "lazy_itable_init=1,lazy_journal_init=1,nodiscard", img],
                              ["e2fsck", "-fn", img]),
            ("xfs", ["mkfs.xfs", "-f", "-q", "-K", img], ["xfs_repair", "-n", img]),
        ):
            if os.path.exists(img):
                os.unlink(img)
            # ext4's largest file is 16 TiB less one block: 16T itself is refused.
            nbytes = int(size[:-1]) << 40
            if nbytes >= 16 << 40:
                nbytes -= 1 << 20
            subprocess.run(["truncate", "-s", str(nbytes), img], check=True)
            m = measure(mk)
            used = os.stat(img).st_blocks * 512
            c = measure(ck)
            r = {"size": size, "fs": fs, "mkfs": m, "metadata_written": used, "check": c}
            rows.append(("tools", r))
            print(json.dumps(r), flush=True)
            os.unlink(img)

    print("\n| fs | variant | size | mkfs s | mkfs RSS GiB | written GiB | check s | check RSS GiB | result |")
    print("|---|---|---|---|---|---|---|---|---|")
    for kind, r in rows:
        if kind == "ours":
            if "crash" in r or "mkfs_error" in r:
                why = r.get("mkfs_error") or f"rc {r.get('rc')}: {r.get('crash')}"
                if "mkfs_rss_kib" in r:
                    why = f"format done ({r['inodes']} inodes, {r['groups']} groups); **fsck fails**: {why}"
                    print(f"| ext4 (mkfs.ext4.rs) | {r['variant']} | {r['size']} | {r['mkfs_s']} | {gib(r['mkfs_rss_kib'])} | "
                          f"{r['metadata_written'] / 2**30:.2f} | - | - | {why[:160]} |")
                else:
                    print(f"| ext4 (mkfs.ext4.rs) | {r['variant']} | {r['size']} | {r.get('mkfs_s','-')} | - | - | - | - | **fails**: {why[:120]} |")
                continue
            res = "clean" if r["fsck_clean"] else f"**not clean** {r['fsck_error'][:100]}"
            print(f"| ext4 (mkfs.ext4.rs) | {r['variant']} | {r['size']} | {r['mkfs_s']} | {gib(r['mkfs_rss_kib'])} | "
                  f"{r['metadata_written'] / 2**30:.2f} | {r['fsck_s']} | {gib(r['peak_rss_kib'])} | {res}, {r['inodes']} inodes, {r['groups']} groups |")
        else:
            m, c = r["mkfs"], r["check"]
            res = f"mkfs rc {m['rc']}, check rc {c['rc']}" + ("" if m["rc"] == 0 and c["rc"] == 0 else f": {(m['tail'] or c['tail'])[:100]}")
            print(f"| {r['fs']} | tools | {r['size']} | {m['s']} | {gib(m['rss_kib'])} | {r['metadata_written'] / 2**30:.2f} | "
                  f"{c['s']} | {gib(c['rss_kib'])} | {res} |")

if __name__ == "__main__":
    main()
