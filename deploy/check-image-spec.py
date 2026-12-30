#!/usr/bin/env python3
"""Check an image spec against itself before anything is built.

Every mistake this catches has the same shape: the spec is *accepted*, the
build *succeeds*, and the node fails to boot minutes later with a message that
names a consumer rather than the thing that was never created. Two of them
happened in one afternoon adding Cilium and stormconsole to this image, and
both cost a full build and a boot to find.

The checks:

1.  **Every volume named in `rd.stormblock.mount=` exists in the slab.**
    This is the one that bites. The mount list, the pallet members and the slab
    goldens are three separate lists that have to agree, and nothing made them.
    A name in the mount list with no slab golden makes stormblock exit during
    early boot — which means no root device either, so the whole node dies for
    a missing log volume.

2.  **`stormblock.volume=` (the root) exists in the slab.** Same failure, worse:
    the root is the one volume there is no recovering without.

3.  **Every `pallet:` reference resolves** to a member of a pallet this image
    actually carries. A typo here builds a golden from nothing.

4.  **No unknown top-level sections.** `[[slab.clone]]` is not part of the
    spec; it was silently ignored and produced an image missing two volumes.
    See stormblock#81 — the real fix belongs in the spec parser, and until it
    lands this catches the same mistake here.

5.  **Nothing that must outlive the image is in the slab the image replaces.**
    An install writes the system slab and leaves the data slab alone, so a
    state or `-data` volume cloned into `[slab]` is destroyed by the next
    reinstall — and the node comes back up looking healthy, having minted a new
    CA and a new ServiceAccount signing key (#12, stormblock#88). This is the
    check that has no other tell: every other mistake in this file shows up at
    the next boot, and this one shows up the first time somebody reinstalls a
    node they cared about.

6.  **No volume name in both slabs.** Two clones of one name is a spec that
    cannot mean what it says, and which one a `rd.stormblock.mount=` entry
    reaches would be decided by attach order.

7.  **Every volume in `rd.stormblock.derived=` may lose its writes (#1766).**
    stormblock puts the golden back over a marked clone that does not match its
    seal (stormblock#241). A name has to be one [slab] golden's clone, made from
    a sealed image member (not a text), and in every edition, because stormblock
    refuses to boot a marked name it cannot find. It must not be a blank, state,
    `-data` or log volume, or anything in [data_slab]: reseeding one of those
    throws away what the node wrote. The word may appear once, with no repeats.

8.  **A grow policy is whole, and every service's log volume has one** (#1049,
    #1842). `grow = {max, step}` needs max, and step not over it. It is for a
    `[data_slab]` `-data` volume or a `[slab]` `-logs` one. A `-logs` volume with
    none has to be in LOGS_FULL_SIZE, the ones built at 1 GiB.

9.  **Every service's volumes name it as their owner** (#1455, stormblock#670).
    A golden called after a service of deploy/node/projects.py (its own, its
    `-data`, `-logs`, …) has `owner = {kind = "Service", namespace, name}` with
    that service and its project, so a node's volumes are born claimed. Any
    other golden is shared or a pinned image, and names none.

Run: check-image-spec.py deploy/image.toml
"""

import importlib.util
import re
import sys
import tomllib
from pathlib import Path


# `mounts` is not the engine's: build-goldens writes its list into the stormpump
# golden as /etc/stormblock/mounts, which the initramfs mounts (#259).
KNOWN_TOP = {"name", "size", "block_size", "esp", "pallet", "partition", "slab", "data_slab", "mounts"}
KNOWN_SLAB = {"size", "tier", "slot_size", "name", "meta_size", "golden"}

# What the data slab is *for*: anything the node writes and an install must not
# take away. Stated as rules over the pallet members rather than a list of
# names, so a service added next month is covered without editing this file.
#
#   role = "state"   identity and node-scoped record — tier-0 above all
#   role = "blank"   the PVC size classes; a claim clones one and grows in it
#   name ends -data  what a service keeps, one writer each
#
# `cni-bin` is role = "data" and is deliberately not caught: what fills it is
# copied out of the cilium golden on every boot, so it is derived from the
# image and belongs with the image.
# Log volumes that start at the size the others grow to (#1842), and pod-logs
# (2 GiB, capped by the kubelet).
LOGS_FULL_SIZE = {"pod-logs", "rustkube-apiserver-logs", "rustkube-node-logs"}


# Data volumes with no grow policy, and why (#1049): the datastore's size is an
# owner's decision (#523); pod volumes and the control plane's are sized whole.
DATA_NO_GROW = {"fastetcd-data", "kubelet-data", "control-data"}


