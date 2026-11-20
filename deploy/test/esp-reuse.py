#!/usr/bin/env python3
"""compose-release.py's ESP is reused only when sealed and complete
(finding b1f023b660ea, #1486).

  sc-build 'python3 deploy/test/esp-reuse.py'

esp_volume against a fake engine (attach, run and detach replaced, nothing
attached or formatted), and esp_tree_problems against two directories:
  - a sealed ESP with content is reused, untouched;
  - an unsealed one of the same name (an interrupted build) has its export
    withdrawn, is deleted and is built again, then sealed;
  - a build that fails partway deletes its own volume and leaves nothing
    under the name;
  - a source with no .EFI loader is refused before any volume is made;
  - a copy that does not read back (a file missing, a file different) is a
    problem, and is refused before the seal.
"""
import importlib.util
import os
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("compose_release", os.path.join(HERE, "..", "compose-release.py"))
cr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cr)
fails = []


def check(what, ok, detail=""):
    if ok:
        print(f"   {what}")
    else:
        fails.append(f"{what} {detail}")


class Engine:
    host = "127.0.0.1"

    def __init__(self, existing=None):
        self.vols = {}
        if existing:
            self.vols[existing["id"]] = existing
        self.calls = []
        self.exports = [{"id": "ex-old", "volume_id": "v-old"}] if existing else []

    def volume_named(self, name):
        return next((v for v in self.vols.values() if v["name"] == name), None)

    def get(self, path):
        if path == "/exports":
            return {"items": list(self.exports)}
        if path == "/slabs":
            return {"items": [{"role": "data"}]}
        raise AssertionError(path)

    def post(self, path, body):
        self.calls.append(("post", path))
        if path == "/volumes":
            v = {"id": f"v{len(self.vols) + 1}", "name": body["name"], "sealed": False, "allocated_bytes": 0}
            self.vols[v["id"]] = v
            return v
        if path.endswith("/seal"):
            self.vols[path.split("/")[2]]["sealed"] = True
            return {}
        raise AssertionError(path)

    def delete(self, path):
        self.calls.append(("delete", path))
        if path.startswith("/exports/"):
            self.exports = [e for e in self.exports if e["id"] != path.split("/")[2]]
        elif path.startswith("/volumes/"):
            self.vols.pop(path.split("/")[2], None)


def fake_build(ok=True, fail_at=None):
    """attach/run/esp_fat/fsck replaced: nothing real is attached or formatted."""
    cr.attach = lambda engine, vid, sub: ("/dev/fake", "ex-new")
    cr.detach = lambda engine, ex: engine.delete(f"/exports/{ex}")
    cr.esp_fat = lambda dev: (16, 16000, 4096)

    def run(cmd, check=True):
        if fail_at and cmd.startswith(fail_at):
            raise RuntimeError(f"{fail_at} failed (on purpose)")
        return ""
    cr.run = run
    cr.esp_tree_problems = lambda src, mnt: []

    class R:
        returncode = 0 if ok else 1
        stdout = ""
        stderr = "" if ok else "bad FAT"
    cr.subprocess.run = lambda *a, **k: R()
    cr._PLACEMENT.clear()


real_tree_problems = cr.esp_tree_problems
real_subprocess_run = cr.subprocess.run
with tempfile.TemporaryDirectory() as t:
    src = os.path.join(t, "esp")
    os.makedirs(os.path.join(src, "EFI", "BOOT"))
    open(os.path.join(src, "EFI", "BOOT", "BOOTX64.EFI"), "wb").write(b"MZ loader")
    esp = {"size": "64M", "label": "EFI", "from_dir": "esp"}
    fake_build()
    # Learn the name this source gets, by a clean build.
    e = Engine()
    vid = cr.esp_volume(e, t, esp, "nqn.test")
    name = e.vols[vid]["name"]
    check("a clean build is sealed", e.vols[vid]["sealed"] is True)

    # Sealed with content: reused, nothing made.
    e = Engine({"id": "v-old", "name": name, "sealed": True, "allocated_bytes": 1 << 20})
    e.exports = []
    got = cr.esp_volume(e, t, esp, "nqn.test")
    check("a sealed ESP with content is reused", got == "v-old" and not any(c[1] == "/volumes" for c in e.calls), str(e.calls))

    # Unsealed (an interrupted build): export withdrawn, deleted, rebuilt.
    e = Engine({"id": "v-old", "name": name, "sealed": False, "allocated_bytes": 0})
    got = cr.esp_volume(e, t, esp, "nqn.test")
    check("an unsealed ESP is not reused", got != "v-old", got)
    check("its export is withdrawn and it is deleted", ("delete", "/exports/ex-old") in e.calls and ("delete", "/volumes/v-old") in e.calls, str(e.calls))
    check("the rebuilt one is sealed", e.vols.get(got, {}).get("sealed") is True)

    # A build that fails partway leaves nothing under the name.
    for step, kw in (("mkfs.vfat", {"fail_at": "mkfs.vfat"}), ("cp -a", {"fail_at": "cp -a"}), ("fsck", {"ok": False})):
        fake_build(**kw)
        e = Engine()
        try:
            cr.esp_volume(e, t, esp, "nqn.test")
            fails.append(f"a failing {step} still returned a volume")
        except RuntimeError:
            check(f"a build failing at {step} deletes its volume", e.volume_named(name) is None and not any(c[1].endswith("/seal") for c in e.calls), str(e.calls))

    # No loader: refused before anything is made.
    fake_build()
    empty = os.path.join(t, "noloader")
    os.makedirs(empty)
    open(os.path.join(empty, "README"), "w").write("x")
    e = Engine()
    try:
        cr.esp_volume(e, t, dict(esp, from_dir="noloader"), "nqn.test")
        fails.append("an ESP with no loader was built")
    except RuntimeError as err:
        check("an ESP with no .EFI loader is refused before a volume is made", "no .EFI loader" in str(err) and not e.calls, str(e.calls))

    # The read-back itself, on directories.
    mnt = os.path.join(t, "mnt")
    os.makedirs(os.path.join(mnt, "EFI", "BOOT"))
    check("an empty copy is a problem", real_tree_problems(src, mnt) == ["EFI/BOOT/BOOTX64.EFI missing"], str(real_tree_problems(src, mnt)))
    open(os.path.join(mnt, "EFI", "BOOT", "BOOTX64.EFI"), "wb").write(b"MZ other")
    check("a different file is a problem", real_tree_problems(src, mnt) == ["EFI/BOOT/BOOTX64.EFI differs"], str(real_tree_problems(src, mnt)))
    open(os.path.join(mnt, "EFI", "BOOT", "BOOTX64.EFI"), "wb").write(b"MZ loader")
    check("a faithful copy has no problems", real_tree_problems(src, mnt) == [])

if fails:
    print("FAIL: esp-reuse:\n  " + "\n  ".join(fails), file=sys.stderr)
    sys.exit(1)
print("esp-reuse: PASS")
