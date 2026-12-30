#!/usr/bin/env python3
"""Generate the edits that put a component into the node image.

Adding a Rust daemon under `stormd` is fourteen edits across two files in this
repo (deploy/build-goldens.sh, deploy/image.toml), three of them traps (stormcos#43). This
writes them.

    scripts/add-component.py mything --port 9099 --health /healthz

**Dry run is the default**, and printing the diff is as much the point as
making it: fourteen edits scattered over 4,300 lines of shell and 600 of TOML is
hard to hold in your head, and the diff is the only view that shows all of
them at once. `--write` applies them; nothing is ever committed.

What it will not let you do, because each is invisible until a node boots:

  * a name that does not uppercase into a shell variable — `my-thing` becomes
    `MY-THING_BUILT`, the blanks loop's guard never matches, and the `-data`
    and `-logs` filesystems are silently never cut
  * `-data` in the system pallet or the system slab, which is how the next
    install destroys the service's state
  * a name or port already taken

See `docs/ADDING-A-COMPONENT.md` for what each edit means.
"""

import argparse
import difflib
import importlib.util
import os
import re
import subprocess
import sys

# --------------------------------------------------------------- templates
#
# Structure only. The prose beside a real component is written by whoever
# added it and is worth more than anything generated here would be, so these
# say what the block is and leave the reasons to a human.

BOOTD_STANZA = '''if [ -n "${{{UPPER}_BUILT:-}}" ]; then
cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'

# {name} — TODO: say what this is and why a node runs it.
volume  {abbr}      /pallets/{name}
volume  {abbr}data  /data/{name}
volume  {abbr}logs  /logs/{name}
{optional_note}spec    {name}
  domain    container
  root      {abbr}
  mount     sphealth /run/stormpump/health.d
  profile   host
  share     uts
  mount     {abbr}data /var/lib/{name}
  mount     {abbr}logs /var/log/stormd
  mount     stormcertdata /data/stormcert ro
  mount     sbrun /run/stormblock ro
  logs      combined
  argv      /stormd
UNIT
fi

'''

START_LINE = '''    [ -n "${{{UPPER}_BUILT:-}}" ] && cat >> "$MNT/etc/stormpump/boot.d/40-services" << 'UNIT'
start   {name}
UNIT
'''

SERVICE_GOLDEN = '''if [ -n "${{{UPPER}_BUILT:-}}" ] && [ -x "$STORMD_STATIC" ]; then
    # TODO: say what this serves, and why {health} is the right probe.
    service_golden {name} {size} "${UPPER}_SRC" {port} \\
'# {name} under stormd, in a golden.
[server]
listen = "0.0.0.0:{port}"' {health}
else
    echo "== {name} — SKIPPED: no source at ${UPPER}_SRC =="
    drop_stale_golden {name}
    drop_stale_golden {name}-data
    drop_stale_golden {name}-logs
fi

'''


def die(msg):
    print(f"add-component: {msg}", file=sys.stderr)
    sys.exit(1)


def shell_var(name):
    """The guard the blanks loop derives, and whether it is even a variable.

    build-goldens.sh computes it as `tr '[:lower:]' '[:upper:]'` on the
    component name. A hyphen survives that and produces something that is not
    an identifier, so `${!var}` never expands, the loop's guard never matches
    and the -data/-logs blanks are never cut. check-image-spec.py cannot see
    it: the spec is correct, the golden is simply never made.
    """
    return name.upper()


def valid_name(name):
    return re.fullmatch(r"[a-z][a-z0-9]*", name) is not None


def abbrev(name, taken):
    """A short volume alias, as the boot.d stanzas use (slb, scon, myt)."""
    for n in (3, 4, 5, 6):
        cand = name[:n]
        if cand not in taken:
            return cand
    return name


def replace_once(text, anchor, new, what):
    n = text.count(anchor)
    if n != 1:
        die(f"{what}: anchor found {n} times, expected once.\n"
            f"         The build script has moved; fix the anchor rather than\n"
            f"         guessing, because a wrong insertion point is a golden\n"
            f"         that is never built and nothing reports it.\n"
            f"         anchor: {anchor[:70]!r}")
    return text.replace(anchor, new, 1)


def insert_before_closing_bracket(text, members_start, what):
    """Insert before the `]` that closes a `members = [` list."""
    i = text.index(members_start)
    j = text.index("\nmembers = [", i)
    k = text.index("\n]", j)
    return i, k


# ------------------------------------------------------- build-goldens.sh