# Volumes whose name is not their service's (#1455), and the service root many use.
OWNER_OF = {"kubelet-data": "rustkube-node", "control-data": "fedora"}
SHARED = {"fedora"}


def service_projects():
    """{service: project}, as node/projects.py gives the kubelet (#1020)."""
    f = Path(__file__).resolve().parent / "node" / "projects.py"
    loader = importlib.util.spec_from_file_location("projects", f)
    mod = importlib.util.module_from_spec(loader)
    loader.loader.exec_module(mod)
    cfg = tomllib.loads((f.parent / "projects.toml").read_text())
    return {a: mod.project_of(a, cfg) for a in mod.assets()}


def owner_problem(name, owner, projects):
    """What is wrong with a golden's owner, or None."""
    svc = OWNER_OF.get(name)
    if svc is None and name not in SHARED:
        svc = next((s for s in (name, re.sub(r"-(data|logs|backup|state|escrow)$", "", name)) if s in projects), None)
    want = svc and {"kind": "Service", "namespace": projects[svc], "name": svc}
    if owner == want:
        return None
    if want is None:
        return f"it belongs to no one service of node/projects.py, so it names no owner, not {owner!r} (#1455)"
    return (f'owner must be {{ kind = "Service", namespace = "{want["namespace"]}", name = "{svc}" }}'
            f", not {owner!r} (#1455)")


def size_bytes(v):
    """A size as the engine reads it: bytes, or 64G / 64Gi (base 1024). None if neither."""
    if isinstance(v, bool):
        return None
    if isinstance(v, int):
        return v
    m = re.fullmatch(r"(\d+)([KMGT])i?B?", str(v).strip())
    return int(m.group(1)) << {"K": 10, "M": 20, "G": 30, "T": 40}[m.group(2)] if m else None


def grow_problem(which, g):
    """Why a golden's grow policy (or the lack of one) is wrong, or None."""
    name, gr = g["name"], g.get("grow")
    logs = which == "slab" and name.endswith("-logs")
    if gr is None:
        if logs and name not in LOGS_FULL_SIZE:
            return "a log volume with no grow policy fills at 64 MiB and stays full (#1842)"
        if which == "data_slab" and name.endswith("-data") and name not in DATA_NO_GROW:
            return "a service's data volume with no grow policy fills at 64 MiB and stays full (#1049)"
        return None
    if not isinstance(gr, dict) or set(gr) - {"max", "step"} or "max" not in gr:
        return f"grow must be {{max, step}} with max given, not {gr!r}"
    top, step = size_bytes(gr["max"]), size_bytes(gr.get("step", "1G"))
    if not top or not step or step > top:
        return f"grow's step must be over 0 and not over max: {gr!r}"
    if not logs and not (which == "data_slab" and name.endswith("-data")):
        return "only a [data_slab] -data volume or a [slab] -logs volume grows"
    return None


def must_outlive_the_image(member):
    return member.get("role") in ("state", "blank") or member.get("name", "").endswith("-data")


def fail(problems):
    print(f"image spec: {len(problems)} problem(s)", file=sys.stderr)
    for p in problems:
        print(f"  - {p}", file=sys.stderr)
    sys.exit(1)


