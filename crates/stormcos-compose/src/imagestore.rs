//! Image-store builder: pull the edition's pinned container images and pack
//! them store-native (rspaced-pack): digest-verified blobs, extracted
//! rspacefs layer dirs, verity manifests, provenance chain. The resulting
//! store root is what a "pulled image ready for immediate use" looks like on
//! disk — the same form rspace_registry serves and CRI-O mounts.
//!
//! Turning the store root into a filesystem image for `image-volume
//! --image-store` (mkfs.erofs over the directory) is a Linux dev-container
//! step; this builder produces the directory + manifest portably.

use std::path::{Path, PathBuf};

use rspaced_oci::{Client, Reference, load_docker_config};
use rspaced_pack::pack_image;
use serde::Serialize;

use crate::edition::{ComponentKind, EditionSpec};

/// Registry credentials for the preload pull, in the order a container tool
/// would look: an explicit pull secret, then podman's, then docker's.
///
/// Several images we pin are private (ghcr network-operator, rustkube-*,
/// ironprom), and an anonymous client simply 404s on them — indistinguishable
/// from "tag does not exist". Without this the store silently builds without
/// them and the node has no image to run at boot.
fn registry_auths() -> std::collections::HashMap<String, (String, String)> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Ok(p) = std::env::var("STORMCOS_PULL_SECRET") {
        candidates.push(PathBuf::from(p));
    }
    if let Ok(rt) = std::env::var("XDG_RUNTIME_DIR") {
        candidates.push(PathBuf::from(rt).join("containers/auth.json"));
    }
    // podman's runtime paths for root, spelled out: the builder runs as a
    // systemd service with no XDG_RUNTIME_DIR, so an interactive
    // `podman login` is only findable via the well-known uid-0 paths.
    candidates.push(PathBuf::from("/run/containers/0/auth.json"));
    candidates.push(PathBuf::from("/run/user/0/containers/auth.json"));
    if let Ok(home) = std::env::var("HOME") {
        candidates.push(PathBuf::from(&home).join(".config/containers/auth.json"));
        candidates.push(PathBuf::from(&home).join(".docker/config.json"));
    }
    for p in candidates {
        if !p.is_file() {
            continue;
        }
        match load_docker_config(&p) {
            Ok(a) if !a.is_empty() => {
                tracing::info!("registry credentials: {} ({} entries)", p.display(), a.len());
                return a;
            }
            Ok(_) => {}
            Err(e) => tracing::warn!("ignoring {}: {e}", p.display()),
        }
    }
    tracing::warn!(
        "no registry credentials found — private images will fail to preload \
         (set STORMCOS_PULL_SECRET, or `podman login ghcr.io`)"
    );
    Default::default()
}

/// The first existing registry auth file, for tools that take `--authfile`
/// (skopeo). Same candidate order as [`registry_auths`].
fn auth_file() -> Option<PathBuf> {
    let mut candidates: Vec<PathBuf> = Vec::new();
    if let Ok(p) = std::env::var("STORMCOS_PULL_SECRET") {
        candidates.push(PathBuf::from(p));
    }
    if let Ok(rt) = std::env::var("XDG_RUNTIME_DIR") {
        candidates.push(PathBuf::from(rt).join("containers/auth.json"));
    }
    candidates.push(PathBuf::from("/run/containers/0/auth.json"));
    candidates.push(PathBuf::from("/run/user/0/containers/auth.json"));
    if let Ok(home) = std::env::var("HOME") {
        candidates.push(PathBuf::from(&home).join(".config/containers/auth.json"));
        candidates.push(PathBuf::from(&home).join(".docker/config.json"));
    }
    candidates.into_iter().find(|p| p.is_file())
}

