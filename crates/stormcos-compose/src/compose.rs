//! Edition rootfs assembly (issue #1).
//!
//! The plan (`edition::plan`) is an ordered layer stack: base → driver/* →
//! edition/<name>. At runtime the node's root is a single block device
//! exported via ublk (`root=/dev/ublkb0`), so the stack cannot be a live
//! overlay there — it must be **flattened** at build time into one mountable
//! filesystem. This composer flattens the layers with OCI whiteout semantics
//! (the same `.wh.` / `.wh..wh..opq` rules rspacefs-core honors at runtime,
//! and rspaced-pack preserves in extracted layers) and packs the result as a
//! read-only erofs — the `--rootfs` input to `image-volume`.
//!
//! Layer content is resolved from a layers directory by plan name
//! (`layers/base`, `layers/driver/net-core`, `layers/edition/kubernetes`).
//! A missing base layer is filled with a generated skeleton so the mechanism
//! runs end to end; missing driver/edition layers are reported as skipped,
//! never silently dropped. Real layer content (rhel-kabi base, MOK-signed
//! driver layers, edition binaries) is sourced by the driver-layer pipeline
//! (issue #8) and base-image sourcing, which feed this same flatten.

use std::os::unix::fs::{chown, lchown, symlink, MetadataExt, PermissionsExt};
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::edition::{EditionSpec, LayerKind};
use crate::erofs::build_erofs;

pub const WHITEOUT_PREFIX: &str = ".wh.";
pub const OPAQUE_WHITEOUT: &str = ".wh..wh..opq";

pub struct EditionBuildSpec {
    pub arch: String,
    /// Source of layer directories, resolved by plan name.
    pub layers_dir: PathBuf,
    /// Artifact directory (rootfs image + edition.json land here).
    pub out_dir: PathBuf,
}

#[derive(Debug, Serialize, PartialEq, Eq)]
#[serde(rename_all = "kebab-case")]
pub enum LayerSource {
    /// Content came from the layers directory.
    Provided,
    /// Base layer was generated (no content in the layers directory).
    GeneratedSkeleton,
}

#[derive(Debug, Serialize)]
pub struct ComposedLayer {
    pub name: String,
    pub kind: LayerKind,
    pub source: LayerSource,
}

#[derive(Debug, Serialize)]
pub struct EditionReport {
    pub edition: String,
    pub arch: String,
    pub layers: Vec<ComposedLayer>,
    /// Planned layers with no content (driver/edition layers not built yet).
    pub skipped: Vec<String>,
    pub rootfs_image: PathBuf,
    pub rootfs_bytes: u64,
    /// erofs build mechanism ("native" or container engine).
    pub via: String,
}

/// Compose an edition image: flatten the layer stack into a staging rootfs,
/// then pack it as erofs.
pub fn compose_edition(
    spec: &EditionSpec,
    build: &EditionBuildSpec,
) -> anyhow::Result<EditionReport> {
    let plan = spec.plan();
    std::fs::create_dir_all(&build.out_dir)?;
    let staging = build.out_dir.join("rootfs-staging");
    anyhow::ensure!(
        !staging.exists(),
        "staging {} already exists — remove it or choose a fresh out dir",
        staging.display()
    );
    std::fs::create_dir_all(&staging)?;

    let mut composed = Vec::new();
    let mut skipped = Vec::new();

    for layer in &plan.layers {
        let dir = build.layers_dir.join(&layer.name);
        if dir.is_dir() {
            flatten_layer(&dir, &staging)?;
            composed.push(ComposedLayer {
                name: layer.name.clone(),
                kind: layer.kind,
                source: LayerSource::Provided,
            });
        } else if layer.kind == LayerKind::VerityBase {
            // No base content provided — generate a skeleton so the rootfs is
            // real and bootable-shaped even before base-image sourcing lands.
            generate_base_skeleton(&staging, &plan.edition, &build.arch)?;
            composed.push(ComposedLayer {
                name: layer.name.clone(),
                kind: layer.kind,
                source: LayerSource::GeneratedSkeleton,
            });
        } else {
            skipped.push(layer.name.clone());
            tracing::warn!(
                "skipping layer {}: no content at {}",
                layer.name,
                dir.display()
            );
        }
    }

    // Provenance marker: what this rootfs is and what composed it.
    write_release_marker(&staging, &plan.edition, &build.arch, &composed, &skipped)?;

    let rootfs_image = build
        .out_dir
        .join(format!("rootfs-{}-{}.erofs", plan.edition, build.arch));
    let via = build_erofs(&staging, &rootfs_image)?;
    let rootfs_bytes = std::fs::metadata(&rootfs_image)?.len();

    let report = EditionReport {
        edition: plan.edition,
        arch: build.arch.clone(),
        layers: composed,
        skipped,
        rootfs_image,
        rootfs_bytes,
        via,
    };
    std::fs::write(
        build.out_dir.join("edition.json"),
        serde_json::to_vec_pretty(&report)?,
    )?;
    Ok(report)
}

