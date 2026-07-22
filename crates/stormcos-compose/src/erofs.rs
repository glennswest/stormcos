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

/// mkfs.erofs flags: lz4hc keeps node-side reads cheap; -T0 makes output
/// reproducible (all timestamps to epoch 0). We do NOT pass --all-root: the
/// base layer is built by `dnf --installroot` with meaningful ownership (storm
/// uid 1000, system users), and the flatten preserves it. Forcing everything to
/// root breaks any non-root-owned path — e.g. storm's ~/.ssh/authorized_keys,
/// which sshd opens as the user, so a root-owned copy fails pubkey auth.
const MKFS_ARGS: &[&str] = &["-zlz4hc", "-T0"];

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

/// The image's own SELinux file_contexts, if it ships a policy.
///
/// Labels MUST be applied by mkfs.erofs (--file-contexts) rather than by
/// relabelling the staging tree with setfiles first. Writing a
/// `security.selinux` xattr goes through the BUILD HOST's kernel, which rejects
/// any context its own loaded policy doesn't know (EINVAL) — and the host is a
/// different distro from the image, so labelling a Rocky image on a Fedora host
/// simply cannot work that way. mkfs.erofs writes the labels straight into the
/// image, so the host kernel is never involved (#14).
fn file_contexts(src_dir: &Path) -> Option<std::path::PathBuf> {
    let fc = src_dir.join("etc/selinux/targeted/contexts/files/file_contexts");
    fc.is_file().then_some(fc)
}

fn run_native(src_dir: &Path, out_img: &Path) -> anyhow::Result<()> {
    let mut cmd = Command::new("mkfs.erofs");
    cmd.args(MKFS_ARGS);
    if let Some(fc) = file_contexts(src_dir) {
        tracing::info!("applying SELinux labels from {}", fc.display());
        cmd.arg(format!("--file-contexts={}", fc.display()));
    } else {
        tracing::warn!("no SELinux file_contexts in the rootfs — image will be unlabelled (#14)");
    }
    run(cmd.arg(out_img).arg(src_dir))?;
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
    // Same SELinux labelling as the native path, with the in-container path.
    let fc_arg = file_contexts(src_dir)
        .map(|_| " --file-contexts=/in/etc/selinux/targeted/contexts/files/file_contexts".to_string())
        .unwrap_or_default();
    let mkfs = format!(
        "mkfs.erofs {}{fc_arg} /out/{out_name} /in && fsck.erofs /out/{out_name}",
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