/// Build a **containers-storage** overlay store (the format CRI-O reads via
/// `additionalimagestores`), using skopeo to copy each pinned image in. This is
/// the crate format a node actually consumes — as opposed to the rspaced-pack
/// layout, which CRI-O cannot read (stormcos#18).
///
/// `out_dir` becomes the store root: `overlay/` (layer content), plus
/// `overlay-images/images.json` (what `crictl images` lists) and
/// `overlay-layers/`. It is packed into the erofs and mounted read-only.
/// Rewrite a source image reference to a `localhost/…` runtime ref for the
/// preloaded store: strip the source registry host so a booted node never
/// contacts an external registry — the image is embedded (OpenShift-shape). The
/// repo path + tag/digest are preserved. The static-pod manifests must reference
/// this same local form (see `build-edition-layer.sh`).
///   ghcr.io/glennswest/rustkube-apiserver:latest -> localhost/glennswest/rustkube-apiserver:latest
///   registry.k8s.io/pause:3.10                   -> localhost/pause:3.10
///   fastetcd:v0.5.2 (no registry)                -> localhost/fastetcd:v0.5.2
pub fn local_ref(source: &str) -> String {
    let rest = match source.split_once('/') {
        // A leading segment with a '.'/':' (or "localhost") is a registry host.
        Some((host, r)) if host.contains('.') || host.contains(':') || host == "localhost" => r,
        _ => source,
    };
    format!("localhost/{rest}")
}

pub async fn build_containers_store(
    spec: ImageStoreSpec,
    skipped: Vec<String>,
) -> anyhow::Result<ImageStoreReport> {
    anyhow::ensure!(!spec.images.is_empty(), "no pinned images to preload");
    std::fs::create_dir_all(&spec.out_dir)?;
    // skopeo needs a writable runroot for locks; keep it out of the store so it
    // is not packed into the erofs.
    let runroot = spec
        .out_dir
        .parent()
        .unwrap_or(std::path::Path::new("/tmp"))
        .join(format!(
            "{}-runroot",
            spec.out_dir.file_name().and_then(|n| n.to_str()).unwrap_or("store")
        ));
    std::fs::create_dir_all(&runroot)?;

    let authfile = auth_file();
    if let Some(a) = &authfile {
        tracing::info!("registry credentials: {}", a.display());
    } else {
        tracing::warn!("no registry auth file — private images will fail to preload");
    }

    let store_arg = |reference: &str| {
        format!(
            "containers-storage:[overlay@{}+{}]{}",
            spec.out_dir.display(),
            runroot.display(),
            reference
        )
    };

    let mut images = Vec::new();
    let mut unavailable = Vec::new();
    for (name, reference) in &spec.images {
        // Pull from the source registry (ghcr, …) at BUILD time, but store the
        // image under a `localhost/…` runtime ref. The node then references only
        // a local path — it never reaches an external registry at boot
        // (OpenShift-shape: release images are embedded, not pulled). The
        // static-pod manifests must use this same local ref (build-edition-layer).
        let local = local_ref(reference);
        tracing::info!("copying {name} ({reference} -> {local}) into containers-storage");
        let mut cmd = tokio::process::Command::new("skopeo");
        cmd.arg("copy");
        if let Some(a) = &authfile {
            cmd.arg("--authfile").arg(a);
        }
        // Preloaded layers are read at runtime; keep them small.
        cmd.arg("--dest-compress-format=zstd");
        cmd.arg(format!("docker://{reference}"));
        cmd.arg(store_arg(&local));
        let out = cmd.output().await?;
        if !out.status.success() {
            let err = String::from_utf8_lossy(&out.stderr);
            if spec.allow_missing {
                tracing::error!("UNAVAILABLE {name} ({reference}): {}", err.trim());
                unavailable.push(format!("{name} ({reference})"));
                continue;
            }
            anyhow::bail!("skopeo copy {reference}: {}", err.trim());
        }
        images.push(PreloadedImage {
            name: name.clone(),
            reference: local,
            // Digest is recorded in overlay-images/images.json inside the store;
            // the report is provenance, the store is truth.
            manifest_digest: String::new(),
            layers: Vec::new(),
        });
    }

    for n in &skipped {
        tracing::warn!("skipping {n}: container component has no pinned image");
    }
    if !unavailable.is_empty() {
        tracing::error!(
            "image store is INCOMPLETE — {} image(s) unavailable: {}",
            unavailable.len(),
            unavailable.join(", ")
        );
    }
    // The runroot is scratch — remove it so it never lands in the erofs.
    let _ = std::fs::remove_dir_all(&runroot);

    let report = ImageStoreReport {
        store_root: spec.out_dir.clone(),
        arch: spec.arch.clone(),
        images,
        skipped,
        unavailable,
    };
    std::fs::write(
        spec.out_dir.join("image-store.json"),
        serde_json::to_vec_pretty(&report)?,
    )?;
    Ok(report)
}

