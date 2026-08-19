# Changelog

## [Unreleased]

### 2026-08-19
- **docs:** Rewrite `README.md` to document the **verified current state** of the
  built artifact rather than the target design. Findings from mounting release
  `stormcos-2026-08-19-a0791bd4` (qemu-nbd over a COW overlay, stormblock slab
  opened with `boot-local`, erofs root enumerated):
  - Image is Rocky 10.2 + CRI-O + `kubelet`/`kube-proxy`/`cadvisor` only.
  - Preloaded image store is unreachable — never mounted (no `.mount` unit, no
    fstab entry; `stormcos-relabel-var.service` orders `Before=` a mount unit
    absent from the image) **and** not in containers-storage format.
  - Control-plane static pods reference `ghcr.io/glennswest/*:latest` images
    that are not in the store, against a no-pulls-at-boot design.
  - No dm-verity, no cosign; `bash`/`sh` present.
  - ~20 declared components absent: rspacefs, rspace-registry, stormblock,
    stormfs, stormfork-host, stormvisor-shim, cloud-hypervisor, firecracker,
    criu, stormblock-csi, stormblock-operator, rspacefs-csi, ironprom.
  - Root cause: `stormcos_builder` composes from frozen staged inputs; only the
    two components with `[components.harvest]` blocks track their sources.
- **docs:** Record the stormblock pivot in `README.md` — stormblock-registry's
  CoW image semantics retire rspacefs; stormblock becomes the single substrate
  for root, image content and PVCs; stormboot grows into the node runtime
  (containers + two microVM types) as the launcher half of a Rust CRI-O
  replacement; new image build tooling. Open: the systemd model and SIOV support.
- **docs:** Flag `docs/ARCHITECTURE.md` and `editions/kubernetes.toml` as
  pre-pivot and stale; the README is now the observed truth where they disagree.
