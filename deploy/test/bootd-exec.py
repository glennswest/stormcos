#!/usr/bin/env python3
"""Every boot.d unit's program is in the image it runs in (#554).

    bootd-exec.py <out-dir>      # stage-build's $OUT: <out>/<golden>/... per staged golden

12.18 shipped a `tlshd` unit exec'ing /usr/sbin/tlshd while the fedora golden
had it elsewhere: PID 1 refused the start with ENOENT on every node, and the
install never reached all-workloads-ready. This reads stormpump's boot.d, and
for each spec finds its root's golden (`root <vol>` -> `volume <vol>
/pallets/<golden>`; a host task runs on the stormpump root itself) and checks
argv[0] resolves inside that golden, following its symlinks the way the
kernel would inside the root. A golden this run did not stage is skipped and
named. fedora is a clone of fedora-base, so fedora-base stands in for it.
"""
import glob, os, sys

out = sys.argv[1]
units = "".join(open(f).read() for f in sorted(glob.glob(f"{out}/stormpump/etc/stormpump/boot.d/*")))

def resolve(root, path, depth=0):
    """path inside root, following symlinks inside root; None if absent."""
    if depth > 40:
        return None
    parts = [p for p in path.split("/") if p]
    cur = ""
    for i, p in enumerate(parts):
        nxt = f"{cur}/{p}"
        full = root + nxt
        if os.path.islink(full):
            t = os.readlink(full)
            rest = "/".join(parts[i + 1:])
            base = t if t.startswith("/") else os.path.normpath(f"{cur}/{t}")
            return resolve(root, f"{base}/{rest}" if rest else base, depth + 1)
        if not os.path.lexists(full):
            return None
        cur = nxt
    return root + cur

vols, specs, spec = {}, [], None
for line in units.splitlines():
    w = line.split("#", 1)[0].split()
    if not w:
        continue
    if w[0] == "volume" and len(w) >= 3:
        vols[w[1]] = w[2]
    elif w[0] == "spec":
        spec = {"name": w[1], "root": None, "argv": None}
        specs.append(spec)
    elif w[0] in ("start",):
        spec = None
    elif spec is not None and w[0] == "root":
        spec["root"] = w[1]
    elif spec is not None and w[0] == "argv":
        spec["argv"] = w[1]

fails, checked, skipped = 0, 0, set()
for s in specs:
    if not s["argv"]:
        continue
    if s["root"] is None:
        # A host task: on the stormpump root, except a program under
        # /pallets/<golden>/, which is that golden mounted there.
        a = s["argv"].split("/")
        if s["argv"].startswith("/pallets/") and len(a) > 3:
            golden, s = a[2], dict(s, argv="/" + "/".join(a[3:]))
        else:
            golden = "stormpump"
    else:
        p = vols.get(s["root"], "")
        golden = p.rsplit("/", 1)[-1] if p.startswith("/pallets/") else None
        if golden is None:
            skipped.add(f"{s['name']} (root {p})")
            continue
    g = golden
    if not os.path.isdir(f"{out}/{g}") and g == "fedora" and os.path.isdir(f"{out}/fedora-base"):
        g = "fedora-base"
    if not os.path.isdir(f"{out}/{g}"):
        skipped.add(golden)
        continue
    checked += 1
    r = resolve(f"{out}/{g}", s["argv"])
    if r is None or not os.path.isfile(r) or not os.access(r, os.X_OK):
        fails += 1
        print(f"   [FAIL] {s['name']}: {s['argv']} is not an executable in golden {g} (#554)")
print(f"   boot.d exec paths: {checked} checked in their images" + (f"; not staged here: {', '.join(sorted(skipped))}" if skipped else ""))
sys.exit(1 if fails else 0)