def edit_build_goldens(src_text, c):
    t = src_text
    U, name = c["upper"], c["name"]

    # 1 — where the source is.
    last_src = None
    for m in re.finditer(r'^[A-Z0-9_]+_SRC="\$\{[A-Z0-9_]+_SRC:-[^}]*\}"$', t, re.M):
        last_src = m
    if not last_src:
        die("could not find the *_SRC block")
    line = f'{U}_SRC="${{{U}_SRC:-{c["src"]}}}"'
    t = t[: last_src.end()] + "\n" + line + t[last_src.end():]

    # 2 — the components table. `no`: the image still builds without it.
    m = re.search(r'^COMPONENTS="\n(?:.*\n)*?"$', t, re.M)
    if not m:
        die("could not find the COMPONENTS table")
    block = m.group(0)
    newblock = block[:-1] + f'{name}|${U}_SRC|{name}|no\n"'
    t = t.replace(block, newblock, 1)

    # 3 — the built flag every later guard reads.
    last_built = None
    for m in re.finditer(r'^[A-Z0-9_]+_BUILT="\$HAVE_[a-z0-9_-]+"$', t, re.M):
        last_built = m
    if not last_built:
        die("could not find the *_BUILT block")
    t = t[: last_built.end()] + "\n" + f'{U}_BUILT="$HAVE_{name}"' + t[last_built.end():]

    # 4 — the boot.d stanza: what PID 1 reads to know the workload exists.
    anchor = "# What starts at boot, and what merely exists."
    note = (f"# Optional: bundled, NOT started by default. A node that runs it is\n"
            f"# given `start   {name}` in a boot.d file.\n") if c.get("optional") else ""
    t = replace_once(t, anchor,
                     BOOTD_STANZA.format(name=name, UPPER=U, abbr=c["abbr"], optional_note=note) + anchor,
                     "boot.d stanza")

    # 5 — the start line. Declaring a spec does not run it.
    #
    # An optional component stops here: it is bundled — golden, spec, -data
    # and -logs are all in the image — and runs only on a node that is given
    # `start <name>`, the same "promotion is more start lines" rule as every
    # role. Leaving the line out is the whole of "off by default"; nothing
    # else in the image changes.
    if c.get("optional"):
        return edit_build_goldens_rest(t, c)
    # A named marker rather than whichever component is last.
    #
    # This anchored on `start stormlb\nUNIT\nfi` until vmimages was added
    # after stormlb, which moved the anchor and made the generator refuse to
    # generate anything — each component added broke adding the next one.
    anchor = "    # add-component: new start lines go above this line."
    t = replace_once(t, anchor, START_LINE.format(name=name, UPPER=U) + anchor,
                     "start line")
    return edit_build_goldens_rest(t, c)


def edit_build_goldens_rest(t, c):
    """Sites 6 and 7, shared by started and optional components."""
    U, name = c["upper"], c["name"]

    # 6 — the golden, and the else branch that drops it when absent.
    anchor = "# ------------------------------------------------------- data containers"
    t = replace_once(
        t, anchor,
        SERVICE_GOLDEN.format(name=name, UPPER=U, size=c["size"], port=c["port"],
                              health=c["health"]) + anchor,
        "service_golden call")

    # 7 — the loop that actually cuts the -data and -logs filesystems.
    m = re.search(r'^for who in ([a-z0-9 ]*stormdrive[a-z0-9 ]*); do$', t, re.M)
    if not m:
        die("could not find the service blanks loop")
    t = t.replace(m.group(0), f"for who in {m.group(1)} {name}; do", 1)

    # 8 — under ONLY, "the release carries it": without this a staged
    # stormpump defines no unit and starts nothing for the component
    # (stormcos#69, where stormrdp was missed exactly this way).
    m = re.search(r'^    for _svc in ([a-z0-9 ]*stormdrive[a-z0-9 ]*); do$', t, re.M)
    if not m:
        die("could not find the ONLY carried-services loop")
    t = t.replace(m.group(0), f"    for _svc in {m.group(1)} {name}; do", 1)
    return t


# ------------------------------------------------------------- image.toml

def owner_line(name):
    """The `owner` of a service's volumes (#1455): its project by
    deploy/node/projects.py's rule, which check-image-spec.py holds it to."""
    f = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "deploy", "node", "projects.py")
    spec = importlib.util.spec_from_file_location("projects", f)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return f'  owner = {{ kind = "Service", namespace = "{mod.project_of(name, {})}", name = "{name}" }}\n'