pub struct ImageStoreSpec {
    /// (component name, OCI reference) pairs to preload.
    pub images: Vec<(String, String)>,
    pub arch: String,
    pub out_dir: PathBuf,
    /// Record unpublished images as `unavailable` instead of failing the build.
    ///
    /// OFF by default, and deliberately so: a pinned image that cannot be
    /// pulled means the node has nothing to run, and silently omitting it is
    /// the exact class of bug that let private images vanish from the store.
    /// Opt in only to get a build through a known-missing upstream image.
    pub allow_missing: bool,
}

#[derive(Debug, Serialize)]
pub struct PreloadedImage {
    pub name: String,
    pub reference: String,
    /// Per-image anchor of the provenance chain.
    pub manifest_digest: String,
    /// LayerFS lower dirs in priority order (index 0 topmost), relative to
    /// the store root so the manifest stays valid inside the volume.
    pub layers: Vec<PathBuf>,
}

#[derive(Debug, Serialize)]
pub struct ImageStoreReport {
    pub store_root: PathBuf,
    pub arch: String,
    pub images: Vec<PreloadedImage>,
    /// Container components with no pinned image (skipped; repo images not
    /// yet published). Non-empty means the store is incomplete.
    pub skipped: Vec<String>,
    /// Images that ARE pinned but could not be pulled (allow_missing only).
    /// Non-empty means the node is missing a component it expects to run.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub unavailable: Vec<String>,
}

/// The edition's pull list: every container component with a pinned image,
/// plus the names of those without one (reported as skipped).
pub fn edition_pull_list(spec: &EditionSpec) -> (Vec<(String, String)>, Vec<String>) {
    let mut images = Vec::new();
    let mut skipped = Vec::new();
    for c in &spec.components {
        if c.kind != ComponentKind::Container {
            continue;
        }
        match &c.image {
            Some(reference) => images.push((c.name.clone(), reference.clone())),
            None => skipped.push(c.name.clone()),
        }
    }
    (images, skipped)
}

/// Pull + pack every image into `out_dir` (the store root). rspaced-pack is
/// idempotent per layer, so re-running resumes rather than re-extracting.
pub async fn build_image_store(
    spec: ImageStoreSpec,
    skipped: Vec<String>,
) -> anyhow::Result<ImageStoreReport> {
    anyhow::ensure!(!spec.images.is_empty(), "no pinned images to preload");
    std::fs::create_dir_all(&spec.out_dir)?;

    let auths = registry_auths();

    let mut images = Vec::new();
    let mut unavailable = Vec::new();
    for (name, reference) in spec.images {
        tracing::info!("packing {name} ({reference})");
        let store_root = spec.out_dir.clone();
        let arch = spec.arch.clone();
        let refr = reference.clone();
        let auths = auths.clone();
        // rspaced's client is blocking (reqwest::blocking) — keep it off the
        // async runtime.
        let packed = tokio::task::spawn_blocking(move || -> anyhow::Result<_> {
            let client = Client::with_auths(auths)?;
            let parsed = Reference::parse(&refr)?;
            pack_image(&client, &parsed, &arch, "linux", &store_root)
        })
        .await?
        .map_err(|e| anyhow::anyhow!("packing {reference}: {e}"));

        let packed = match packed {
            Ok(p) => p,
            Err(e) if spec.allow_missing => {
                tracing::error!("UNAVAILABLE {name} ({reference}): {e}");
                tracing::error!("  the node will have NO image for {name} — it cannot run");
                unavailable.push(format!("{name} ({reference})"));
                continue;
            }
            Err(e) => return Err(e),
        };

        images.push(PreloadedImage {
            name,
            reference,
            manifest_digest: packed.manifest_digest.to_string(),
            layers: packed
                .layer_dirs
                .iter()
                .map(|d| relative_to(d, &spec.out_dir))
                .collect::<anyhow::Result<_>>()?,
        });
    }

    for name in &skipped {
        tracing::warn!("skipping {name}: container component has no pinned image");
    }

    if !unavailable.is_empty() {
        tracing::error!(
            "image store is INCOMPLETE — {} pinned image(s) could not be pulled: {}",
            unavailable.len(),
            unavailable.join(", ")
        );
    }

    let report = ImageStoreReport {
        store_root: spec.out_dir.clone(),
        arch: spec.arch,
        images,
        skipped,
        unavailable,
    };
    std::fs::write(
        spec.out_dir.join("image-store.json"),
        serde_json::to_vec_pretty(&report)?,
    )?;
    Ok(report)
}

