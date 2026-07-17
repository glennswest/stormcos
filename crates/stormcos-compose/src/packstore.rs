//! Pack an image-store root into the erofs image the release artifact
//! embeds (`image-volume --image-store`).
//!
//! The store root is a plain directory tree (extracted layer dirs, blobs,
//! provenance — see `imagestore`). Nodes must mount it, not unpack it, so
//! it ships as erofs: read-only, indexed, transparent per-page
//! decompression. mkfs.erofs runs natively when present (Linux CI /
//! dev container) and falls back to podman/docker with
//! `containers/store-packer` otherwise (macOS builds). The result is
//! fsck.erofs-verified in the same environment that built it.

use std::path::{Path, PathBuf};
use std::process::Command;

use serde::Serialize;

/// mkfs.erofs flags: lz4hc keeps node-side reads cheap; -T0 + --all-root
/// make output reproducible and node-correct (store files are served as
/// root; build-machine uids are an artifact of extraction, not content).
const MKFS_ARGS: &[&str] = &["-zlz4hc", "-T0", "--all-root"];

#[derive(Debug, Serialize)]
pub struct PackStoreReport {
    pub store_root: PathBuf,
    pub image: PathBuf,
    pub image_bytes: u64,
    /// "native" or the container command used.
    pub via: String,
}

pub fn pack_store(store_root: &Path, out_img: &Path) -> anyhow::Result<PackStoreReport> {
    anyhow::ensure!(
        store_root.join("image-store.json").is_file(),
        "{} is not an image-store root (no image-store.json — run `image-store` first)",
        store_root.display()
    );
    anyhow::ensure!(
        !out_img.exists(),
        "refusing to overwrite {}",
        out_img.display()
    );
    if let Some(parent) = out_img.parent() {
        std::fs::create_dir_all(parent)?;
    }

    let via = if have("mkfs.erofs") {
        run_native(store_root, out_img)?;
        "native".to_string()
    } else if let Some(engine) = ["podman", "docker"].into_iter().find(|e| have(e)) {
        run_containerized(engine, store_root, out_img)?;
        engine.to_string()
    } else {
        anyhow::bail!(
            "mkfs.erofs not found and no container engine (podman/docker) available; \
             install erofs-utils or a container engine"
        );
    };

    let image_bytes = std::fs::metadata(out_img)?.len();
    Ok(PackStoreReport {
        store_root: store_root.to_path_buf(),
        image: out_img.to_path_buf(),
        image_bytes,
        via,
    })
}

fn run_native(store_root: &Path, out_img: &Path) -> anyhow::Result<()> {
    run(Command::new("mkfs.erofs")
        .args(MKFS_ARGS)
        .arg(out_img)
        .arg(store_root))?;
    run(Command::new("fsck.erofs").arg(out_img))
}

fn run_containerized(engine: &str, store_root: &Path, out_img: &Path) -> anyhow::Result<()> {
    let containerfile_dir =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../containers/store-packer");
    let tag = "localhost/stormcos-store-packer";
    run(Command::new(engine)
        .args(["build", "-q", "-t", tag])
        .arg(&containerfile_dir))?;

    // The image lands in the out dir mount; mkfs and fsck run in one shot so
    // a bad image never survives the command.
    let out_dir = out_img.parent().unwrap_or(Path::new("."));
    let out_name = out_img
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| anyhow::anyhow!("bad output path {}", out_img.display()))?;
    let mkfs = format!(
        "mkfs.erofs {} /out/{out_name} /in && fsck.erofs /out/{out_name}",
        MKFS_ARGS.join(" ")
    );
    run(Command::new(engine)
        .args(["run", "--rm"])
        .arg(format!("-v={}:/in:ro", abs(store_root)?))
        .arg(format!("-v={}:/out", abs(out_dir)?))
        .args([tag, "sh", "-c", &mkfs]))
}

fn have(cmd: &str) -> bool {
    Command::new(cmd)
        .arg("--version")
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}

fn abs(p: &Path) -> anyhow::Result<String> {
    let canon = p.canonicalize()?;
    canon
        .to_str()
        .map(str::to_string)
        .ok_or_else(|| anyhow::anyhow!("non-UTF8 path {}", canon.display()))
}

fn run(cmd: &mut Command) -> anyhow::Result<()> {
    tracing::info!("running {cmd:?}");
    let status = cmd
        .status()
        .map_err(|e| anyhow::anyhow!("spawning {cmd:?}: {e}"))?;
    anyhow::ensure!(status.success(), "{cmd:?} failed: {status}");
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rejects_non_store_dir() {
        let dir = tempfile::tempdir().unwrap();
        let err = pack_store(dir.path(), &dir.path().join("store.img")).unwrap_err();
        assert!(err.to_string().contains("image-store.json"));
    }

    #[test]
    fn refuses_to_overwrite() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("image-store.json"), b"{}").unwrap();
        let out = dir.path().join("store.img");
        std::fs::write(&out, b"existing").unwrap();
        let err = pack_store(dir.path(), &out).unwrap_err();
        assert!(err.to_string().contains("refusing to overwrite"));
    }
}
