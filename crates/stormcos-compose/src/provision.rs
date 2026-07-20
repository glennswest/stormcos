//! Per-machine provisioning against a release artifact.
//!
//! provision = COW snapshot of the release template (O(1) in data moved) +
//! the boot handoff stormblock's BootManager defines: a ublk-root kernel
//! cmdline and the initramfs `boot.toml`. This is the same operation
//! stormd/pxemanager perform at runtime on a stormblock server; the CLI
//! proves the flow on an artifact, portably.

use std::path::Path;

use serde::Serialize;
use stormblock::raid::RaidArrayId;
use stormblock::volume::VolumeManager;
use stormblock::volume::metadata::{ArrayRecord, MetadataStore, VolumeMetadata, VolumeRecord};
use uuid::Uuid;

use crate::imagevol::{ImageVolumeReport, attach_artifact};

/// Machine boot volumes follow stormblock BootManager's `boot-<machine_id>`
/// convention.
pub fn machine_volume_name(machine_id: &str) -> String {
    format!("boot-{machine_id}")
}

/// Per-machine image-store snapshot (our convention — the image store is a
/// stormcos concept, not a BootManager one). Writable on the node only as
/// far as rspacefs metadata goes; rspace_registry's writable primary
/// partition lives elsewhere.
pub fn machine_store_volume_name(machine_id: &str) -> String {
    format!("image-store-{machine_id}")
}

#[derive(Debug, Serialize)]
pub struct ProvisionReport {
    pub machine_id: String,
    pub volume_id: String,
    pub volume_name: String,
    pub template: String,
    /// Machine snapshot of the image-store template, when the artifact
    /// carries one.
    pub image_store_volume_id: Option<String>,
    pub image_store_volume_name: Option<String>,
    /// Kernel cmdline for ublk root (stormblock BootManager format).
    pub kernel_cmdline: String,
    /// Dropped into /etc/stormblock/boot.toml in the initramfs.
    pub initramfs_config: String,
}

/// Provision a machine from the artifact's release template.
///
/// `server` is the stormblock endpoint the booting node attaches to;
/// `"local"` means the volume lives on the node's own media (installed /
/// ISO boot).
pub async fn provision_machine(
    dir: &Path,
    machine_id: &str,
    server: &str,
) -> anyhow::Result<ProvisionReport> {
    let (mut vm, manifest, report) = provision(dir, machine_id, server).await?;
    let _ = (&mut vm, manifest);
    std::fs::write(
        dir.join(format!("provision-{machine_id}.json")),
        serde_json::to_vec_pretty(&report)?,
    )?;
    Ok(report)
}