fn relative_to(path: &Path, root: &Path) -> anyhow::Result<PathBuf> {
    path.strip_prefix(root)
        .map(Path::to_path_buf)
        .map_err(|_| anyhow::anyhow!("{} not under store root {}", path.display(), root.display()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn editions_dir() -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR")).join("../../editions")
    }

    #[test]
    fn kubernetes_pull_list_pins_upstream_and_skips_unpublished() {
        let spec = EditionSpec::load(editions_dir().join("kubernetes.toml")).unwrap();
        let (images, skipped) = edition_pull_list(&spec);
        let names: Vec<_> = images.iter().map(|(n, _)| n.as_str()).collect();
        for pinned in [
            "pause",
            "cilium-agent",
            "cilium-operator",
            "cilium-envoy",
            "network-operator",
            "multus",
            "stormblock-csi",
            "rspacefs-csi",
            "ironprom",
        ] {
            assert!(names.contains(&pinned), "{pinned} must be pinned + pulled");
        }
        // A container component with no pinned image must surface as skipped,
        // never vanish silently — the node would have nothing to run.
        for name in &skipped {
            let c = spec
                .components
                .iter()
                .find(|c| &c.name == name)
                .expect("skipped name must be a real component");
            assert!(c.image.is_none(), "{name} skipped despite having an image");
        }
        for (_, reference) in &images {
            Reference::parse(reference).expect("pinned reference must parse");
        }
    }

    #[tokio::test]
    async fn empty_pull_list_is_an_error() {
        let dir = tempfile::tempdir().unwrap();
        let spec = ImageStoreSpec {
            images: Vec::new(),
            arch: "amd64".into(),
            out_dir: dir.path().join("store"),
            allow_missing: false,
        };
        assert!(build_image_store(spec, Vec::new()).await.is_err());
    }

    /// Network test: pulls registry.k8s.io/pause (tiny) and checks the
    /// store-native layout. Run with `cargo test -- --ignored`.
    #[tokio::test]
    #[ignore = "network"]
    async fn packs_pause_store_native() {
        let dir = tempfile::tempdir().unwrap();
        let spec = ImageStoreSpec {
            images: vec![("pause".into(), "registry.k8s.io/pause:3.10".into())],
            arch: "amd64".into(),
            out_dir: dir.path().join("store"),
            allow_missing: false,
        };
        let report = build_image_store(spec, Vec::new()).await.unwrap();
        assert_eq!(report.images.len(), 1);
        let img = &report.images[0];
        assert!(img.manifest_digest.starts_with("sha256:"));
        assert!(!img.layers.is_empty());
        for layer in &img.layers {
            assert!(
                report.store_root.join(layer).is_dir(),
                "extracted layer dir"
            );
        }
        assert!(report.store_root.join("blobs/sha256").is_dir());
        assert!(report.store_root.join("provenance/layers").is_dir());
        assert!(report.store_root.join("image-store.json").is_file());
    }
}
