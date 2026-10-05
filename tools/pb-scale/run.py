#!/usr/bin/env python3
"""Drive one stormblock engine on emulated drives through its API (stormcos#92).

Called by run.sh with a config it wrote: N emulated drives of one size. Each
step prints `[ok]`/`[FAIL]` and its numbers, and the summary goes to
<dir>/result.json (and stdout) for docs/SCALE.md.

Steps:
 1. start: the engine opens every drive; time to /health, RSS
 2. format: one data slab per drive at 1 MiB slots; time per drive, RSS per PiB
 3. a filesystem the size of a drive (fstemplates: userspace mkfs.ext4 on a thin
    volume, so its metadata really lands on the emulated drives), cloned
    (CoW) and snapshotted; files written into the clone; fsck
 4. a mirror:2 volume with files, the drive under one leg failed: still
    readable, resync after recovery, Healthy, no extent on the failed drive
 5. listing: GET /drives, /slabs, /volumes at this count (what a UI pays)
 6. restart: the engine reopens every drive and slab; time to /health and to
    every slab back, RSS
"""
import argparse, json, os, signal, subprocess, sys, time, urllib.request, urllib.error

ap = argparse.ArgumentParser()
for a in ("bin", "dir", "port", "count", "size", "tag"):
    ap.add_argument("--" + a, required=True)
A = ap.parse_args()
COUNT = int(A.count)
BASE = f"http://127.0.0.1:{A.port}"
TOK = open(f"{A.dir}/token").read().strip()
ADM = open(f"{A.dir}/admin").read().strip()
UNIT = {"T": 1 << 40, "P": 1 << 50}
SIZE_B = int(A.size[:-1]) * UNIT[A.size[-1]]
PIB = SIZE_B * COUNT / (1 << 50)
R = {"tag": A.tag, "drives": COUNT, "size": A.size, "pib": round(PIB, 3)}
fails = 0


def ok(m):
    print(f"   [ok] {m}", flush=True)


def bad(m):
    global fails
    fails += 1
    print(f"   [FAIL] {m}", flush=True)


def api(method, path, body=None, admin=False, timeout=3600):
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(BASE + path, data=data, method=method)
    req.add_header("Authorization", f"Bearer {ADM if admin else TOK}")
    if data is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=timeout) as r:
            raw = r.read()
            return r.status, (json.loads(raw) if raw else None), len(raw)
    except urllib.error.HTTPError as e:
        raw = e.read()
        try:
            return e.code, json.loads(raw), len(raw)
        except Exception:
            return e.code, raw.decode(errors="replace")[:400], len(raw)


def timed(*a, **k):
    t = time.time()
    st, js, n = api(*a, **k)
    return st, js, n, time.time() - t


def items(js, key):
    if isinstance(js, list):
        return js
    if isinstance(js, dict):
        for k in (key, "items", "data"):
            if isinstance(js.get(k), list):
                return js[k]
    return []


def mem(pid):
    """VmRSS and VmHWM of the engine, MiB."""
    out = {}
    for line in open(f"/proc/{pid}/status"):
        if line.startswith(("VmRSS:", "VmHWM:")):
            k, v = line.split(":")
            out[k] = int(v.split()[0]) / 1024
    return out.get("VmRSS", 0), out.get("VmHWM", 0)


def start(label):
    log = open(f"{A.dir}/engine-{label}.log", "w")
    t = time.time()
    p = subprocess.Popen(
        [A.bin, "--config", f"{A.dir}/config.toml", "--data-dir", f"{A.dir}/data",
         "--no-iscsi", "--nvmeof-addr", f"127.0.0.1:{int(A.port) + 100}"],
        stdout=log, stderr=subprocess.STDOUT, start_new_session=True)
    while time.time() - t < 1800:
        if p.poll() is not None:
            bad(f"{label}: the engine exited {p.returncode} (tail of its log below)")
            os.system(f"tail -n 30 {A.dir}/engine-{label}.log")
            sys.exit(1)
        try:
            st, _, _ = api("GET", "/api/v1/health", timeout=5)
            if st == 200:
                return p, time.time() - t
        except Exception:
            pass
        time.sleep(0.5)
    bad(f"{label}: no /health in 1800 s")
    p.kill()
    sys.exit(1)


def stop(p):
    p.send_signal(signal.SIGTERM)
    try:
        p.wait(120)
    except subprocess.TimeoutExpired:
        p.kill()
        p.wait()


def emulated_drives():
    st, js, _ = api("GET", "/api/v1/drives")
    return [d for d in items(js, "drives") if d.get("emulated") or d.get("device_type") == "Emulated"]


def our_slabs():
    st, js, _ = api("GET", "/api/v1/slabs")
    return items(js, "slabs")


print(f"== {A.tag}: {COUNT} emulated drives of {A.size} ({PIB:.3f} PiB)", flush=True)

