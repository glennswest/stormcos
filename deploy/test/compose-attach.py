#!/usr/bin/env python3
"""compose-release.py finds the composed volume's NVMe namespace by subsystem
*and* nsid, never by nsid alone (finding ddc62177b282, #1469).

  sc-build 'python3 deploy/test/compose-attach.py'

A fake /sys/block holds a local NVMe drive (nsid 1, its own subsystem), the
engine's namespace (nsid 1, the engine's subsystem) and another target's
(nsid 2). The device found must be the engine's, whatever order the kernel
lists them in; a subsystem that has no such namespace finds nothing; and
attach() refuses an export that names no nsid instead of guessing 1.
"""
import importlib.util
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("compose_release", os.path.join(HERE, "..", "compose-release.py"))
cr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cr)

ENGINE = "nqn.2026-09.lo.storm:engine-compose"
fails = []


def ns(root, name, nsid, nqn):
    d = os.path.join(root, name)
    os.makedirs(os.path.join(d, "device"))
    open(os.path.join(d, "nsid"), "w").write(f"{nsid}\n")
    open(os.path.join(d, "device", "subsysnqn"), "w").write(f"{nqn}\n")


def check(what, got, want):
    if got != want:
        fails.append(f"{what}: got {got!r}, want {want!r}")
    else:
        print(f"   {what}: {got}")


with tempfile.TemporaryDirectory() as t:
    sysb = os.path.join(t, "block")
    # The local drive sorts first: nsid alone would pick it.
    ns(sysb, "nvme0n1", 1, "nqn.2014.08.org.nvmexpress:uuid:local-drive")
    ns(sysb, "nvme1n1", 2, "nqn.2026-09.lo.storm:other-target")
    ns(sysb, "nvme2n1", 1, ENGINE)
    # A multipath path device of the engine's: never taken for the namespace.
    ns(sysb, "nvme2c2n1", 1, ENGINE)
    check("nsid 1 of the engine's subsystem", cr.nvme_device_for(ENGINE, 1, sysb), "/dev/nvme2n1")
    check("nsid 2 of the engine's subsystem (only another target has 2)", cr.nvme_device_for(ENGINE, 2, sysb), None)
    check("the other target's nsid 2", cr.nvme_device_for("nqn.2026-09.lo.storm:other-target", 2, sysb), "/dev/nvme1n1")


class Engine:
    host = "127.0.0.1"

    def __init__(self):
        self.deleted = []

    def post(self, path, body):
        return {"id": "ex-1"}  # no nsid

    def delete(self, path):
        self.deleted.append(path)


e = Engine()
try:
    cr.attach(e, "vol-1", ENGINE)
    fails.append("attach() took an export that names no nsid")
except RuntimeError as err:
    if "no nsid" not in str(err):
        fails.append(f"attach() failed for another reason: {err}")
    elif e.deleted != ["/exports/ex-1"]:
        fails.append(f"attach() left the export behind: deleted {e.deleted}")
    else:
        print("   an export with no nsid: refused, and the export withdrawn")

if fails:
    print("FAIL: compose-attach:\n  " + "\n  ".join(fails), file=sys.stderr)
    sys.exit(1)
print("compose-attach: PASS")
