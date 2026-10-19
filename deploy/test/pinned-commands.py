#!/usr/bin/env python3
"""Every container that runs a pinned image names its command (#619).

A pinned golden (deploy/pinned-images.txt) is the upstream image's root
filesystem, imported without its OCI config, so the runtime has no Entrypoint
for it: a container that gives only `args:` fails with "image … has no known
config, so its Entrypoint is unknown" (12.36's snapshot-controller). The
runtime finds a golden by the last segment of the image reference, without a
tag or digest (rustkube-node local_path), so that is what is matched here.

Usage: pinned-commands.py [<manifest dir> ...]  (default: deploy/manifests)
"""
import glob
import os
import sys

import yaml

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))


def golden_name(image):
    last = image.rsplit("/", 1)[-1]
    return last.split("@")[0].split(":")[0]


def pod_specs(doc):
    spec = doc.get("spec") or {}
    if "containers" in spec:
        yield spec
    tpl = (spec.get("template") or {}).get("spec")
    if tpl:
        yield tpl
    job = ((spec.get("jobTemplate") or {}).get("spec") or {}).get("template") or {}
    if job.get("spec"):
        yield job["spec"]


def main(dirs):
    pins = set()
    for line in open(os.path.join(ROOT, "deploy/pinned-images.txt")):
        if line.strip() and not line.startswith("#"):
            pins.add(line.split()[0])
    # cilium-operator's pallet is mounted as operator-generic, the name its
    # image reference ends in (image.toml).
    pins.add("operator-generic")
    bad, seen = [], 0
    for d in dirs:
        for f in sorted(glob.glob(os.path.join(d, "**", "*.yaml"), recursive=True)):
            if not os.path.exists(f):  # a link into a network golden not mounted here
                continue
            for doc in yaml.safe_load_all(open(f)):
                if not isinstance(doc, dict):
                    continue
                for ps in pod_specs(doc):
                    for c in (ps.get("initContainers") or []) + (ps.get("containers") or []):
                        if golden_name(c.get("image", "")) not in pins:
                            continue
                        seen += 1
                        if not c.get("command"):
                            bad.append(f"{os.path.relpath(f, d)}: container {c.get('name')} runs pinned {c.get('image')} with no command")
    for b in bad:
        print("  FAIL ", b)
    if bad:
        print("FAIL: pinned-commands (a pinned golden has no image config: name the binary, #619)")
        return 1
    print(f"PASS: pinned-commands ({seen} containers on pinned images, each names its command)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:] or [os.path.join(ROOT, "deploy/manifests")]))
