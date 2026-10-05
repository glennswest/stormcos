#!/usr/bin/env python3
"""Split a kernel's module tree into the core image and the optional sets (#254).

    modsplit.py <tree>    # <tree> = .../lib/modules/<kver>, depmod'ed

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
    ],
}

def main(tree):
    deps = {}
    for line in open(os.path.join(tree, "modules.dep")):
        mod, _, rest = line.partition(":")
        deps[mod.strip()] = rest.split()
    want = {}
    for mod in deps:
        for s, prefixes in SETS.items():
            if any(mod.startswith(p) for p in prefixes):
                want[mod] = s
    # Keep what the core needs, and what one optional set needs of the other.
    kept = {}
    changed = True
    while changed:
        changed = False
        for mod, ds in deps.items():
            home = want.get(mod)
            if mod in kept:
                home = None
            for d in ds:
                if d in want and d not in kept and (home is None or want[d] != home):
                    kept[d] = f"needed by {mod}"
                    changed = True
    moved = {}
    for mod, s in want.items():
        if mod in kept:
            continue
        dst = os.path.join(tree, "extra", s, mod)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        os.rename(os.path.join(tree, mod), dst)
        moved.setdefault(s, []).append(mod)
    json.dump({"moved": {s: len(m) for s, m in moved.items()},
               "kept": kept, "total": len(deps)}, sys.stdout, indent=1)
    print()

if __name__ == "__main__":
    main(sys.argv[1])
