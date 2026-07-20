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

/// The artifact's second volume: the preloaded rspacefs layer store that
/// rspace_registry serves as its read-only fall-through partition
/// (ARCHITECTURE.md "Container image store").
pub fn image_store_volume_name(release: &str) -> String {
    format!("image-store-stormcos-{release}")
}

/// Writable per-node state volumes (thin, xfs at boot). Separate so
/// container storage can grow independently of /var.
pub fn var_volume_name(release: &str) -> String {
    format!("var-stormcos-{release}")
}
pub fn containers_volume_name(release: &str) -> String {
    format!("containers-stormcos-{release}")
}

const GIB: u64 = 1024 * 1024 * 1024;

pub struct ImageVolumeSpec {
    /// Filesystem image (ext4/erofs) produced by the edition rootfs step.
    pub rootfs: PathBuf,
    /// Optional image-store filesystem image (the preloaded rspacefs layer
    /// store from the edition step). Becomes the artifact's second volume.
    pub image_store: Option<PathBuf>,
    /// Writable /var thin volume virtual size (GiB); None = none. Thin, so
    /// it starts empty and grows physically on write.
    pub var_gib: Option<u64>,
    /// Writable /var/lib/containers thin volume virtual size (GiB); None = none.
    pub containers_gib: Option<u64>,
    /// Artifact directory; must not already contain an image volume.
    pub out_dir: PathBuf,
    /// Release identifier (becomes the template volume name).
    pub release: String,
    /// Backing device capacity override; defaults to payload size + writable
    /// headroom + 20% + 64 MiB. Sparse, so a large slab keeps the image small
    /// until the thin volumes are actually written.
    pub capacity: Option<u64>,
}

#[derive(Debug, Serialize, Deserialize)]
pub struct ImageStoreInfo {
    pub volume_id: String,
    pub volume_name: String,
    pub virtual_size: u64,
}

/// A writable thin volume in the artifact (var / containers).
#[derive(Debug, Serialize, Deserialize)]
pub struct WritableInfo {
    pub volume_id: String,
    pub volume_name: String,
    pub virtual_size: u64,
    /// Where the node mounts it after formatting xfs.
    pub mount: String,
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
    /// Present when the artifact carries a preloaded image store.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image_store: Option<ImageStoreInfo>,
    /// Writable thin volumes (var, containers) the node exports + mounts.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub writable: Vec<WritableInfo>,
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

    let store_len = match &spec.image_store {
        None => 0,
        Some(path) => {
            let len = std::fs::metadata(path)
                .map_err(|e| anyhow::anyhow!("image store {}: {e}", path.display()))?
                .len();
            anyhow::ensure!(len > 0, "image store image is empty");
            len
        }
    };

    // Physical reserve for the writable thin volumes. create_volume is pure
    // thin (physical-on-write, no capacity check), so var/containers can have
    // large VIRTUAL sizes while the slab reserves only enough PHYSICAL space to
    // boot and start services — mkfs.xfs metadata + early /var + a first pull.
    // Baking the full virtual size here would balloon the boot image (28 GiB of
    // zeros); instead the node grows the pool with add_backing_device when this
    // reserve fills (auto-expand on pressure). Only applied when a writable
    // volume is requested.
    const WRITABLE_PHYS_RESERVE: u64 = 4 * GIB;
    let has_writable = spec.var_gib.unwrap_or(0) > 0 || spec.containers_gib.unwrap_or(0) > 0;
    let writable_reserve = if has_writable { WRITABLE_PHYS_RESERVE } else { 0 };