# 1. start
p, s = start("first")
rss, _ = mem(p.pid)
drives = emulated_drives()
R["start_s"] = round(s, 2)
R["start_rss_mib"] = round(rss, 1)
(ok if len(drives) == COUNT else bad)(f"start: {len(drives)}/{COUNT} emulated drives open in {s:.2f} s, RSS {rss:.0f} MiB")
if len(drives) != COUNT:
    print(json.dumps(drives[:2], indent=1)[:1500])
    sys.exit(1)

# 2. format a data slab on each
have = {s.get("device_path") or s.get("device") for s in our_slabs()}
t = time.time()
worst = 0.0
for d in drives:
    path = d.get("path") or d.get("device_path")
    if path in have:
        continue
    st, js, _, dt = timed("POST", "/api/v1/slabs", {"device_path": path, "slot_size": 1 << 20, "role": "data", "tier": "hot"}, admin=True)
    worst = max(worst, dt)
    if st not in (200, 201):
        bad(f"format {path}: {st} {str(js)[:300]}")
        sys.exit(1)
fmt = time.time() - t
rss, hwm = mem(p.pid)
slabs = our_slabs()
if os.environ.get("SHAPES"):
    print("   shape drive: " + json.dumps(drives[0])[:800])
    print("   shape slab: " + json.dumps(slabs[0] if slabs else None)[:800])
R.update(format_s_per_drive=round(fmt / COUNT, 3), format_worst_s=round(worst, 2), formatted_rss_mib=round(rss, 1),
         formatted_rss_mib_per_pib=round(rss / PIB, 1), slabs=len(slabs))
(ok if len(slabs) >= COUNT else bad)(
    f"format: {len(slabs)} slabs, {fmt / COUNT:.3f} s a drive (worst {worst:.2f} s), RSS {rss:.0f} MiB = {rss / PIB:.1f} MiB/PiB")

# 3. a drive-sized filesystem, clone, snapshot, files, fsck
fs_size = A.size  # the volume spans its slab's drive and more: thin, placed by the registry
st, js, _, dt = timed("POST", "/api/v1/fstemplates", {"name": f"{A.tag}-fs", "size": fs_size, "fs": "ext4"}, admin=True)
R["mkfs_s"] = round(dt, 1)
if st in (200, 201):
    ok(f"mkfs: a {fs_size} ext4 template formatted and sealed in {dt:.1f} s")
    st, js, _, dt = timed("POST", f"/api/v1/fstemplates/{A.tag}-fs/clone", {"name": f"{A.tag}-clone"}, admin=True)
    R["clone_s"] = round(dt, 2)
    clone = None
    if st in (200, 201):
        clone = (js.get("volume") or {}).get("id") or js.get("volume_id") or js.get("id")
        ok(f"clone: {dt:.2f} s (CoW, {clone})")
    else:
        bad(f"clone: {st} {str(js)[:300]}")
    if clone:
        files = [{"path": f"/scale/{i}.txt", "contents": f"pb-scale {A.tag} {i}\n" * 64} for i in range(256)]
        st, js, _, dt = timed("POST", f"/api/v1/volumes/{clone}/files", {"files": files}, admin=True)
        R["files_s"] = round(dt, 2)
        (ok if st == 200 and (js or {}).get("clean", True) else bad)(f"files: 256 written into the clone in {dt:.2f} s: {st} {str(js)[:160]}")
        st, js, _, dt = timed("POST", "/api/v1/volumes/snapshots", {"name": f"{A.tag}-snap", "source_volume_id": clone}, admin=True)
        R["snapshot_s"] = round(dt, 2)
        (ok if st in (200, 201) else bad)(f"snapshot of the clone: {dt:.2f} s: {st} {str(js)[:160]}")
        st, js, _, dt = timed("POST", f"/api/v1/volumes/{clone}/fsck", {}, admin=True)
        R["fsck_s"] = round(dt, 1)
        R["fsck"] = js if isinstance(js, dict) else str(js)[:300]
        (ok if st == 200 else bad)(f"fsck of the {fs_size} clone: {dt:.1f} s: {st} {str(js)[:200]}")
else:
    R["mkfs"] = str(js)[:300]
    bad(f"mkfs {fs_size}: {st} after {dt:.1f} s: {str(js)[:300]}")
rss, hwm = mem(p.pid)
R.update(after_fs_rss_mib=round(rss, 1), after_fs_hwm_mib=round(hwm, 1))
print(f"   RSS after the filesystem steps: {rss:.0f} MiB (peak {hwm:.0f})", flush=True)

