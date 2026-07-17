//! Release image volume builder: rootfs image → stormblock-format volume.
//!
//! This is the payload the boot artifact carries (ARCHITECTURE.md "Boot
//! model"): a slab-formatted device image holding the release template
//! volume. At boot, stormblock in the initramfs attaches it (from ISO,
//! remote server, or installed disk), takes a per-machine COW snapshot,
//! and exports root via ublk. The store machinery is stormblock's — this
//! module only drives it.

use std::path::{Path, PathBuf};
use std::sync::Arc;

use serde::{Deserialize, Serialize};
use stormblock::drive::BlockDevice;
use stormblock::drive::filedev::FileDevice;
use stormblock::drive::slab::DEFAULT_SLOT_SIZE;
use stormblock::raid::RaidArrayId;
use stormblock::volume::{VolumeId, VolumeManager};
use uuid::Uuid;

/// Naming convention shared with stormblock's BootManager
/// (`boot-template-<name>`), so a booting node finds the release template
/// by name.
pub fn template_volume_name(release: &str) -> String {
    format!("boot-template-stormcos-{release}")
}

pub struct ImageVolumeSpec {
    /// Filesystem image (ext4/erofs) produced by the edition rootfs step.
    pub rootfs: PathBuf,
    /// Artifact directory; must not already contain an image volume.
    pub out_dir: PathBuf,
    /// Release identifier (becomes the template volume name).
    pub release: String,
    /// Backing device capacity override; defaults to rootfs size + 20% + 64 MiB
    /// (slab metadata + snapshot headroom).
    pub capacity: Option<u64>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ImageVolumeReport {
    pub volume_id: String,
    pub volume_name: String,
    pub virtual_size: u64,
    pub capacity: u64,
    /// Array id the slab is registered under — the consumer passes this to
    /// stormblock's open_backing_device when attaching the artifact.
    pub array_id: String,
    pub slot_size: u64,
    pub slab_path: PathBuf,
    pub meta_dir: PathBuf,
}

const CHUNK: usize = 1024 * 1024;

/// Build the artifact and drop the manager (normal CLI path).
pub async fn build_image_volume(spec: &ImageVolumeSpec) -> anyhow::Result<ImageVolumeReport> {
    let (_vm, _id, report) = build(spec).await?;
    let manifest = spec.out_dir.join("image-volume.json");
    std::fs::write(&manifest, serde_json::to_vec_pretty(&report)?)?;
    Ok(report)
}

/// Build and hand back the live manager + volume id (tests read back
/// through it to verify content).
pub(crate) async fn build(
    spec: &ImageVolumeSpec,
) -> anyhow::Result<(VolumeManager, VolumeId, ImageVolumeReport)> {
    let rootfs_len = std::fs::metadata(&spec.rootfs)
        .map_err(|e| anyhow::anyhow!("rootfs {}: {e}", spec.rootfs.display()))?
        .len();
    anyhow::ensure!(rootfs_len > 0, "rootfs image is empty");

    let capacity = spec
        .capacity
        .unwrap_or(rootfs_len + rootfs_len / 5 + 64 * 1024 * 1024);
    anyhow::ensure!(
        capacity > rootfs_len,
        "capacity {capacity} does not fit rootfs {rootfs_len}"
    );

    std::fs::create_dir_all(&spec.out_dir)?;
    let slab_path = spec.out_dir.join("root.slab");
    let meta_dir = spec.out_dir.join("meta");
    anyhow::ensure!(
        !slab_path.exists(),
        "refusing to overwrite existing artifact {}",
        slab_path.display()
    );

    // Backing device: a plain file, slab-formatted by add_backing_device.
    // FileDevice is stormblock's portable backend, so artifact builds run
    // anywhere (CI, macOS) — nodes use the same slab format on real media.
    let dev = FileDevice::open_with_capacity(
        slab_path
            .to_str()
            .ok_or_else(|| anyhow::anyhow!("non-UTF8 path"))?,
        capacity,
    )
    .await
    .map_err(|e| anyhow::anyhow!("open backing file: {e}"))?;

    let mut vm = VolumeManager::with_data_dir(DEFAULT_SLOT_SIZE, meta_dir.clone())?;
    let array_id = RaidArrayId(Uuid::new_v4());
    vm.add_backing_device(array_id, Arc::new(dev)).await;

    let volume_name = template_volume_name(&spec.release);
    let volume_id = vm
        .create_volume(&volume_name, rootfs_len, array_id)
        .await
        .map_err(|e| anyhow::anyhow!("create template volume: {e}"))?;
    let vol = vm
        .get_volume(&volume_id)
        .ok_or_else(|| anyhow::anyhow!("volume vanished after create"))?;

    copy_into_volume(&spec.rootfs, vol.as_ref()).await?;
    vol.flush()
        .await
        .map_err(|e| anyhow::anyhow!("flush: {e}"))?;
    vm.persist().await;

    // stormblock's VolumeManager::persist() is a V1 TODO stub, but the node
    // needs volumes.dat to restore the template volume by name. Write it
    // through stormblock's own MetadataStore (extent_map stays empty —
    // restore() rebuilds the GEM from the slab slot tables, not from here).
    // Drop this block once persist() is implemented upstream.
    {
        use stormblock::volume::metadata::{
            ArrayRecord, MetadataStore, VolumeMetadata, VolumeRecord,
        };
        let store = MetadataStore::new(meta_dir.clone())?;
        store.save(&VolumeMetadata {
            extent_size: DEFAULT_SLOT_SIZE,
            arrays: vec![ArrayRecord {
                array_id,
                total_capacity: capacity,
            }],
            volumes: vec![VolumeRecord {
                id: volume_id,
                name: volume_name.clone(),
                virtual_size: rootfs_len,
                array_id,
                extent_map: Default::default(),
            }],
        })?;
    }

    let report = ImageVolumeReport {
        volume_id: volume_id.to_string(),
        volume_name,
        virtual_size: rootfs_len,
        capacity,
        array_id: array_id.0.to_string(),
        slot_size: DEFAULT_SLOT_SIZE,
        slab_path,
        meta_dir,
    };
    Ok((vm, volume_id, report))
}

#[derive(Debug, Serialize)]
pub struct VerifyArtifactReport {
    pub volume_name: String,
    pub bytes_read: u64,
    /// Present when a rootfs image was supplied for comparison.
    pub matches_rootfs: Option<bool>,
}

/// Attach an artifact directory the way the initramfs will: open the
/// existing slab (open_backing_device — no reformat) and restore volume
/// metadata. Resolves files by convention (root.slab, meta/), not by the
/// build machine's absolute paths.
pub(crate) async fn attach_artifact(
    dir: &Path,
) -> anyhow::Result<(VolumeManager, ImageVolumeReport)> {
    let manifest: ImageVolumeReport =
        serde_json::from_slice(&std::fs::read(dir.join("image-volume.json"))?)?;
    let slab_path = dir.join("root.slab");
    let meta_dir = dir.join("meta");
    let array_id = RaidArrayId(Uuid::parse_str(&manifest.array_id)?);

    let dev = FileDevice::open(
        slab_path
            .to_str()
            .ok_or_else(|| anyhow::anyhow!("non-UTF8 path"))?,
    )
    .await
    .map_err(|e| anyhow::anyhow!("open slab: {e}"))?;

    let mut vm = VolumeManager::with_data_dir(manifest.slot_size, meta_dir)?;
    vm.open_backing_device(array_id, Arc::new(dev))
        .await
        .map_err(|e| anyhow::anyhow!("attach slab: {e}"))?;
    vm.restore().await?;
    Ok((vm, manifest))
}

/// Consume an artifact end to end: attach, find the template volume, read
/// it fully. With `rootfs`, byte-compare against the original image.
pub async fn verify_artifact(
    dir: &Path,
    rootfs: Option<&Path>,
) -> anyhow::Result<VerifyArtifactReport> {
    let (vm, manifest) = attach_artifact(dir).await?;

    let (volume_id, _, virtual_size, _) = vm
        .list_volumes()
        .await
        .into_iter()
        .find(|(_, name, _, _)| *name == manifest.volume_name)
        .ok_or_else(|| {
            anyhow::anyhow!(
                "volume {:?} not restored from artifact",
                manifest.volume_name
            )
        })?;
    anyhow::ensure!(
        virtual_size == manifest.virtual_size,
        "restored size {virtual_size} != manifest size {}",
        manifest.virtual_size
    );

    let vol = vm
        .get_volume(&volume_id)
        .ok_or_else(|| anyhow::anyhow!("restored volume has no handle"))?;
    let mut got = vec![0u8; virtual_size as usize];
    let mut off = 0usize;
    while off < got.len() {
        let end = got.len();
        let n = vol
            .read(off as u64, &mut got[off..end])
            .await
            .map_err(|e| anyhow::anyhow!("read at offset {off}: {e}"))?;
        anyhow::ensure!(n > 0, "read returned 0 at offset {off}");
        off += n;
    }

    let matches_rootfs = match rootfs {
        None => None,
        Some(path) => {
            let want = std::fs::read(path)?;
            anyhow::ensure!(
                want == got,
                "artifact volume content differs from {}",
                path.display()
            );
            Some(true)
        }
    };

    Ok(VerifyArtifactReport {
        volume_name: manifest.volume_name,
        bytes_read: virtual_size,
        matches_rootfs,
    })
}

async fn copy_into_volume(rootfs: &Path, vol: &dyn BlockDevice) -> anyhow::Result<()> {
    use tokio::io::AsyncReadExt;

    let mut src = tokio::fs::File::open(rootfs).await?;
    let mut buf = vec![0u8; CHUNK];
    let mut offset: u64 = 0;
    loop {
        let n = src.read(&mut buf).await?;
        if n == 0 {
            break;
        }
        let mut written = 0;
        while written < n {
            let w = vol
                .write(offset + written as u64, &buf[written..n])
                .await
                .map_err(|e| anyhow::anyhow!("write at offset {offset}: {e}"))?;
            anyhow::ensure!(w > 0, "device wrote 0 bytes at offset {offset}");
            written += w;
        }
        offset += n as u64;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn patterned(len: usize) -> Vec<u8> {
        (0..len).map(|i| (i % 251) as u8).collect()
    }

    #[tokio::test]
    async fn builds_and_reads_back_release_volume() {
        let dir = tempfile::tempdir().unwrap();
        let rootfs = dir.path().join("rootfs.img");
        let content = patterned(3 * 1024 * 1024 + 517); // deliberately unaligned
        std::fs::write(&rootfs, &content).unwrap();

        let spec = ImageVolumeSpec {
            rootfs,
            out_dir: dir.path().join("out"),
            release: "0.1.0-test".into(),
            capacity: None,
        };
        let (vm, volume_id, report) = build(&spec).await.unwrap();
        assert_eq!(report.virtual_size, content.len() as u64);
        assert_eq!(report.volume_name, "boot-template-stormcos-0.1.0-test");
        assert!(report.slab_path.exists());

        // The artifact must carry restorable volume metadata.
        let store =
            stormblock::volume::metadata::MetadataStore::new(report.meta_dir.clone()).unwrap();
        let meta = store.load().unwrap();
        assert_eq!(meta.volumes.len(), 1);
        assert_eq!(meta.volumes[0].name, report.volume_name);
        assert_eq!(meta.volumes[0].virtual_size, content.len() as u64);

        // Read the full volume back through stormblock and compare.
        let vol = vm.get_volume(&volume_id).unwrap();
        let mut got = vec![0u8; content.len()];
        let mut off = 0usize;
        while off < got.len() {
            let end = got.len();
            let n = vol.read(off as u64, &mut got[off..end]).await.unwrap();
            assert!(n > 0, "read returned 0 at offset {off}");
            off += n;
        }
        assert_eq!(got, content, "volume content differs from rootfs image");
    }

    #[tokio::test]
    async fn artifact_round_trips_through_consumer_path() {
        let dir = tempfile::tempdir().unwrap();
        let rootfs = dir.path().join("rootfs.img");
        let content = patterned(2 * 1024 * 1024 + 89);
        std::fs::write(&rootfs, &content).unwrap();

        let out = dir.path().join("out");
        let spec = ImageVolumeSpec {
            rootfs: rootfs.clone(),
            out_dir: out.clone(),
            release: "rt".into(),
            capacity: None,
        };
        build_image_volume(&spec).await.unwrap();

        // Consumer path: attach without reformat, restore, byte-compare.
        let report = verify_artifact(&out, Some(&rootfs)).await.unwrap();
        assert_eq!(report.bytes_read, content.len() as u64);
        assert_eq!(report.matches_rootfs, Some(true));

        // Corrupt one byte inside the volume's actual data (locate the
        // pattern in the slab file — most of the slab is unallocated).
        let slab = out.join("root.slab");
        let mut bytes = std::fs::read(&slab).unwrap();
        let needle = &content[..64];
        let pos = bytes
            .windows(needle.len())
            .position(|w| w == needle)
            .expect("rootfs data present in slab file");
        bytes[pos + 32] ^= 0xFF;
        std::fs::write(&slab, &bytes).unwrap();
        let err = verify_artifact(&out, Some(&rootfs)).await;
        assert!(err.is_err(), "corrupted artifact must not verify");
    }

    #[tokio::test]
    async fn refuses_to_clobber_existing_artifact() {
        let dir = tempfile::tempdir().unwrap();
        let rootfs = dir.path().join("rootfs.img");
        std::fs::write(&rootfs, patterned(1024 * 1024)).unwrap();
        let out = dir.path().join("out");
        std::fs::create_dir_all(&out).unwrap();
        std::fs::write(out.join("root.slab"), b"existing").unwrap();

        let spec = ImageVolumeSpec {
            rootfs,
            out_dir: out,
            release: "x".into(),
            capacity: None,
        };
        assert!(build(&spec).await.is_err());
    }
}
