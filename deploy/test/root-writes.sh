#!/usr/bin/env bash
# Nothing writes the node's root (#470): it is mounted read-only.
#
#   sc-build deploy/test/root-writes.sh [boot.d dir] [flowsdn manifests dir]
#
# The root is a clone of the sealed stormpump golden, mounted `ro`, so a write
# to it fails with EROFS. 12.08 booted ro and showed what still wrote there
# (#500): the network agents' /etc/cni/net.d and /var/lib/flowsdn. This finds
# every such writer before a node does, in both flavors:
#
#   1. the kernel command line mounts the root `ro`;
#   2. every hostPath a cluster manifest asks for (stormcos's, both networks'
#      and flowsdn's own, when its manifests dir is given) is on a writable
#      place: /run (and /var/run, its link), /sys, /proc, /dev, or a volume
#      the initramfs mounts there ([mounts]); or it is one the pod only reads
#      (READ_ONLY below);
#   3. every boot.d `volume` on a host path that a unit mounts without `ro`
#      is on such a place too (the staged stormpump's boot.d, when given),
#      except the kubelet's /hostroot (it creates nothing on the root once
#      every hostPath it is asked for exists; 2. makes sure they do) and
#      stormupdate's /p (it mounts over the pallets' mount points, #208).
#
#   4. every boot.d volume on the root names a directory the golden carries
#      (#543): PID 1 cannot make one on a read-only root.
#
# /pallets, /data and /logs are the root's links to /p, /d and /l.
set -euo pipefail
cd "$(dirname "$0")/../.."
BOOTD="${1:-}" FLOWSDN_MANIFESTS="${2:-}" python3 - << 'PY'
import glob, os, re, sys, tomllib
spec = tomllib.load(open("deploy/image.toml", "rb"))
fails = 0
def ok(m): print(f"   [ok] {m}")
def bad(m):
    global fails; fails += 1; print(f"   [FAIL] {m}")

raw = re.search(r'text = "(console[^"]*)"', open("deploy/image.toml").read()).group(1)
words = raw.split()
last = [w for w in words if w in ("ro", "rw")]
if last and last[-1] == "ro":
    ok("the command line mounts the root ro")
else:
    bad(f"the command line mounts the root {last[-1] if last else 'rw (neither word)'}, not ro (#470)")

mounts = [p.split(":", 1)[1] for p in spec["mounts"]["list"]]
WRITABLE = ["/run", "/var/run", "/sys", "/proc", "/dev"] + mounts
# Host paths pods are given but never write: the kernel's modules (the
# modules volume, ro), and Cilium's reads of /proc/sys (it writes sysctls
# through /proc, which is writable anyway).
READ_ONLY = ["/lib/modules",
             # The node's images, read-only in the apiserver's static pod so its
             # network manifest links resolve (#559, #261): /pallets is /p.
             "/p",
             # The stormpump root's cluster manifests, read-only over the
             # apiserver's --manifest-dir (#1665): stormcos's content golden.
             "/usr/share/stormcos/kubernetes"]
# The root's links (cmdline-fits checks them): /pallets, /data and /logs are
# /p, /d and /l, where the [mounts] volumes are.
LINK = {"/pallets": "/p", "/data": "/d", "/logs": "/l"}
def resolve(p):
    p = os.path.normpath(p)
    for a, b in LINK.items():
        if p == a or p.startswith(a + "/"):
            return b + p[len(a):]
    return p
def under(p, roots):
    p = resolve(p)
    return any(p == r or p.startswith(r.rstrip("/") + "/") for r in roots)

files = sorted(glob.glob("deploy/manifests/*.yaml") + glob.glob("deploy/manifests/network-*/*.yaml") + glob.glob("deploy/static-pods/*.yaml"))
if os.environ.get("FLOWSDN_MANIFESTS"):
    files += sorted(glob.glob(os.environ["FLOWSDN_MANIFESTS"] + "/*.yaml"))
n, before = 0, fails
for f in files:
    text = open(f).read()
    # Both shapes: `hostPath: { path: X, ... }` and a block `hostPath:` whose
    # next lines hold `path: X`.
    paths = re.findall(r"hostPath:\s*\{\s*path:\s*([^,\s}]+)", text)
    paths += re.findall(r"hostPath:\s*\n\s+path:\s*(\S+)", text)
    paths += re.findall(r"hostPath:\s*\n\s+type:\s*\S+\s*\n\s+path:\s*(\S+)", text)
    for p in paths:
        p = p.strip("'\"")
        n += 1
        if under(p, WRITABLE) or under(p, READ_ONLY):
            continue
        bad(f"{os.path.basename(f)}: hostPath {p} is on the read-only root: give it a volume in [mounts] (#470)")
if fails == before: ok(f"{n} hostPaths in {len(files)} manifests, each on /run, /sys, /proc, /dev, a mounted volume or read-only")

bootd = os.environ.get("BOOTD")
if bootd:
    vols, rw = {}, set()
    for f in sorted(glob.glob(bootd + "/*")):
        for line in open(f):
            w = line.split("#", 1)[0].split()
            if len(w) >= 3 and w[0] == "volume":
                vols[w[1]] = w[2]
            elif len(w) >= 3 and w[0] == "mount" and "ro" not in w[3:]:
                rw.add(w[1])
    checked, before = 0, fails
    for v in sorted(rw):
        p = vols.get(v)
        # The kubelet's /hostroot, and stormupdate's /p (rshared): it mounts
        # test goldens over the pallets' mount points there (#92, #208),
        # which writes nothing to the root. Likewise its /etc/stormcos/release
        # (rshared): an in-place update mounts over it and writes no file (#803).
        if p is None or v == "hostroot" or resolve(p) == "/p" or v == "sturel":
            continue
        checked += 1
        if not under(p, WRITABLE):
            bad(f"boot.d: volume {v} ({p}) is mounted writable but is on the read-only root (#470)")
    if fails == before: ok(f"boot.d: {checked} writable host volumes, each on /run, /sys, /dev or a mounted volume")
    # 4. Every volume's path on the root exists in the golden (#543): the root
    #    is read-only, so PID 1 cannot make a directory a unit binds, and a
    #    missing one stops that container. Paths on /run, /sys, /proc and /dev
    #    are made at boot, not shipped.
    root = os.path.normpath(os.path.join(bootd, "../../.."))
    RUNTIME = ["/run", "/var/run", "/sys", "/proc", "/dev"]
    missing, before = [], fails
    for v, p in sorted(vols.items()):
        # Inside a volume the initramfs mounts ([mounts]): made by that
        # volume, not shipped in the root.
        if under(p, RUNTIME) or any(resolve(p) != m and under(p, [m]) for m in mounts):
            continue
        rp = resolve(p)
        if not (os.path.lexists(root + p) or os.path.lexists(root + rp)):
            missing.append(f"{v} ({p})")
    for m in missing:
        bad(f"boot.d: volume {m} has no directory in the read-only root (#543)")
    if fails == before:
        ok(f"boot.d: every volume on the root ({sum(1 for p in vols.values() if not under(p, RUNTIME))}) has its directory in the golden")
if fails:
    print(f"FAIL: {fails} write(s) to the read-only root"); sys.exit(1)
print("PASS: nothing writes the read-only root")
PY
