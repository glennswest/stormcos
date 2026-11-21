#!/usr/bin/env python3
"""Tests for add-component.py.

The important one is `test_fixture_matches_stormlb`: the generator's templates
are only worth anything if they produce what a hand-added component already
looks like, and the tree has five of those to check against. Templates that
have drifted from the tree generate edits that build something subtly
different from every other service, which is the failure nobody would look for.

    python3 scripts/test-add-component.py [--build-root <stormcos checkout>]
"""

import os
import re
import shutil
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
GEN = os.path.join(HERE, "add-component.py")

passed = failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print(f"  ok    {name}")
    else:
        failed += 1
        print(f"  FAIL  {name}")
        if detail:
            for line in str(detail).splitlines():
                print(f"          {line}")


def scratch(stormpump):
    d = tempfile.mkdtemp(prefix="addcomp-")
    os.makedirs(os.path.join(d, "deploy"))
    for f in ("build-goldens.sh", "image.toml", "check-image-spec.py"):
        src = os.path.join(stormpump, "deploy", f)
        if os.path.isfile(src):
            shutil.copy(src, os.path.join(d, "deploy", f))
    return d


def run(args, cwd=None):
    return subprocess.run([sys.executable, GEN] + args, cwd=cwd,
                          capture_output=True, text=True)


def structural(text):
    """Lines that are structure, not prose — comments differ per component."""
    out = []
    for line in text.splitlines():
        s = line.strip()
        if not s or s.startswith("#"):
            continue
        out.append(s)
    return out


def test_generates_and_validates(stormpump):
    d = scratch(stormpump)
    r = run(["mything", "--port", free_port(stormpump), "--health", "/healthz",
             "--stormpump", d, "--write"])
    check("generator exits 0", r.returncode == 0, r.stderr)

    bg = open(os.path.join(d, "deploy", "build-goldens.sh")).read()
    it = open(os.path.join(d, "deploy", "image.toml")).read()

    # All thirteen edit sites.
    check("1 source var", 'MYTHING_SRC="${MYTHING_SRC:-$SRC_DEFAULT/mything}"' in bg)
    check("2 components row", "mything|$MYTHING_SRC|mything|no" in bg)
    check("3 built flag", 'MYTHING_BUILT="$HAVE_mything"' in bg)
    check("4 boot.d spec", "spec    mything" in bg)
    check("5 start line", "start   mything" in bg)
    check("6 service_golden", "service_golden mything 32M" in bg)
    # Exact lines: "drop_stale_golden mything" is a prefix of the other two,
    # so a substring count here reads 3 and proves nothing.
    drops = set(re.findall(r"^\s*drop_stale_golden (mything\S*)$", bg, re.M))
    check("6 else branch drops all three",
          drops == {"mything", "mything-data", "mything-logs"}, sorted(drops))
    check("7 blanks loop", re.search(r"^for who in .*\bmything; do$", bg, re.M) is not None)
    check("7b carried under ONLY", re.search(r"^    for _svc in .*\bmything; do$", bg, re.M) is not None)
    check("8 system1 service member",
          '{ name = "mything", role = "service", kind = "raw", file = "build/goldens/mything.img" },' in it)
    check("9 system1 logs member", '{ name = "mything-logs", role = "logs"' in it)
    check("10 data1 data member", '{ name = "mything-data", role = "data"' in it)
    check("11 slab.golden x2",
          'from = "pallet:system1/mything"' in it and 'from = "pallet:system1/mything-logs"' in it)
    check("12 data_slab.golden", 'from = "pallet:data1/mything-data"' in it)
    # #1495 (finding c2e38020c9c3): the mounts are [mounts] list's, not the
    # kernel command line's (#259), and the result is still valid TOML.
    import tomllib
    lst = tomllib.loads(it)["mounts"]["list"]
    check("13 mounts list", all(m in lst for m in ("mything:/p/mything", "mything-data:/d/mything", "mything-logs:/l/mything")), lst[-5:])
    check("13 not on the command line", "mything:/p/mything" not in str(tomllib.loads(it).get("cmdline", "")))

    # The traps, restated as assertions: -data must be in the data halves and
    # nowhere near the system ones.
    sys_pallet = it[it.index('name          = "system1"'):it.index('name          = "kube1"')]
    check("trap: -data is NOT in the system pallet", "mything-data" not in sys_pallet,
          "state in the system pallet is destroyed by the next install")
    # [slab] alone: up to the next top-level table ([data_slab], [mounts]…),
    # which may name -data rightly (#1495: the mounts list does).
    _s = it.index("\n[slab]\n")
    _n = re.search(r"(?m)^\[(?!slab\])[a-z_]+\]$", it[_s + 1:])
    slab = it[_s:_s + 1 + _n.start()] if _n else it[_s:]
    check("trap: -data is NOT in the system slab", "mything-data" not in slab,
          "[[data_slab.golden]], not [[slab.golden]]")

    r = subprocess.run([sys.executable, "-c",
                        "import tomllib,sys;tomllib.load(open(sys.argv[1],'rb'))",
                        os.path.join(d, "deploy", "image.toml")], capture_output=True, text=True)
    check("image.toml still parses", r.returncode == 0, r.stderr)
    r = subprocess.run(["bash", "-n", os.path.join(d, "deploy", "build-goldens.sh")],
                       capture_output=True, text=True)
    check("build-goldens.sh still parses", r.returncode == 0, r.stderr)

    if os.path.isfile(os.path.join(d, "deploy", "check-image-spec.py")):
        r = subprocess.run([sys.executable, "deploy/check-image-spec.py"],
                           cwd=d, capture_output=True, text=True)
        check("check-image-spec accepts the result", r.returncode == 0,
              r.stdout + r.stderr)
    shutil.rmtree(d)


