#!/usr/bin/env python3
"""Split a kernel's module tree into the core image and the optional sets (#254).

    modsplit.py [--dry-run] <tree>    # <tree> = .../lib/modules/<kver>, depmod'ed

Owner, 2026-10-03: servers don't need wireless or sound; GPU drivers are a
separate, optional image (AI servers, laptops); laptops carry everything.

Each module under a set's directories moves to `extra/<set>/<its path>`,
**unless a module that stays depends on it** (directly or through others):
then it stays, so the core image always loads on its own. A dependency that
would cross from one optional set into the other also stays in the core, so
each optional set needs only the core. Prints what moved and why some
stayed, as JSON on stdout.
"""
import json, os, sys

SETS = {
    # GPU and compute families. Display drivers a server's BMC console needs
    # (ast, mgag200, bochs, virtio-gpu, qxl, simpledrm, the DRM core) stay.
    "gpu": [
        "kernel/drivers/gpu/drm/amd/", "kernel/drivers/gpu/drm/radeon/",
        "kernel/drivers/gpu/drm/i915/", "kernel/drivers/gpu/drm/xe/",
        "kernel/drivers/gpu/drm/nouveau/", "kernel/drivers/accel/",
    ],
    # Wireless, bluetooth, sound and media capture.
    "wireless": [
        "kernel/drivers/net/wireless/", "kernel/net/wireless/", "kernel/net/mac80211/",
        "kernel/drivers/bluetooth/", "kernel/net/bluetooth/", "kernel/sound/",
        "kernel/drivers/media/",
        # Nothing a server here has (#824): industrial I/O sensors, touchscreens,
        # USB gadget (device-side) mode, DSA switch chips, CAN buses, and the
        # in-kernel headers archive (kheaders, 5 MiB: BPF tools that compile on
        # the node; flowsdn and Cilium ship their programs built). The misc
        # image still carries them for a machine that wants one.
        "kernel/drivers/iio/", "kernel/drivers/input/touchscreen/",
        "kernel/drivers/usb/gadget/", "kernel/net/dsa/", "kernel/drivers/net/dsa/",
        "kernel/net/can/", "kernel/drivers/net/can/", "kernel/kernel/kheaders.ko",
    ],
}

# What an optional set may depend on besides the core. A machine that carries
# `wireless` (a laptop) carries `gpu` too, so wireless may need gpu (AMD's audio
# co-processor sits on amdgpu); an AI server carries gpu without wireless, so
# gpu must never need wireless.
MAY_NEED = {("wireless", "gpu")}

def main(tree, dry=False):
    deps = {}
    for line in open(os.path.join(tree, "modules.dep")):
        mod, _, rest = line.partition(":")
        deps[mod.strip()] = rest.split()
    want = {}
    for mod in deps:
        for s, prefixes in SETS.items():
            if any(mod.startswith(p) for p in prefixes):
                want[mod] = s
    kept = {}

    def keep_closure(cross_only=False):
        # Keep in the core whatever a core module needs, and whatever one
        # optional set needs of the other (cec, used by GPU and media alike).
        changed = True
        while changed:
            changed = False
            for mod, ds in deps.items():
                home = want.get(mod)
                if cross_only and home is None:
                    continue
                for d in ds:
                    if d in want and home is not None and (home, want[d]) in MAY_NEED:
                        continue
                    if d in want and (home is None or want[d] != home):
                        kept[d] = f"needed by {mod}"
                        del want[d]
                        changed = True

    rdeps = {}
    for mod, ds in deps.items():
        for d in ds:
            rdeps.setdefault(d, set()).add(mod)
    keep_closure(cross_only=True)
    # A core module that exists only for a set's driver goes with it: one that
    # depends on exactly one set and that no core module depends on in turn
    # (a GPU's vfio variant driver, a sound card's glue). Then the closure
    # again, since a joined module may need something of the other set.
    joined = {}
    changed = True
    while changed:
        changed = False
        for mod, ds in deps.items():
            if mod in want or mod in kept:
                continue
            sets = {want[d] for d in ds if d in want}
            # A module needing both goes with the set that may need the other.
            if sets == {"gpu", "wireless"}:
                sets = {"wireless"}
            if len(sets) != 1 or any(r not in want for r in rdeps.get(mod, ())):
                continue
            want[mod] = joined[mod] = sets.pop()
            changed = True
    keep_closure()
    moved = {}
    for mod, s in want.items():
        if mod in kept:
            continue
        if not dry:
            dst = os.path.join(tree, "extra", s, mod)
            os.makedirs(os.path.dirname(dst), exist_ok=True)
            os.rename(os.path.join(tree, mod), dst)
        moved.setdefault(s, []).append(mod)
    json.dump({"moved": {s: len(m) for s, m in moved.items()},
               "joined": joined, "kept": kept, "total": len(deps)}, sys.stdout, indent=1)
    print()

if __name__ == "__main__":
    dry = "--dry-run" in sys.argv
    main([a for a in sys.argv[1:] if a != "--dry-run"][0], dry)