def edit_image_toml(src_text, c):
    t = src_text
    name = c["name"]
    owner = owner_line(name)

    # 8, 9 — the code and its logs, in the system pallet.
    i, k = insert_before_closing_bracket(t, 'name          = "system1"', "system1")
    members = (
        f'  # {name} — TODO: say what this is.\n'
        f'  {{ name = "{name}", role = "service", kind = "raw", file = "build/goldens/{name}.img" }},\n'
        f'  {{ name = "{name}-logs", role = "logs", kind = "raw", file = "build/goldens/{name}-logs.img" }},'
    )
    t = t[:k] + "\n" + members + t[k:]

    # 10 — the state, in the DATA pallet. Not system1: the system half is what
    # an install re-clones, so state put there is destroyed on the next one.
    i, k = insert_before_closing_bracket(t, 'name          = "data1"', "data1")
    member = (
        f'  {{ name = "{name}-data", role = "data", kind = "raw", file = "build/goldens/{name}-data.img" }},'
    )
    t = t[:k] + "\n" + member + t[k:]

    # 11 — the system slab.
    t = insert_after_last_block(t, "[slab]", "[[slab.golden]]", (
        f'  [[slab.golden]]\n'
        f'  name = "{name}"\n'
        f'{owner}'
        f'  from = "pallet:system1/{name}"\n\n'
        f'  [[slab.golden]]\n'
        f'  name = "{name}-logs"\n'
        f'{owner}'
        f'  from = "pallet:system1/{name}-logs"\n'
        f'  grow = {{ max = "1G" }}\n'
    ), "slab.golden")

    # 12 — the DATA slab. Separately spelled, same reason as the pallet split.
    t = insert_after_last_block(t, "[data_slab]", "[[data_slab.golden]]", (
        f'  [[data_slab.golden]]\n'
        f'  name = "{name}-data"\n'
        f'{owner}'
        f'  from = "pallet:data1/{name}-data"\n'
        f'  grow = {{ max = "4G" }}\n'
    ), "data_slab.golden")

    # 13 — the three mounts in `[mounts] list` (#259: the kernel command line
    # no longer carries them; #1495, finding c2e38020c9c3). A name here that
    # does not match a slab golden makes stormblock exit in early boot, which
    # means no root device either: the node dies entirely for a missing log
    # volume. Appended at the end of the list, before its closing `]`.
    t = append_mounts_list(t, [f"{name}:/p/{name}", f"{name}-data:/d/{name}", f"{name}-logs:/l/{name}"])
    return t


def append_mounts_list(t, entries):
    """Add entries at the end of `[mounts] list = [ … ]`, one per line."""
    try:
        sec = t.index("\n[mounts]\n")
        start = t.index("\nlist = [\n", sec)
    except ValueError:
        raise SystemExit("add-component: no `[mounts] list = [` in image.toml (#259)")
    end = t.index("\n]\n", start + 1)
    have = t[start:end]
    for e in entries:
        if f'"{e}"' in have:
            raise SystemExit(f"add-component: {e} is already in [mounts] list")
    add = "".join(f'\n  "{e}",' for e in entries)
    return t[:end] + add + t[end:]


def insert_after_last_block(t, section, block_head, new_text, what):
    """Insert after the last `block_head` block inside `section`."""
    try:
        start = t.index("\n" + section + "\n")
    except ValueError:
        die(f"{what}: could not find section {section}")
    # The section runs to the next top-level `[name]` heading, or the end.
    m = re.search(r'^\[[a-z_]+\]$', t[start + len(section) + 2:], re.M)
    end = start + len(section) + 2 + m.start() if m else len(t)
    region = t[start:end]
    last = region.rfind(block_head)
    if last < 0:
        die(f"{what}: no {block_head} inside {section}")
    # To the end of that block: the next blank line, or the section's end.
    nl = region.find("\n\n", last)
    at = start + (nl + 1 if nl >= 0 else len(region))
    return t[:at] + "\n" + new_text + t[at:]


# ------------------------------------------------------------------- main

def unified(old, new, path):
    return "".join(difflib.unified_diff(
        old.splitlines(keepends=True), new.splitlines(keepends=True),
        fromfile=f"a/{path}", tofile=f"b/{path}"))