def test_optional(stormpump):
    """Bundled but not started: every site except the start line."""
    d = scratch(stormpump)
    r = run(["mything", "--port", free_port(stormpump), "--health", "/healthz",
             "--optional", "--stormpump", d, "--write"])
    check("optional: generator exits 0", r.returncode == 0, r.stderr)
    bg = open(os.path.join(d, "deploy", "build-goldens.sh")).read()
    it = open(os.path.join(d, "deploy", "image.toml")).read()
    check("optional: no start line", re.search(r"^start\s+mything$", bg, re.M) is None)
    check("optional: the spec is still declared", "spec    mything" in bg)
    check("optional: the stanza says how to enable it", "`start   mything`" in bg)
    check("optional: golden still built", "service_golden mything 32M" in bg)
    check("optional: blanks still cut", re.search(r"^for who in .*\bmything; do$", bg, re.M) is not None)
    check("optional: still in the image", '{ name = "mything", role = "service"' in it
          and 'from = "pallet:data1/mything-data"' in it)
    r = subprocess.run(["bash", "-n", os.path.join(d, "deploy", "build-goldens.sh")],
                       capture_output=True, text=True)
    check("optional: build-goldens.sh still parses", r.returncode == 0, r.stderr)
    if os.path.isfile(os.path.join(d, "deploy", "check-image-spec.py")):
        r = subprocess.run([sys.executable, "deploy/check-image-spec.py"],
                           cwd=d, capture_output=True, text=True)
        check("optional: check-image-spec accepts the result", r.returncode == 0,
              r.stdout + r.stderr)
    shutil.rmtree(d)


def test_fixture_matches_stormlb(stormpump):
    """The generated shape must be the shape already in the tree.

    stormlb is the reference: a plain daemon, complete, hand-added. Generate
    a component with its parameters and every structural line of the boot.d
    stanza should be one stormlb already has, modulo the name.
    """
    d = scratch(stormpump)
    real = open(os.path.join(stormpump, "deploy", "build-goldens.sh")).read()
    r = run(["fixture", "--port", free_port(stormpump), "--stormpump", d, "--write"])
    if r.returncode != 0:
        check("fixture generates", False, r.stderr)
        return
    gen = open(os.path.join(d, "deploy", "build-goldens.sh")).read()

    def stanza(text, name, abbr):
        m = re.search(rf"^spec    {name}$.*?^  argv      /stormd$", text, re.M | re.S)
        if not m:
            return None
        return [l.replace(name, "X").replace(abbr, "A") for l in structural(m.group(0))]

    got = stanza(gen, "fixture", "fix")
    want = stanza(real, "stormlb", "slb")
    check("boot.d stanza matches the one already in the tree", got == want,
          f"generated: {got}\nstormlb:   {want}")

    # The service_golden call shape, likewise.
    def call(text, name):
        m = re.search(rf"^if \[ -n \"\$\{{{name.upper()}_BUILT:-\}}\" \] && \[ -x \"\$STORMD_STATIC\" \]; then$"
                      rf".*?^fi$", text, re.M | re.S)
        return structural(m.group(0)) if m else None

    got = call(gen, "fixture")
    check("service_golden call has the else branch with all three drops",
          got is not None and sum(1 for l in got if l.startswith("drop_stale_golden")) == 3,
          got)
    shutil.rmtree(d)


def free_port(stormpump):
    """A port nothing in the tree uses.

    Written down as 9099 until `vmimages` was added on 9099 and every test
    started failing on "port already in use" — a fixture that names a
    constant the tree is free to claim is a test that breaks for a reason
    that has nothing to do with what it checks.
    """
    used = open(os.path.join(stormpump, "deploy", "build-goldens.sh"), encoding="utf-8").read()
    for port in range(9400, 9500):
        if str(port) not in used:
            return str(port)
    raise SystemExit("no free port in 9400-9499 for the fixture")


def test_guards(stormpump):
    d = scratch(stormpump)
    port = free_port(stormpump)
    r = run(["my-thing", "--port", port, "--stormpump", d])
    check("rejects a hyphenated name", r.returncode != 0 and "MY-THING_BUILT" in r.stderr,
          r.stderr)
    r = run(["stormlb", "--port", port, "--stormpump", d])
    check("rejects a name already in the build", r.returncode != 0, r.stderr)
    r = run(["newthing", "--port", "80", "--stormpump", d])
    check("rejects a port already in use", r.returncode != 0, r.stderr)
    r = run(["newthing", "--port", port, "--stormpump", d])
    check("dry run writes nothing", r.returncode == 0
          and open(os.path.join(d, "deploy", "build-goldens.sh")).read()
              == open(os.path.join(stormpump, "deploy", "build-goldens.sh")).read())
    shutil.rmtree(d)


def main():
    # The build lives in this repo since 2026-09-22 (c254575); `--build-root`
    # (or the old `--stormpump`) points at another checkout.
    stormpump = os.path.dirname(HERE)
    for flag in ("--build-root", "--stormpump"):
        if flag in sys.argv:
            stormpump = sys.argv[sys.argv.index(flag) + 1]
    stormpump = os.path.abspath(stormpump)
    if not os.path.isfile(os.path.join(stormpump, "deploy", "build-goldens.sh")):
        print(f"no deploy/build-goldens.sh under {stormpump}: pass --build-root", file=sys.stderr)
        return 2
    print("generates every edit, and the result still validates:")
    test_generates_and_validates(stormpump)
    print("an optional component is bundled but not started:")
    test_optional(stormpump)
    print("the generated shape is the shape already in the tree:")
    test_fixture_matches_stormlb(stormpump)
    print("the guards:")
    test_guards(stormpump)
    print(f"\n{passed} passed, {failed} failed")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
