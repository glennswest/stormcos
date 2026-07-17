//! Shared erofs image builder: turn a directory tree into a read-only,
//! fsck-verified erofs filesystem image.
//!
//! Used by both the image-store packer (`packstore`) and the edition rootfs
//! composer (`compose`). erofs because both outputs are read-only on the
//! node: indexed, mount-in-place, transparent per-page decompression — no
//! unpack step ever runs on a node. Runs `mkfs.erofs` natively when present
//! (Linux CI / dev box) and falls back to podman/docker with
//! `containers/store-packer` otherwise (macOS builds).

use std::path::Path;
use std::process::Command;

/// mkfs.erofs flags: lz4hc keeps node-side reads cheap; -T0 + --all-root
/// make output reproducible and node-correct (files are served as root;
/// build-machine uids are an artifact of extraction, not content).
const MKFS_ARGS: &[&str] = &["-zlz4hc", "-T0", "--all-root"];

/// Build `out_img` (erofs) from the directory `src_dir` and fsck-verify it.
/// Returns the mechanism used ("native" or the container engine name).
/// Refuses to overwrite an existing image.
pub fn build_erofs(src_dir: &Path, out_img: &Path) -> anyhow::Result<String> {
    anyhow::ensure!(src_dir.is_dir(), "{} is not a directory", src_dir.display());
    anyhow::ensure!(
        !out_img.exists(),
        "refusing to overwrite {}",
        out_img.display()
    );
    if let Some(parent) = out_img.parent() {
        std::fs::create_dir_all(parent)?;
    }

    if have("mkfs.erofs") {
        run_native(src_dir, out_img)?;
        Ok("native".to_string())
    } else if let Some(engine) = ["podman", "docker"].into_iter().find(|e| have(e)) {
        run_containerized(engine, src_dir, out_img)?;
        Ok(engine.to_string())
    } else {
        anyhow::bail!(
            "mkfs.erofs not found and no container engine (podman/docker) available; \
             install erofs-utils or a container engine"
        )
    }
}

fn run_native(src_dir: &Path, out_img: &Path) -> anyhow::Result<()> {
    run(Command::new("mkfs.erofs")
        .args(MKFS_ARGS)
        .arg(out_img)
        .arg(src_dir))?;
    run(Command::new("fsck.erofs").arg(out_img))
}

fn run_containerized(engine: &str, src_dir: &Path, out_img: &Path) -> anyhow::Result<()> {
    let containerfile_dir =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../containers/store-packer");
    let tag = "localhost/stormcos-store-packer";
    run(Command::new(engine)
        .args(["build", "-q", "-t", tag])
        .arg(&containerfile_dir))?;

    // mkfs and fsck run in one shot so a bad image never survives the command.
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
        .arg(format!("-v={}:/in:ro", abs(src_dir)?))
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
    let canon = p
        .canonicalize()
        .map_err(|e| anyhow::anyhow!("canonicalize {}: {e}", p.display()))?;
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