def _repo_root():
    """This checkout, so the tool works from anywhere in it."""
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def main():
    ap = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("name", help="component name — lowercase letters and digits, no hyphen")
    ap.add_argument("--src", help="source tree (default $SRC_DEFAULT/<name>, as every other component; stage mode passes *_SRC)")
    ap.add_argument("--port", type=int, required=True, help="the port the daemon listens on")
    ap.add_argument("--health", default="/api/v1/health",
                    help="health probe path — NOT assumed; a probe on a path the "
                         "service does not have restarts a working process for ever")
    ap.add_argument("--size", default="32M", help="golden size (ext4, cannot grow; ~2.2x contents)")
    # The build system lives here now, not in stormpump: a component repo
    # owning the build that assembles every other component's golden was
    # backwards. `--stormpump` is kept as an alias so existing invocations and
    # the test harness keep working.
    ap.add_argument("--build-root", "--stormpump", dest="build_root",
                    default=os.environ.get("STORMCOS_SRC", _repo_root()),
                    help="checkout holding deploy/build-goldens.sh (default: this repo)")
    ap.add_argument("--optional", action="store_true",
                    help="bundle it (golden, spec, -data, -logs) but write no start line: "
                         "off by default, enabled per node with `start <name>`")
    ap.add_argument("--write", action="store_true",
                    help="apply the edits (default is to print the diff and change nothing)")
    args = ap.parse_args()

    name = args.name
    if not valid_name(name):
        extra = ""
        if "-" in name or "_" in name:
            extra = (f"\n         '{name}' would make the blanks loop derive "
                     f"{shell_var(name)}_BUILT,\n"
                     f"         which is not a shell variable — the guard never matches,\n"
                     f"         the -data and -logs filesystems are never cut, and\n"
                     f"         check-image-spec.py cannot see it because the spec is fine.")
        die(f"name must be lowercase letters and digits, starting with a letter.{extra}")

    bg = os.path.join(args.build_root, "deploy", "build-goldens.sh")
    it = os.path.join(args.build_root, "deploy", "image.toml")
    for p in (bg, it):
        if not os.path.isfile(p):
            die(f"no {p} — pass --build-root to say where the checkout is")

    bg_old = open(bg, encoding="utf-8").read()
    it_old = open(it, encoding="utf-8").read()

    # Is it already a component? Asked of the places that *define* one, not of
    # the whole file.
    #
    # A bare word search said yes to `stormvm` because the build script
    # mentions it in three comments ("stormvm hands the hypervisor a tap fd"),
    # and refused to add a component that was genuinely missing — the console
    # doors had no server on any node because of it. A prose mention is not a
    # definition, and a check that cannot tell them apart is worse than none:
    # it blocks the real case while still missing a component defined under
    # another spelling.
    defined = (
        re.search(rf'^{re.escape(shell_var(name))}_SRC=', bg_old, re.M)
        or re.search(rf'^\s*golden\s+{re.escape(name)}\b', bg_old, re.M)
        or re.search(rf'name\s*=\s*"{re.escape(name)}"', it_old)
    )
    if defined:
        die(f"'{name}' already appears in the build. Adding it twice makes two "
            f"goldens of\n         the same name and the second silently wins.")
    # Any listen address, not just 0.0.0.0.
    #
    # This matched the literal `listen = "0.0.0.0:<port>"` and so stopped
    # seeing stormlb the moment it changed to `auto:80` — leaving port 80 free
    # to hand out twice. That collision is not hypothetical: stormimds took
    # 169.254.169.254:80 while stormlb had 0.0.0.0:80, and the loser was a
    # service that started, bound nothing and crash-looped.
    #
    # The port is what conflicts; the address it is written against is not the
    # question.
    listen_rx = re.compile(rf'listen\s*=\s*"[^"]*:{args.port}"')
    if listen_rx.search(bg_old) or re.search(rf':{args.port}\b', it_old):
        die(f"port {args.port} is already used. Two services on one port is a "
            f"service that\n         starts, binds nothing, and is reported healthy.")

    taken = set(re.findall(r'^volume  ([a-z]+)\s', bg_old, re.M))
    c = {
        "name": name,
        "upper": shell_var(name),
        "src": args.src or f"$SRC_DEFAULT/{name}",
        "port": args.port,
        "health": args.health,
        "size": args.size,
        "abbr": abbrev(name, taken),
        "optional": args.optional,
    }

    bg_new = edit_build_goldens(bg_old, c)
    it_new = edit_image_toml(it_old, c)

    diff = unified(bg_old, bg_new, "deploy/build-goldens.sh") + \
           unified(it_old, it_new, "deploy/image.toml")
    print(diff, end="")

    if not args.write:
        print("\n# Dry run — nothing written. Re-run with --write to apply.")
        print(f"# Then: cd {args.build_root} && python3 deploy/check-image-spec.py")
        return 0

    open(bg, "w", encoding="utf-8").write(bg_new)
    open(it, "w", encoding="utf-8").write(it_new)
    print(f"\n# Written. {name} added to build-goldens.sh and image.toml.")

    check = os.path.join(args.build_root, "deploy", "check-image-spec.py")
    if os.path.isfile(check):
        print(f"# Checking the spec...")
        r = subprocess.run([sys.executable, "deploy/check-image-spec.py"],
                           cwd=args.build_root)
        if r.returncode != 0:
            return r.returncode
    if args.optional:
        print(f"#\n# Optional: no start line was written. A node runs {name} when a\n"
              f"# boot.d file on it says `start   {name}`.")
    print("#\n# The TODO comments are yours to write: what this is, and why that\n"
          "# health path. Then build on dev — the build refuses a dirty tree.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
