#!/usr/bin/env python3
"""Every `start` in stormpump's boot.d names what the image carries (#77).

    check-boot-starts.py <boot.d dir> <image spec .toml>

A boot.d unit starts a spec; the spec's root and mounts are `volume`s; a
volume at /pallets/<x>, /data/<x>, /logs/<x> or /state is a golden clone the
initramfs mounts only when the image's [mounts] list (written into stormpump
as /etc/stormblock/mounts, #259) names that path.
A start line whose volumes the image does not mount boots a node that tries to
run a container on a directory that is not there.

Other host paths (/run, /dev, /sys, /pallets itself, /var/log/pods ...) are
the host's own and are not checked. Exit 1 on any start line that names an
unmounted golden, listing each.
"""
import pathlib, re, sys, tomllib

bootd, spec_path = pathlib.Path(sys.argv[1]), sys.argv[2]
spec = tomllib.load(open(spec_path, "rb"))

LINKS = {"/p/": "/pallets/", "/d/": "/data/", "/l/": "/logs/"}

# The mount targets the initramfs gets: image.toml's [mounts] list (#259), or,
# for a spec from before it, the command line's rd.stormblock.mount=.
entries = list(spec.get("mounts", {}).get("list", []))
for p in spec.get("pallet", []):
    for m in p.get("members", []):
        for tok in m.get("text", "").split():
            if tok.startswith("rd.stormblock.mount="):
                entries += tok.split("=", 1)[1].split(",")
mounted = set()
for e in entries:
    _, _, path = e.lstrip("?").partition(":")
    # Short in the list, long in the manifests: the stormpump root links
    # pallets, data and logs to p, d and l (#236).
    for short, long in LINKS.items():
        if path.startswith(short):
            path = long + path[len(short):]
        elif path == short.rstrip("/"):
            path = long.rstrip("/")
    mounted.add(path)

volumes, specs, starts = {}, {}, []
cur = None
for f in sorted(bootd.iterdir()):
    for line in f.read_text().splitlines():
        w = line.split()
        if not w or w[0].startswith("#"):
            continue
        if line.startswith("volume"):
            volumes[w[1]] = w[2]
        elif line.startswith("spec"):
            cur = specs.setdefault(w[1], [])
        elif line.startswith("start"):
            starts.append((f.name, w[1]))
            cur = None
        elif line.startswith("  ") and cur is not None and w[0] in ("root", "mount"):
            cur.append(w[1])
        elif not line.startswith(" "):
            cur = None

GOLDEN = re.compile(r"^/(pallets|data|logs)/[^/]+$|^/state$")
bad = 0
for unit, name in starts:
    if name not in specs:
        print(f"FAIL {unit}: start {name}: no spec {name}")
        bad += 1
        continue
    missing = []
    for v in specs[name]:
        path = volumes.get(v)
        if path is None:
            missing.append(f"{v} (no volume line)")
        # /logs/<svc> is a directory of node-logs, mounted whole at /l (#647).
        elif GOLDEN.match(path) and path not in mounted and not (path.startswith("/logs/") and "/logs" in mounted):
            missing.append(f"{v} -> {path}")
    if missing:
        print(f"FAIL {unit}: start {name}: not in the image: {', '.join(missing)}")
        bad += 1
    else:
        print(f"ok   {unit}: start {name}")
print(f"== {len(starts)} start line(s), {bad} naming what {pathlib.Path(spec_path).name} does not carry")
sys.exit(1 if bad else 0)