/// Flatten one layer directory onto `staging` with OCI whiteout semantics.
/// Two passes so marker order within the layer doesn't matter: apply
/// whiteouts (opaque + per-name) first, then copy the real entries.
pub fn flatten_layer(layer_dir: &Path, staging: &Path) -> anyhow::Result<()> {
    apply_whiteouts(layer_dir, layer_dir, staging)?;
    copy_entries(layer_dir, layer_dir, staging)?;
    Ok(())
}

fn apply_whiteouts(root: &Path, dir: &Path, staging: &Path) -> anyhow::Result<()> {
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let path = entry.path();
        let name = entry.file_name();
        let name = name.to_string_lossy();
        let rel_parent = dir.strip_prefix(root).unwrap();

        if name == OPAQUE_WHITEOUT {
            // Opaque: hide everything the lower layers put in this directory.
            let target = staging.join(rel_parent);
            if target.is_dir() {
                for child in std::fs::read_dir(&target)? {
                    remove_any(&child?.path())?;
                }
            }
        } else if let Some(stripped) = name.strip_prefix(WHITEOUT_PREFIX) {
            remove_any(&staging.join(rel_parent).join(stripped))?;
        } else if entry.file_type()?.is_dir() {
            apply_whiteouts(root, &path, staging)?;
        }
    }
    Ok(())
}

fn copy_entries(root: &Path, dir: &Path, staging: &Path) -> anyhow::Result<()> {
    for entry in std::fs::read_dir(dir)? {
        let entry = entry?;
        let name = entry.file_name();
        if name.to_string_lossy().starts_with(WHITEOUT_PREFIX) {
            continue; // markers handled in apply_whiteouts
        }
        let path = entry.path();
        let rel = path.strip_prefix(root).unwrap();
        let dest = staging.join(rel);
        let ft = entry.file_type()?;
        // Source metadata of the entry itself (not its symlink target) — we must
        // preserve uid/gid and mode, or the erofs bakes everything root:root with
        // default dir modes. That silently breaks any non-root-owned path (e.g.
        // storm's ~/.ssh/authorized_keys, which sshd opens as the user; a
        // root-owned copy is unreadable and pubkey auth fails).
        let meta = std::fs::symlink_metadata(&path)?;
        if ft.is_dir() {
            std::fs::create_dir_all(&dest)?;
            copy_entries(root, &path, staging)?;
            preserve_ownership_mode(&dest, &meta, false)?;
        } else if ft.is_symlink() {
            let link = std::fs::read_link(&path)?;
            let _ = std::fs::remove_file(&dest);
            symlink(&link, &dest)?;
            preserve_ownership_mode(&dest, &meta, true)?;
        } else {
            if let Some(parent) = dest.parent() {
                std::fs::create_dir_all(parent)?;
            }
            let _ = std::fs::remove_file(&dest);
            std::fs::copy(&path, &dest)?;
            preserve_ownership_mode(&dest, &meta, false)?;
        }
    }
    Ok(())
}

/// Carry the source entry's uid/gid and mode onto the staged copy. `std::fs::copy`
/// keeps mode bits but not ownership, and `create_dir_all` keeps neither — so the
/// flattened tree would otherwise be entirely root:root with umask dir modes.
/// `is_symlink` uses lchown and skips mode (symlink perms are not meaningful).
fn preserve_ownership_mode(
    dest: &Path,
    meta: &std::fs::Metadata,
    is_symlink: bool,
) -> anyhow::Result<()> {
    let (uid, gid) = (meta.uid(), meta.gid());
    if is_symlink {
        lchown(dest, Some(uid), Some(gid))?;
    } else {
        chown(dest, Some(uid), Some(gid))?;
        std::fs::set_permissions(dest, std::fs::Permissions::from_mode(meta.mode()))?;
    }
    Ok(())
}

fn remove_any(path: &Path) -> anyhow::Result<()> {
    match std::fs::symlink_metadata(path) {
        Ok(md) if md.is_dir() => std::fs::remove_dir_all(path)?,
        Ok(_) => std::fs::remove_file(path)?,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
        Err(e) => return Err(e.into()),
    }
    Ok(())
}