pub(crate) async fn provision(
    dir: &Path,
    machine_id: &str,
    server: &str,
) -> anyhow::Result<(VolumeManager, ImageVolumeReport, ProvisionReport)> {
    anyhow::ensure!(
        !machine_id.is_empty()
            && machine_id
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '-'),
        "machine id must be non-empty [a-zA-Z0-9-]"
    );

    let (mut vm, manifest) = attach_artifact(dir).await?;
    let volumes = vm.list_volumes().await;

    let snap_name = machine_volume_name(machine_id);
    anyhow::ensure!(
        !volumes.iter().any(|(_, name, _, _)| *name == snap_name),
        "machine {machine_id:?} already provisioned on this artifact"
    );
    let (template_id, _, _, _) = volumes
        .iter()
        .find(|(_, name, _, _)| *name == manifest.volume_name)
        .ok_or_else(|| anyhow::anyhow!("template {:?} not in artifact", manifest.volume_name))?;

    let snap_id = vm
        .create_snapshot(*template_id, &snap_name)
        .await
        .map_err(|e| anyhow::anyhow!("snapshot template: {e}"))?;

    // Image-store template gets its own machine snapshot — the node's
    // registry serves it, and upgrade swaps it with the same clone-swap
    // mechanics as root.
    let store_snap = match &manifest.image_store {
        None => None,
        Some(info) => {
            let (store_tpl_id, ..) = volumes
                .iter()
                .find(|(_, name, _, _)| *name == info.volume_name)
                .ok_or_else(|| {
                    anyhow::anyhow!(
                        "image-store template {:?} not in artifact",
                        info.volume_name
                    )
                })?;
            let store_snap_name = machine_store_volume_name(machine_id);
            let store_snap_id = vm
                .create_snapshot(*store_tpl_id, &store_snap_name)
                .await
                .map_err(|e| anyhow::anyhow!("snapshot image store: {e}"))?;
            Some((store_snap_id, store_snap_name))
        }
    };

    // Re-persist metadata with every volume (upstream persist() is a stub;
    // same workaround as the builder).
    let array_id = RaidArrayId(Uuid::parse_str(&manifest.array_id)?);
    let store = MetadataStore::new(dir.join("meta"))?;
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
        extent_size: manifest.slot_size,
        arrays: vec![ArrayRecord {
            array_id,
            total_capacity: manifest.capacity,
        }],
        volumes: records,
    })?;

    // BootManager's handoff format (stormblock src/boot.rs); the
    // [image_store] section is stormcos's — stormd attaches that volume
    // after switch_root for rspace_registry / CRI-O.
    let mut initramfs_config = format!("[boot]\nvolume = \"{snap_id}\"\nserver = \"{server}\"\n");
    if let Some((store_id, _)) = &store_snap {
        initramfs_config.push_str(&format!("\n[image_store]\nvolume = \"{store_id}\"\n"));
    }
    let report = ProvisionReport {
        machine_id: machine_id.to_string(),
        volume_id: snap_id.to_string(),
        volume_name: snap_name,
        template: manifest.volume_name.clone(),
        image_store_volume_id: store_snap.as_ref().map(|(id, _)| id.to_string()),
        image_store_volume_name: store_snap.map(|(_, name)| name),
        kernel_cmdline: format!(
            "root=/dev/ublkb0 stormblock.volume={snap_id} stormblock.server={server}"
        ),
        initramfs_config,
    };
    Ok((vm, manifest, report))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::imagevol::{ImageVolumeSpec, build_image_volume};

    fn patterned(len: usize) -> Vec<u8> {
        (0..len).map(|i| (i % 247) as u8).collect()
    }

    async fn read_full(vol: &dyn stormblock::drive::BlockDevice, len: usize) -> Vec<u8> {
        let mut got = vec![0u8; len];
        let mut off = 0usize;
        while off < len {
            let n = vol.read(off as u64, &mut got[off..len]).await.unwrap();
            assert!(n > 0);
            off += n;
        }
        got
    }

    #[tokio::test]
    async fn provision_is_cow_and_survives_reattach() {
        let dir = tempfile::tempdir().unwrap();
        let rootfs = dir.path().join("rootfs.img");
        let content = patterned(2 * 1024 * 1024);
        std::fs::write(&rootfs, &content).unwrap();
        let out = dir.path().join("out");
        build_image_volume(&ImageVolumeSpec {
            rootfs,
            image_store: None,
            var_gib: None,
            containers_gib: None,
            out_dir: out.clone(),
            release: "prov".into(),
            capacity: None,
        })
        .await
        .unwrap();

        // Provision machine-a and scribble on its volume (COW path).
        let scribble = b"machine-a-was-here";
        let (vm, _, report) = provision(&out, "machine-a", "local").await.unwrap();
        assert!(report.kernel_cmdline.contains("root=/dev/ublkb0"));
        assert!(report.kernel_cmdline.contains("stormblock.server=local"));
        {
            let volumes = vm.list_volumes().await;
            let (snap_id, ..) = volumes
                .iter()
                .find(|(_, n, _, _)| n == "boot-machine-a")
                .unwrap();
            let snap = vm.get_volume(snap_id).unwrap();
            snap.write(4096, scribble).await.unwrap();
            snap.flush().await.unwrap();

            // Template must be untouched (copy-on-write, not shared write).
            let (tpl_id, ..) = volumes
                .iter()
                .find(|(_, n, _, _)| n == &report.template)
                .unwrap();
            let tpl = vm.get_volume(tpl_id).unwrap();
            let tpl_bytes = read_full(tpl.as_ref(), content.len()).await;
            assert_eq!(tpl_bytes, content, "template mutated by snapshot write");
        }
        drop(vm);

        // Fresh attach: machine volume restored, scribble persisted, template intact.
        let (vm, manifest) = attach_artifact(&out).await.unwrap();
        let volumes = vm.list_volumes().await;
        assert_eq!(volumes.len(), 2, "template + machine-a");
        let (snap_id, ..) = volumes
            .iter()
            .find(|(_, n, _, _)| n == "boot-machine-a")
            .unwrap();
        let snap = vm.get_volume(snap_id).unwrap();
        let snap_bytes = read_full(snap.as_ref(), content.len()).await;
        assert_eq!(&snap_bytes[4096..4096 + scribble.len()], scribble);
        let (tpl_id, ..) = volumes
            .iter()
            .find(|(_, n, _, _)| n == &manifest.volume_name)
            .unwrap();
        let tpl = vm.get_volume(tpl_id).unwrap();
        let tpl_bytes = read_full(tpl.as_ref(), content.len()).await;
        assert_eq!(tpl_bytes, content);
    }

    #[tokio::test]
    async fn image_store_volume_full_lifecycle() {
        let dir = tempfile::tempdir().unwrap();
        let rootfs = dir.path().join("rootfs.img");
        let store_img = dir.path().join("store.img");
        let root_content = patterned(2 * 1024 * 1024);
        // Distinct pattern so a volume mix-up can't pass the compare.
        let store_content: Vec<u8> = (0..3 * 1024 * 1024 + 137)
            .map(|i| ((i * 7) % 253) as u8)
            .collect();
        std::fs::write(&rootfs, &root_content).unwrap();
        std::fs::write(&store_img, &store_content).unwrap();

        let out = dir.path().join("out");
        let report = build_image_volume(&ImageVolumeSpec {
            rootfs: rootfs.clone(),
            image_store: Some(store_img),
            var_gib: None,
            containers_gib: None,
            out_dir: out.clone(),
            release: "store".into(),
            capacity: None,
        })
        .await
        .unwrap();
        let info = report.image_store.expect("image store in report");
        assert_eq!(info.volume_name, "image-store-stormcos-store");
        assert_eq!(info.virtual_size, store_content.len() as u64);

        // Consumer path verifies both volumes.
        let vr = crate::imagevol::verify_artifact(&out, Some(&rootfs))
            .await
            .unwrap();
        assert_eq!(vr.image_store_bytes_read, Some(store_content.len() as u64));

        // Provision snapshots both templates; store snapshot content matches.
        let (vm, _, preport) = provision(&out, "machine-s", "local").await.unwrap();
        assert_eq!(
            preport.image_store_volume_name.as_deref(),
            Some("image-store-machine-s")
        );
        assert!(preport.initramfs_config.contains("[image_store]"));
        let volumes = vm.list_volumes().await;
        assert_eq!(volumes.len(), 4, "2 templates + 2 machine snapshots");
        let (snap_id, ..) = volumes
            .iter()
            .find(|(_, n, _, _)| n == "image-store-machine-s")
            .unwrap();
        let snap = vm.get_volume(snap_id).unwrap();
        let got = read_full(snap.as_ref(), store_content.len()).await;
        assert_eq!(got, store_content);
    }

    #[tokio::test]
    async fn duplicate_machine_id_rejected() {
        let dir = tempfile::tempdir().unwrap();
        let rootfs = dir.path().join("rootfs.img");
        std::fs::write(&rootfs, patterned(1024 * 1024)).unwrap();
        let out = dir.path().join("out");
        build_image_volume(&ImageVolumeSpec {
            rootfs,
            image_store: None,
            var_gib: None,
            containers_gib: None,
            out_dir: out.clone(),
            release: "dup".into(),
            capacity: None,
        })
        .await
        .unwrap();

        provision_machine(&out, "n1", "local").await.unwrap();
        assert!(provision_machine(&out, "n1", "local").await.is_err());
        // A second machine is fine.
        provision_machine(&out, "n2", "local").await.unwrap();
    }
}