    let payload = rootfs_len + store_len;
    let capacity = spec
        .capacity
        .unwrap_or(payload + payload / 5 + writable_reserve + 64 * 1024 * 1024);
    anyhow::ensure!(
        capacity > payload,
        "capacity {capacity} does not fit payload {payload}"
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

    // Second volume: the preloaded rspacefs image store (rspace_registry's
    // read-only fall-through partition on the node).
    let image_store = match &spec.image_store {
        None => None,
        Some(path) => {
            let store_name = image_store_volume_name(&spec.release);
            let store_id = vm
                .create_volume(&store_name, store_len, array_id)
                .await
                .map_err(|e| anyhow::anyhow!("create image-store volume: {e}"))?;
            let store_vol = vm
                .get_volume(&store_id)
                .ok_or_else(|| anyhow::anyhow!("volume vanished after create"))?;
            copy_into_volume(path, store_vol.as_ref()).await?;
            store_vol
                .flush()
                .await
                .map_err(|e| anyhow::anyhow!("flush image store: {e}"))?;
            Some(ImageStoreInfo {
                volume_id: store_id.to_string(),
                volume_name: store_name,
                virtual_size: store_len,
            })
        }
    };

    // Writable per-node state as stormblock THIN volumes (not disk partitions):
    // each grows its physical backing independently as it's written, and the
    // node auto-expands the pool on pressure. Created empty — the node formats
    // xfs on first boot (initramfs mkfs when the volume reads as zeros) and
    // mounts them over the read-only erofs root's overlay.
    let mut writable = Vec::new();
    for (gib, name_fn, mount) in [
        (
            spec.var_gib,
            var_volume_name as fn(&str) -> String,
            "/var",
        ),
        (
            spec.containers_gib,
            containers_volume_name as fn(&str) -> String,
            "/var/lib/containers",
        ),
    ] {
        let Some(gib) = gib.filter(|g| *g > 0) else {
            continue;
        };
        let vsize = gib * GIB;
        let name = name_fn(&spec.release);
        let id = vm
            .create_volume(&name, vsize, array_id)
            .await
            .map_err(|e| anyhow::anyhow!("create writable volume {name}: {e}"))?;
        // No copy_into_volume: thin + empty, so it reads as zeros until the
        // node's mkfs.xfs writes the superblock.
        writable.push(WritableInfo {
            volume_id: id.to_string(),
            volume_name: name,
            virtual_size: vsize,
            mount: mount.to_string(),
        });
    }

    vm.persist().await;

    // stormblock's VolumeManager::persist() is a V1 TODO stub, but the node
    // needs volumes.dat to restore the template volumes by name. Write it
    // through stormblock's own MetadataStore (extent_map stays empty —
    // restore() rebuilds the GEM from the slab slot tables, not from here).
    // Drop this block once persist() is implemented upstream.
    {
        use stormblock::volume::metadata::{
            ArrayRecord, MetadataStore, VolumeMetadata, VolumeRecord,
        };
        let store = MetadataStore::new(meta_dir.clone())?;
        let mut records = Vec::new();
        for (id, name, virtual_size, _) in vm.list_volumes().await {
            records.push(VolumeRecord {
                id,
                name,
                virtual_size,
                array_id,
                extent_map: Default::default(),
            });
        }
        store.save(&VolumeMetadata {
            extent_size: DEFAULT_SLOT_SIZE,
            arrays: vec![ArrayRecord {
                array_id,
                total_capacity: capacity,
            }],
            volumes: records,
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
        image_store,
        writable,
    };
    Ok((vm, volume_id, report))
}

#[derive(Debug, Serialize)]
pub struct VerifyArtifactReport {
    pub volume_name: String,
    pub bytes_read: u64,
    /// Present when a rootfs image was supplied for comparison.
    pub matches_rootfs: Option<bool>,
    /// Bytes read from the image-store volume, when the artifact has one.
    pub image_store_bytes_read: Option<u64>,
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

    let got = read_full_volume(&vm, &volume_id, virtual_size).await?;

    // The image store must restore alongside root — the node's registry
    // depends on it being present before kubelet starts.
    let image_store_bytes_read = match &manifest.image_store {
        None => None,
        Some(info) => {
            let (store_id, _, store_size, _) = vm
                .list_volumes()
                .await
                .into_iter()
                .find(|(_, name, _, _)| *name == info.volume_name)
                .ok_or_else(|| {
                    anyhow::anyhow!(
                        "image store {:?} not restored from artifact",
                        info.volume_name
                    )
                })?;
            anyhow::ensure!(
                store_size == info.virtual_size,
                "restored image-store size {store_size} != manifest size {}",
                info.virtual_size
            );
            read_full_volume(&vm, &store_id, store_size).await?;
            Some(store_size)
        }
    };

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
        image_store_bytes_read,
    })
}

async fn read_full_volume(
    vm: &VolumeManager,
    volume_id: &VolumeId,
    virtual_size: u64,
) -> anyhow::Result<Vec<u8>> {
    let vol = vm
        .get_volume(volume_id)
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
    Ok(got)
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
            image_store: None,
            var_gib: None,
            containers_gib: None,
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
            image_store: None,
            var_gib: None,
            containers_gib: None,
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
            image_store: None,
            var_gib: None,
            containers_gib: None,
            out_dir: out,
            release: "x".into(),
            capacity: None,
        };
        assert!(build(&spec).await.is_err());
    }

    #[tokio::test]
    async fn creates_writable_thin_volumes() {
        let dir = tempfile::tempdir().unwrap();
        let rootfs = dir.path().join("rootfs.img");
        let content = patterned(1024 * 1024);
        std::fs::write(&rootfs, &content).unwrap();

        let out = dir.path().join("out");
        let spec = ImageVolumeSpec {
            rootfs,
            image_store: None,
            var_gib: Some(8),
            containers_gib: Some(20),
            out_dir: out.clone(),
            release: "wt".into(),
            capacity: None,
        };
        let (vm, _id, report) = build(&spec).await.unwrap();

        // Both writable volumes are reported with their mounts.
        assert_eq!(report.writable.len(), 2);
        let var = &report.writable[0];
        assert_eq!(var.volume_name, "var-stormcos-wt");
        assert_eq!(var.mount, "/var");
        assert_eq!(var.virtual_size, 8 * GIB);
        let ctr = &report.writable[1];
        assert_eq!(ctr.volume_name, "containers-stormcos-wt");
        assert_eq!(ctr.mount, "/var/lib/containers");
        assert_eq!(ctr.virtual_size, 20 * GIB);

        // Thin: the volumes exist in the manager but are empty, so the slab
        // file stays sparse — its on-disk size is far below the 28 GiB virtual.
        let names: Vec<String> = vm.list_volumes().await.into_iter().map(|(_, n, _, _)| n).collect();
        assert!(names.iter().any(|n| n == "var-stormcos-wt"));
        assert!(names.iter().any(|n| n == "containers-stormcos-wt"));
        // Thin: the slab file is sparse, so its *physical* blocks stay far below
        // the 28 GiB virtual (len() would report the logical size, not usage).
        use std::os::unix::fs::MetadataExt;
        let physical = std::fs::metadata(out.join("root.slab")).unwrap().blocks() * 512;
        assert!(
            physical < 28 * GIB,
            "thin volumes must not consume physical space (slab uses {physical} bytes)"
        );
    }
}