/// Minimal but real base tree: standard FHS dirs + os-release, so the
/// composed rootfs is bootable-shaped before real base-image sourcing.
pub fn generate_base_skeleton(staging: &Path, edition: &str, arch: &str) -> anyhow::Result<()> {
    for d in [
        "etc",
        "usr/bin",
        "usr/lib",
        "usr/sbin",
        "var/lib/stormblock",
        "var/log",
        "run",
        "proc",
        "sys",
        "dev",
        "tmp",
        "root",
    ] {
        std::fs::create_dir_all(staging.join(d))?;
    }
    std::fs::write(
        staging.join("etc/os-release"),
        format!(
            "NAME=\"Storm CoreOS\"\nID=stormcos\nVERSION=\"0.1.0-dev\"\n\
             VARIANT=\"{edition}\"\nVARIANT_ID={edition}\nARCHITECTURE={arch}\n"
        ),
    )?;
    std::fs::write(
        staging.join("etc/stormcos-base"),
        "storm-native base skeleton (issue #1 placeholder; real rhel-kabi base pending)\n",
    )?;
    Ok(())
}

fn write_release_marker(
    staging: &Path,
    edition: &str,
    arch: &str,
    composed: &[ComposedLayer],
    skipped: &[String],
) -> anyhow::Result<()> {
    let mut body = format!("edition={edition}\narch={arch}\n");
    for l in composed {
        body.push_str(&format!("layer={} ({:?})\n", l.name, l.source));
    }
    for s in skipped {
        body.push_str(&format!("skipped={s}\n"));
    }
    std::fs::create_dir_all(staging.join("etc"))?;
    std::fs::write(staging.join("etc/stormcos-release"), body)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn write(p: &Path, rel: &str, body: &str) {
        let f = p.join(rel);
        std::fs::create_dir_all(f.parent().unwrap()).unwrap();
        std::fs::write(f, body).unwrap();
    }

    #[test]
    fn flatten_overrides_and_whiteouts() {
        let tmp = tempfile::tempdir().unwrap();
        let base = tmp.path().join("base");
        let upper = tmp.path().join("upper");
        let staging = tmp.path().join("staging");
        std::fs::create_dir_all(&staging).unwrap();

        // base: two files + a dir with a file
        write(&base, "etc/a", "base-a");
        write(&base, "etc/b", "base-b");
        write(&base, "usr/keep", "keep");
        // upper: override a, delete b (whiteout), add c
        write(&upper, "etc/a", "upper-a");
        write(&upper, "etc/.wh.b", "");
        write(&upper, "etc/c", "upper-c");

        flatten_layer(&base, &staging).unwrap();
        flatten_layer(&upper, &staging).unwrap();

        assert_eq!(
            std::fs::read_to_string(staging.join("etc/a")).unwrap(),
            "upper-a"
        );
        assert!(!staging.join("etc/b").exists(), "b whited out");
        assert_eq!(
            std::fs::read_to_string(staging.join("etc/c")).unwrap(),
            "upper-c"
        );
        assert_eq!(
            std::fs::read_to_string(staging.join("usr/keep")).unwrap(),
            "keep"
        );
    }

    #[test]
    fn opaque_whiteout_clears_lower_dir() {
        let tmp = tempfile::tempdir().unwrap();
        let base = tmp.path().join("base");
        let upper = tmp.path().join("upper");
        let staging = tmp.path().join("staging");
        std::fs::create_dir_all(&staging).unwrap();

        write(&base, "opt/old1", "1");
        write(&base, "opt/old2", "2");
        // upper marks opt/ opaque and adds a fresh file
        write(&upper, "opt/.wh..wh..opq", "");
        write(&upper, "opt/new", "new");

        flatten_layer(&base, &staging).unwrap();
        flatten_layer(&upper, &staging).unwrap();

        assert!(!staging.join("opt/old1").exists(), "opaque hides lower");
        assert!(!staging.join("opt/old2").exists(), "opaque hides lower");
        assert_eq!(
            std::fs::read_to_string(staging.join("opt/new")).unwrap(),
            "new"
        );
    }

    #[test]
    fn base_skeleton_has_os_release() {
        let tmp = tempfile::tempdir().unwrap();
        let staging = tmp.path().join("s");
        std::fs::create_dir_all(&staging).unwrap();
        generate_base_skeleton(&staging, "kubernetes", "x86_64").unwrap();
        let osr = std::fs::read_to_string(staging.join("etc/os-release")).unwrap();
        assert!(osr.contains("ID=stormcos"));
        assert!(osr.contains("VARIANT_ID=kubernetes"));
        assert!(staging.join("var/lib/stormblock").is_dir());
    }
}