def main(path):
    projects = service_projects()
    with open(path, "rb") as fh:
        spec = tomllib.load(fh)
    problems = []

    # 4. Unknown sections, checked first: everything below assumes the
    #    structure is the one the builder reads.
    for key in spec:
        if key not in KNOWN_TOP:
            problems.append(f"unknown top-level section [{key}] — the builder ignores it")
    for which in ("slab", "data_slab"):
        for key in spec.get(which, {}):
            if key not in KNOWN_SLAB:
                problems.append(
                    f"unknown section [[{which}.{key}]] — did you mean "
                    f"[[{which}.golden]]? the builder ignores it silently"
                )

    pallets = spec.get("pallet", [])
    members = {
        (p.get("name"), m.get("name")) for p in pallets for m in p.get("members", [])
    }
    # Every pallet member that must survive an install, by the rules above.
    keepers = {
        (p.get("name"), m.get("name"))
        for p in pallets
        for m in p.get("members", [])
        if must_outlive_the_image(m)
    }

    # What each slab will actually contain: each golden's clone (named `clone`
    # or defaulting to `name`), plus any extra `clones`.
    have = set()
    in_slab = {"slab": set(), "data_slab": set()}
    golden_of = {}  # clone name -> (slab, its golden), for check 7
    for which in ("slab", "data_slab"):
        for g in spec.get(which, {}).get("golden", []):
            names = {g.get("clone") or g["name"]} | set(g.get("clones", []))
            for n in names:
                golden_of.setdefault(n, (which, g))
            have |= names
            in_slab[which] |= names

            # 9. Owners.
            if why := owner_problem(g["name"], g.get("owner"), projects):
                problems.append(f"{which} golden {g['name']!r}: {why}")

            # 8. Grow policies.
            if why := grow_problem(which, g):
                problems.append(f"{which} golden {g['name']!r}: {why}")

            # 3. Pallet references resolve.
            src = g.get("from", "")
            if src.startswith("pallet:"):
                ref = src[len("pallet:"):]
                pallet, _, member = ref.partition("/")
                if (pallet, member) not in members:
                    problems.append(
                        f"{which} golden {g['name']!r} takes from {src!r}, "
                        f"which is not a member of any pallet in this image"
                    )
                # 5. And it is on the right side of the boundary.
                elif which == "slab" and (pallet, member) in keepers:
                    problems.append(
                        f"{member!r} is cloned into [slab], which an install replaces — "
                        "it holds what the node writes, so it belongs in [data_slab]. "
                        "A reinstall would take it silently (#12)"
                    )

    # 6. One name, one clone.
    both = in_slab["slab"] & in_slab["data_slab"]
    for name in sorted(both):
        problems.append(
            f"volume {name!r} is cloned into both slabs — which one a mount reaches "
            "would be decided by attach order"
        )

    # 1 and 2. The kernel command line's volume names.
    cmdline = next(
        (
            m.get("text", "")
            for p in pallets
            for m in p.get("members", [])
            if m.get("role") == "cmdline"
        ),
        "",
    )
    wanted = []
    for word in cmdline.split():
        if word.startswith("rd.stormblock.mount="):
            for entry in word.split("=", 1)[1].split(","):
                name = entry.split(":")[0]
                if name:
                    wanted.append((name, "rd.stormblock.mount="))
        elif word.startswith("stormblock.volume="):
            wanted.append((word.split("=", 1)[1], "stormblock.volume= (the root)"))

    for name, where in wanted:
        if name not in have:
            problems.append(
                f"{where} names volume {name!r}, which no [[slab.golden]] creates — "
                "stormblock exits during early boot and the node gets no root device"
            )

    # 7. The disposable volumes (#1766, stormblock#241).
    member_of = {
        (p.get("name"), m.get("name")): m for p in pallets for m in p.get("members", [])
    }
    derived_words = [w for w in cmdline.split() if w.startswith("rd.stormblock.derived=")]
    if len(derived_words) > 1:
        problems.append("rd.stormblock.derived= appears more than once; the initramfs keeps only the last")
    derived = [n for w in derived_words for n in w.split("=", 1)[1].split(",") if n]
    for name in sorted({n for n in derived if derived.count(n) > 1}):
        problems.append(f"rd.stormblock.derived= names {name!r} twice")
    for name in dict.fromkeys(derived):
        why = "stormblock would reseed it from its golden at every mismatch, throwing its writes away"
        if name not in golden_of:
            problems.append(
                f"rd.stormblock.derived= names {name!r}, which no [[slab.golden]] creates — "
                "stormblock refuses to boot a marked volume it cannot find")
            continue
        which, g = golden_of[name]
        src = g.get("from", "")
        pallet, _, mname = src[len("pallet:"):].partition("/") if src.startswith("pallet:") else ("", "", "")
        m = member_of.get((pallet, mname))
        if which != "slab":
            problems.append(f"rd.stormblock.derived= names {name!r}, a [data_slab] volume: {why}")
        elif m is None:
            problems.append(
                f"rd.stormblock.derived= names {name!r}, whose golden is not a pallet member, "
                "so the release records no sealed image for it to be checked against")
        elif m.get("file") is None:
            problems.append(f"rd.stormblock.derived= names {name!r}, whose member carries no image to seal")
        elif must_outlive_the_image(m) or m.get("role") == "logs" or name.endswith(("-logs", "-state", "-backup")) \
                or name.startswith("pvc-"):
            problems.append(f"rd.stormblock.derived= names {name!r}, which holds what the node writes: {why}")
        if "edition" in g or (m is not None and "edition" in m):
            problems.append(
                f"rd.stormblock.derived= names {name!r}, which only one edition composes — "
                "the other boots refuse a marked volume they cannot find")

    if problems:
        fail(problems)
    print(
        f"image spec ok: {len(derived)} disposable volume(s) ({', '.join(derived) or 'none'}), "
        f"{len(wanted)} command-line volume(s), "
        f"{len(in_slab['slab'])} system-slab + {len(in_slab['data_slab'])} data-slab "
        f"volume(s), {len(members)} pallet member(s)"
    )


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "deploy/image.toml")
