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

And (#1662) the mounts: stormpump binds a spec's `mount` lines only into a
container, so a task (the default domain) with one is refused, since its path
would be an empty directory in its root. A script an interpreter runs
(`/bin/bash /mnt/x`, `busybox sh /mnt/x`) must be there too: under a mount, in
the golden that the mount's volume is; otherwise in the root's. 14.08 shipped
`/bin/bash /mnt/flavour-cleanup` as a task: an empty /mnt on every node.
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
        spec = {"name": w[1], "root": None, "argv": None, "args": [], "domain": "task", "mounts": []}
        specs.append(spec)
    elif w[0] in ("start",):
        spec = None
    elif spec is not None and w[0] == "root":
        spec["root"] = w[1]
    elif spec is not None and w[0] == "argv":
        spec["argv"], spec["args"] = w[1], w[2:]
    elif spec is not None and w[0] == "domain":
        spec["domain"] = w[1]
    elif spec is not None and w[0] == "mount" and len(w) >= 3:
        spec["mounts"].append((w[1], w[2], "optional" in w[3:]))

fails, checked, skipped = 0, 0, set()

def golden_of(path):
    """The staged golden a path on the PID 1 root is in, and the path inside it."""
    a = path.split("/")
    if path.startswith("/pallets/") and len(a) > 3:
        return a[2], "/" + "/".join(a[3:])
    return "stormpump", path

def staged(g):
    if not os.path.isdir(f"{out}/{g}") and g == "fedora" and os.path.isdir(f"{out}/fedora-base"):
        g = "fedora-base"
    return g if os.path.isdir(f"{out}/{g}") else None

for s in specs:
    if s["domain"] == "task" and s["mounts"]:
        fails += 1
        print(f"   [FAIL] {s['name']}: a task with mount lines ({', '.join(m[1] for m in s['mounts'])}): "
              f"stormpump binds none of them into a task; make it a container (#1662)")
    # The script an interpreter runs, through the spec's mounts (#1662).
    prog = os.path.basename(s["argv"] or "")
    script = None
    if prog in ("bash", "sh") and s["args"] and s["args"][0].startswith("/"):
        script = s["args"][0]
    elif prog == "busybox" and s["args"][:1] == ["sh"] and len(s["args"]) > 1 and s["args"][1].startswith("/"):
        script = s["args"][1]
    if script:
        hit = max((m for m in s["mounts"] if script == m[1] or script.startswith(m[1].rstrip("/") + "/")),
                  key=lambda m: len(m[1]), default=None)
        if hit:
            src = vols.get(hit[0])
            g, inside = golden_of(src.rstrip("/") + script[len(hit[1].rstrip("/")):]) if src else (None, None)
            if src is None:
                fails += 1
                print(f"   [FAIL] {s['name']}: mount {hit[0]} names no volume (#1662)")
            elif staged(g):
                checked += 1
                r = resolve(f"{out}/{staged(g)}", inside)
                if r is None or not os.path.isfile(r):
                    fails += 1
                    print(f"   [FAIL] {s['name']}: {script} (volume {hit[0]} = {src}) is not in golden {g} (#1662)")
            elif not hit[2]:
                skipped.add(g)
        elif s["root"] is not None:
            p = vols.get(s["root"], "")
            g = staged(p.rsplit("/", 1)[-1]) if p.startswith("/pallets/") else None
            if g:
                checked += 1
                if resolve(f"{out}/{g}", script) is None:
                    fails += 1
                    print(f"   [FAIL] {s['name']}: {script} is in no mount and not in its root's golden {g} (#1662)")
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
