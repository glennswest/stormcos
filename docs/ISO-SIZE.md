# What a release ISO weighs (#817)

Measured 2026-11-06 from the sealed volumes on forge. Every number here is read
from real bytes unless it says **estimate**. To run it again, see
[Reproducing it](#reproducing-it).

## The answer

| | today (stormdist 0.4.0, no compression) | zstd -3 per chunk | after the savings below (**estimate**) |
|---|---:|---:|---:|
| Full ISO, both flavours, 12.58 | **3.22 GiB** real file | **0.96 GiB** (982 MiB, model) | **0.67 GiB** (about 690 MiB) |
| Same, with the boot payload | 3.29 GiB (model; stormdist#10 not built) | included above | included above |
| One-service z-stream, 12.58 → 12.58.3 | **25.0 MiB** real file | **9.7 MiB** (model) | about 5 MiB |
| 12.58 → 12.58.5 (two services + ESP) | **60.1 MiB** real file | **23.1 MiB** (model) | about 13 MiB |
| Release train, 12.58 → 12.61 (22 volumes, a new kernel) | **743 MiB** real file | **384 MiB** (model) | not estimated |

"Real file" is `stormdist make` or `diff` on a build VM (jobs 2cfe2c8b1a and
fb451c419a), each ISO then checked with `verify`; the full ISO's `install` also
rebuilt both flavours with every device hash matching. All 121 volumes matched
the digest recorded at their seal. "Model" counts the same chunks and compresses
each on its own, which stormdist does not do yet. The model agrees with the real
files: 3288 MiB of chunks against a 3292.8 MiB ISO, so the ISO format itself
costs 4 to 5 MiB. Whole-file `zstd -3` of the 2974 MiB ISO gives 938 MiB, against
936 MiB per chunk for the same chunks, so per-chunk compression loses nothing.

Targets: **a full ISO under 1 GiB as soon as chunks are compressed, 0.7 GiB
after the trims; a one-service z-stream at 10 MiB, then 5 MiB.**

The sizes in the compose log are logical. 12.58 has a 48 GiB disk, a 7.4 GiB
`system1` pallet and 22 GiB of member volumes across both flavours; 3.8 GiB of
that is mapped and 2.1 GiB is unique non-zero data.

## How the pool adds up (12.58, both flavours + boot, MiB)

| | chunks | raw | zstd -3 |
|---|---:|---:|---:|
| Sum of every member's virtual size | | 22163 | |
| Sum of every member's mapped extents | | 3892 | |
| Whole-device ranges, 4 MiB (what stormcentral's recipe writes today) | 842 | 3362 | 982 (zstd -19: 859) |
| Allocated ranges, 4 MiB (once stormblock#442 exports them) | 871 | 3042 | 1002 |
| Device-aligned 1 MiB | 2708 | 2708 | 981 |
| Device-aligned 256 KiB | 9974 | 2494 | 998 |
| Device-aligned 64 KiB | 38392 | 2400 | 1016 |
| Device-aligned 4 KiB | 550486 | 2150 | not measured |

Per flavour, goldens only, whole-device: cilium 3228 raw and 899 zstd, flowsdn
2336 raw and 637 zstd. A second flavour in the same ISO costs 60 MiB raw on top
of cilium, 16 MiB compressed. The cilium images are the expensive part: 952 MiB
raw, 279 MiB compressed, carried by that flavour only.

Three findings change the plan the issue started from:

- **Compression is the whole game.** It takes two thirds off the ISO alone.
- **Blanks cost nothing once compressed:** the 49 blank filesystems are 316 MiB
  raw in allocated ranges (549 MiB whole-device) and **0.1 MiB** compressed. With
  compression, not shipping them saves nothing on the ISO. stormcos#36 stands on
  its own reasons.
- **Finer chunks do not pay.** 4 KiB dedup removes another 900 MiB raw, but
  compression already gets more than that, and small chunks compress worse: 64 KiB
  ends larger than 4 MiB, and 1 MiB wins 21 MiB for three times the chunks. The
  same file in two images rarely lines up with a 4 MiB chunk grid, so chunk dedup
  does not catch `stormd`; sharing has to happen in the images.

Allocation maps (stormblock#442) take 320 MiB off the raw ISO but add 20 MiB
compressed, because chunks cut at range starts compress slightly worse. They save
reading time, and `make` took 13 s against 23 s, but they are not a size saving
once chunks are compressed.

## Where the bytes are: the top 20

Largest first by mapped MiB, blanks left out (below).

| # | member | virtual | mapped | zstd -3 | what is in it (MiB) |
|---|---|---:|---:|---:|---|
| 1 | cilium | 1048 | 719 | 226 | cilium-agent 128, clang + llc 119, cilium-envoy 98, cilium-dbg 94, hubble CLI 71, Debian base |
| 2 | fedora | 512 | 419 | 124 | usr/lib64 and usr/bin 115, stormblock + sbregistry + stormdrive + sc copies 65, locale 46, mstflint 45, python 44 |
| 3 | modules | 259 | 215 | 147 | firmware 58, .ko.xz 63, vmlinuz 18, System.map 12, kheaders 5 |
| 4 | cni-bin | 256 | 130 | 53 | 18 static Go plugins, unstripped at 12.58 (stripped since #825) |
| 5 | cilium-operator | 256 | 125 | 32 | cilium-operator-generic 116 (upstream, already stripped) |
| 6 | qemu | 160 | 98 | 29 | qemu-system 25, shared libraries 50, firmware 7 |
| 7 | snapshot-controller | 256 | 97 | 35 | one binary 89, of which symbols + debug 27 (upstream) |
| 8 | hubble-relay | 256 | 83 | 21 | hubble-relay 69, Debian base |
| 9 | rustkube-apiserver | 112 | 71 | 24 | kube-apiserver 18, stormcert 17, stormd 12, stormcert-agent 8 |
| 10 | rustkube-node | 96 | 56 | 18 | kubelet 26, stormd 12, kube-proxy 7 |
| 11 | initramfs | 50 | 49 | 48 | the initramfs (boot payload, already compressed) |
| 12 | fastetcd | 96 | 47 | 15 | fastetcd 18, stormd 12, ctl 5, migrate 3 |
| 13 | flowsdn | 96 | 47 | 17 | agent 11, stormd 12, three real copies of libcrypto + libssl at 12.58 (one since #825) |
| 14 | stormipmi | 64 | 36 | 12 | stormipmi 20, stormd 12 |
| 15 | stormblock | 80 | 35 | 12 | the engine 27 (no stormd) |
| 16 | stormupdate | 64 | 34 | 11 | stormupdate 18, stormd 12 |
| 17 | rustkube-controller-manager | 96 | 32 | 9 | controller-manager 12, stormd 12 |
| 18 | nfsop | 32 | 31 | 11 | nfsop 16, stormd 12 |
| 19 | vmimages | 32 | 31 | 11 | vmimages 16, stormd 12 |
| 20 | rustkube-scheduler | 96 | 30 | 9 | scheduler 9, stormd 12 |

Blanks by mapped size: `kubelet-data` and `registry-data` 141 each (4 GiB
filesystems), `fastetcd-backup` and `pod-logs` 104, `fastetcd-data` and the 1 GiB
PVC blank 54, the 256 MiB PVC blank 35, and 42 small ones of 1 to 10. All of it is
empty filesystem metadata, mostly zeros.

**The same file in several images:** 382 MiB of extra copies across images, 259
MiB of it one file: `stormd`, byte-identical in 23 images (11.8 MiB, 4.9 MiB
compressed). Then `fedora`'s copies of `stormblock` (28), `sbregistry` (19) and
`stormdrive` (10), which are byte-identical to the service images' own. The boot
blob's `vmlinuz` is also byte-identical to the one in `modules`.

**Debug and symbols:** 123 MiB of ELF sections `strip` would remove, 46 MiB of it
debug info. Every byte measured from the section tables.

## The savings, ranked

By what comes off a compressed full ISO. Raw is the same change on an uncompressed
one. Sizes of files are measured. The bytes that leave the ISO after an image is
rebuilt with the change are an **estimate**, because the filesystem layout moves;
item 1 and the rows marked "none" are measured on the pool directly.

| # | saving | raw MiB | zstd MiB | owner | issue |
|---|---|---:|---:|---|---|
| 1 | zstd per chunk, hash over the uncompressed bytes so dedup holds | 2040 | (the column itself) | stormdist | stormdist#13 |
| 1a | the same at level 19, for published ISOs (measured whole-device) | | 123 more | stormdist | same |
| 2 | one `stormd`, not 23 copies | 259 | 107 | stormcos + stormcentral's image builder | stormcos#822 |
| 3 | trim `fedora`: service binaries 65/27.5, locale 46/12, python 44/11, docs 15/8, mstflint 45/8, rpmdb + dnf 19/6, hwdata 10/2 | 244 | 75 | stormcos | stormcos#823 |
| 4 | cilium image: `cilium-dbg` 94/25.5, `hubble` CLI 71/19; `clang` + `llc` 119/50 only if BPF is prebuilt, so not counted | 165 | 45 | stormcos-cilium | stormcos-cilium#49 |
| 5 | prune `modules`: `vmlinuz` 18/18, firmware for hardware we can't have 15/15, kheaders 5/5, System.map 12/2, iio + touchscreen + gadget + dsa + can 4/4 | 54 | 44 | stormcos | stormcos#824 |
| 6 | strip `cni-bin` (static upstream Go plugins, debug info in) | 30 | 26 | stormcos | stormcos#825 (done; the saving is an estimate until a release is measured) |
| 7 | strip our own Rust binaries (symbols only; costs panic backtraces their names) | 57 | 13 | each repo's `dist` profile, or the image builders | stormcentral#1239 |
| 8 | `flowsdn`'s three real copies of libcrypto + libssl | 13 | 5 | stormcos | with stormcos#825 |
| — | no blanks | 316 | none (0.1) | stormcos#36 | no new issue |
| — | allocation maps | 320 | none (+20) | stormblock#442 | no new issue |
| — | finer chunks | | none | | not worth doing |
| — | strip the pinned upstream images (`snapshot-controller` 27/18) | 27 | 18 | | not ours: pinned by digest |

Items 2 to 8 add up to 315 MiB of the 1002 MiB compressed pool, which gives the
**estimate** of about 690 MiB in the first table. Level 19 would bring about 12 %
more (measured on the whole-device pool).

A z-stream today carries `stormd` again: 12.58.3's `stormdrive` has a different
`stormd` from 12.58's, so 4.9 of its 9.7 MiB compressed is a binary nobody meant to
change. Item 2 fixes that too, which is where the 5 MiB target comes from.

## Reproducing it

`tools/isosize/measure.py` reads sealed volumes from forge's engine, read-only
(`/volumes/{id}/legs`, `/volumes/{id}/content` by Range). `members.json` is what
stormcentral's release records named.

```
python3 tools/isosize/measure.py export 12.58 12.58.3 12.58.4 12.58.5 12.61 > tools/isosize/members.json
for s in fetch chunks files report; do python3 tools/isosize/measure.py $s tools/isosize/members.json; done
python3 tools/isosize/measure.py savings tools/isosize/members.json 12.58
sc-build tools/isosize/real-iso.sh     # real ISOs on a build VM, signed with a key thrown away with the job
```

About 5.5 GiB of cache in `tmp/isosize`. These ISOs are measured and deleted, never
published.

**#824 (2026-11-20):** the firmware, module groups, kheaders and System.map listed above are out of the modules golden. Firmware and modules go to misc; System.map stays only in kernel-rpms. vmlinuz's second copy stays until stormcentral#1572 makes the vmlinuz blob from kernel-rpms. The saving is still an estimate until a release carrying it is measured.

**#824 (2026-11-23):** vmlinuz's second copy (18 MiB) is out of the modules golden too. stormcentral#1572 (fe4af69) makes the release's vmlinuz blob from the kernel-rpms golden of the same n-v-r, and refuses a release with none.