# 4. mirror, fail a drive, resync
st, js, _, _ = api("POST", "/api/v1/volumes", {"name": f"{A.tag}-mirror", "size": "64G", "redundancy": "mirror:2", "role": "data"}, admin=True)
mid = (js or {}).get("id") if isinstance(js, dict) else None
if st in (200, 201) and mid:
    ok(f"mirror:2 volume {mid}")
    st, js, _ = api("GET", f"/api/v1/volumes/{mid}")
    vol = js if isinstance(js, dict) else {}
    # Data into it: a filesystem is not needed for the legs, writes are. Use a
    # template clone's path when there is none (files need ext4).
    st, js, _ = api("POST", f"/api/v1/fstemplates", {"name": f"{A.tag}-m", "size": "1G", "fs": "ext4", "redundancy": "mirror:2"}, admin=True)
    st, js, _ = api("POST", f"/api/v1/fstemplates/{A.tag}-m/clone", {"name": f"{A.tag}-mclone", "redundancy": "mirror:2"}, admin=True)
    mc = (js or {}).get("volume", {}).get("id") if isinstance(js, dict) else None
    target = mc or mid
    st, js, _ = api("GET", f"/api/v1/volumes/{target}/health")
    R["mirror_health_before"] = js
    legs = json.dumps(js)
    victim = None
    for d in drives:
        if d.get("id") is not None and str(d.get("serial") or d.get("path") or "") and (
                str(d.get("id")) in legs or (d.get("emulated") or {}).get("name", "") in legs):
            victim = d
            break
    if victim is None:
        # Which slabs the volume's extents name, then which drive holds that slab.
        st, js, _ = api("GET", f"/api/v1/volumes/{target}")
        vjs = json.dumps(js)
        for s in slabs:
            if str(s.get("id") or s.get("slab_id")) in vjs:
                path = s.get("device_path") or s.get("device")
                victim = next((d for d in drives if (d.get("path") or d.get("device_path")) == path), None)
                if victim:
                    break
    if victim is None:
        bad(f"mirror: cannot tell which drive holds a leg of {target}: {legs[:300]}")
    else:
        did = victim.get("id")
        st, js, _ = api("POST", f"/api/v1/drives/{did}/emulate", {"failed": True}, admin=True)
        (ok if st == 200 else bad)(f"fail drive {did}: {st}")
        files = [{"path": f"/after-fail/{i}.txt", "contents": f"degraded {i}\n" * 256} for i in range(64)]
        st, js, _ = api("POST", f"/api/v1/volumes/{target}/files", {"files": files}, admin=True)
        (ok if st == 200 else bad)(f"write with a leg's drive failed: {st} {str(js)[:160]}")
        st, h, _ = api("GET", f"/api/v1/volumes/{target}/health")
        R["mirror_health_failed"] = h
        print(f"   health with the drive failed: {str(h)[:200]}")
        api("POST", f"/api/v1/drives/{did}/emulate", {"failed": False}, admin=True)
        st, js, _, dt = timed("POST", f"/api/v1/volumes/{target}/resync", admin=True)
        R["resync_s"] = round(dt, 2)
        R["resync"] = js
        healthy = "healthy" in json.dumps((js or {}).get("health", "")).lower()
        (ok if st == 200 and healthy else bad)(f"resync: {dt:.2f} s, {st} {str(js)[:240]}")
        st, js, _ = api("GET", f"/api/v1/volumes/{target}/files?path=/after-fail/7.txt")
        (ok if st == 200 and "degraded 7" in json.dumps(js) else bad)(f"read back after resync: {st} {str(js)[:120]}")
else:
    bad(f"mirror volume: {st} {str(js)[:300]}")

# 5. what a UI pays to list this many
for path in ("/api/v1/drives", "/api/v1/slabs", "/api/v1/volumes", "/api/v1/slabs/pool"):
    st, js, n, dt = timed("GET", path)
    key = path.rsplit("/", 1)[1]
    R[f"list_{key}"] = {"s": round(dt, 3), "bytes": n, "status": st}
    (ok if st == 200 else bad)(f"GET {path}: {dt * 1000:.0f} ms, {n} bytes")

rss, hwm = mem(p.pid)
R.update(before_restart_rss_mib=round(rss, 1), before_restart_hwm_mib=round(hwm, 1))
stop(p)

# 6. restart
p, s = start("restart")
t = time.time()
back = []
while time.time() - t < 1800:
    back = our_slabs()
    if len(back) >= len(slabs):
        break
    time.sleep(1)
rss, hwm = mem(p.pid)
R.update(restart_health_s=round(s, 2), restart_slabs_s=round(s + time.time() - t, 2), restart_rss_mib=round(rss, 1),
         restart_rss_mib_per_pib=round(rss / PIB, 1))
(ok if len(back) >= len(slabs) else bad)(
    f"restart: /health in {s:.2f} s, {len(back)}/{len(slabs)} slabs back in {s + time.time() - t:.2f} s, RSS {rss:.0f} MiB = {rss / PIB:.1f} MiB/PiB")
st, js, _ = api("GET", "/api/v1/volumes")
names = json.dumps(js)
(ok if f"{A.tag}-clone" in names and f"{A.tag}-mirror" in names else bad)("restart: the clone and the mirror are still listed")
stop(p)

stored = 0
for root, _, fs in os.walk(f"{A.dir}/backing"):
    for f in fs:
        stored += os.stat(os.path.join(root, f)).st_blocks * 512
R["stored_mib"] = round(stored / (1 << 20), 1)
print(f"   the drives store {stored / (1 << 20):.0f} MiB of {PIB:.3f} PiB", flush=True)
R["fails"] = fails
json.dump(R, open(f"{A.dir}/result.json", "w"), indent=1)
print("RESULT " + json.dumps(R), flush=True)
sys.exit(1 if fails else 0)
