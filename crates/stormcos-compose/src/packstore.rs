//! Pack an image-store root into the erofs image the release artifact
//! embeds (`image-volume --image-store`).
//!
//! The store root is a plain directory tree (extracted layer dirs, blobs,
//! provenance — see `imagestore`). Nodes mount it, never unpack it; the
//! erofs build + verify itself lives in `erofs`.

use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::erofs::build_erofs;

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

    let via = build_erofs(store_root, out_img)?;
    let image_bytes = std::fs::metadata(out_img)?.len();
    Ok(PackStoreReport {
        store_root: store_root.to_path_buf(),
        image: out_img.to_path_buf(),
        image_bytes,
        via,
    })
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
