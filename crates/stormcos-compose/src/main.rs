//! stormcos-compose: builds edition images as rspacefs layers over a
//! dm-verity base (issue #1). Runs in dev containers only — never on nodes.
//!
//! Donor lineage: stormbase build/ (squashfs + verity + A/B image assembly)
//! and rspaced compose_rspaced (OCI artifact store + provenance). The
//! layer-store and provenance engines land as rspaced-oci / rspaced-pack /
//! rspacefs-verity dependencies as those crates are consumed.

use clap::{Parser, Subcommand};
use std::path::PathBuf;
use stormcos_compose::edition::EditionSpec;
use stormcos_compose::{compose, imagestore, imagevol, packstore, provision};

#[derive(Parser)]
#[command(name = "stormcos-compose", version, about)]
struct Cli {
    /// Directory containing edition definitions.
    #[arg(long, default_value = "editions")]
    editions_dir: PathBuf,
    /// Output directory for image artifacts (gitignored).
    #[arg(long, default_value = "build")]
    out_dir: PathBuf,
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// Resolve and print an edition's composition plan as JSON.
    Plan { edition: String },
    /// Compose an edition image: flatten the layer stack (base + driver
    /// layers + edition layer) into a single erofs rootfs — the `--rootfs`
    /// input to `image-volume`.
    Edition {
        edition: String,
        #[arg(long, default_value = "x86_64")]
        arch: String,
        /// Source directory for layer content, resolved by plan name
        /// (layers/base, layers/driver/<n>, layers/edition/<n>).
        #[arg(long, default_value = "layers")]
        layers_dir: PathBuf,
    },
    /// Build a driver layer from vendor RPMs against the pinned kernel.
    DriverLayer { name: String },
    /// Pull an edition's pinned container images and pack them store-native
    /// (rspacefs layer dirs + verity + provenance) into the image-store
    /// root — the preload content for the artifact's second volume.
    ImageStore {
        /// Edition whose container components define the pull list.
        edition: String,
        #[arg(long, default_value = "amd64")]
        arch: String,
        /// Extra images to preload, as name=reference (repeatable).
        #[arg(long = "image")]
        images: Vec<String>,
        /// Record pinned-but-unpullable images as `unavailable` instead of
        /// failing. OFF by default on purpose: a missing image means the node
        /// has nothing to run for that component. Use only to get a build
        /// through a known-missing upstream image (e.g. stormblock#17).
        #[arg(long)]
        allow_missing: bool,
        /// Store format. `containers-storage` (default) is what CRI-O reads via
        /// additionalimagestores — the format a node actually consumes
        /// (stormcos#18). `rspaced-pack` is the older verity/provenance layout
        /// CRI-O cannot read directly.
        #[arg(long, default_value = "containers-storage")]
        format: String,
    },
    /// Pack an image-store root into the read-only erofs image that
    /// `image-volume --image-store` embeds. Uses native mkfs.erofs when
    /// present, else podman/docker with containers/store-packer.
    PackStore {
        /// Image-store root (from `image-store`; contains image-store.json).
        #[arg(long)]
        store: PathBuf,
        /// Output image path (default: <store>.erofs next to the store root).
        #[arg(long)]
        out: Option<PathBuf>,
    },
    /// Turn a rootfs filesystem image into a stormblock-format release
    /// image volume (the boot artifact payload).
    ImageVolume {
        /// Rootfs filesystem image (ext4/erofs) from the edition step.
        #[arg(long)]
        rootfs: PathBuf,
        /// Preloaded rspacefs image-store filesystem image; becomes the
        /// artifact's second volume (image-store-stormcos-<release>).
        #[arg(long)]
        image_store: Option<PathBuf>,
        /// Release identifier (template volume becomes
        /// boot-template-stormcos-<release>).
        #[arg(long)]
        release: String,
        /// Backing capacity in bytes (default: payload + 20% + writable
        /// headroom + 64 MiB).
        #[arg(long)]
        capacity: Option<u64>,
        /// Writable /var thin volume size in GiB (0/omit = none).
        #[arg(long)]
        var_gib: Option<u64>,
        /// Writable /var/lib/containers thin volume size in GiB (0/omit = none).
        #[arg(long)]
        containers_gib: Option<u64>,
    },
    /// Provision a machine from an artifact's release template: COW
    /// snapshot + ublk-root kernel cmdline + initramfs boot.toml.
    Provision {
        /// Artifact directory (contains root.slab, meta/, image-volume.json).
        #[arg(long)]
        dir: PathBuf,
        /// Machine identifier (volume becomes boot-<machine-id>).
        #[arg(long)]
        machine_id: String,
        /// stormblock endpoint for the booting node; "local" = the node's
        /// own media (installed / ISO boot).
        #[arg(long, default_value = "local")]
        server: String,
    },
    /// Verify an image-volume artifact the way a booting node consumes it:
    /// attach the existing slab, restore metadata, read the template volume.
    VerifyArtifact {
        /// Artifact directory (contains root.slab, meta/, image-volume.json).
        #[arg(long)]
        dir: PathBuf,
        /// Optional original rootfs image to byte-compare against.
        #[arg(long)]
        rootfs: Option<PathBuf>,
    },
    /// Re-verify the artifact store against provenance.
    Verify,
}

#[tokio::main]
async fn main() -> anyhow::Result<()> {
    tracing_subscriber::fmt().with_target(false).init();
    let cli = Cli::parse();

    match cli.command {
        Command::Plan { edition } => {
            let spec = load_edition(&cli.editions_dir, &edition)?;
            println!("{}", serde_json::to_string_pretty(&spec.plan())?);
            Ok(())
        }
        Command::Edition {
            edition,
            arch,
            layers_dir,
        } => {
            let spec = load_edition(&cli.editions_dir, &edition)?;
            let build = compose::EditionBuildSpec {
                arch,
                layers_dir,
                out_dir: cli.out_dir.join(format!("edition-{edition}")),
            };
            let report = compose::compose_edition(&spec, &build)?;
            println!("{}", serde_json::to_string_pretty(&report)?);
            Ok(())
        }
        Command::DriverLayer { name } => {
            anyhow::bail!("not yet implemented: driver layer {name:?} — issue #8");
        }
        Command::ImageStore {
            edition,
            arch,
            images,
            allow_missing,
            format,
        } => {
            let spec = load_edition(&cli.editions_dir, &edition)?;
            let (mut pull_list, skipped) = imagestore::edition_pull_list(&spec);
            for extra in images {
                let (name, reference) = extra
                    .split_once('=')
                    .ok_or_else(|| anyhow::anyhow!("--image expects name=reference: {extra:?}"))?;
                pull_list.push((name.to_string(), reference.to_string()));
            }
            let store_spec = imagestore::ImageStoreSpec {
                images: pull_list,
                arch,
                out_dir: cli.out_dir.join(format!("image-store-{edition}")),
                allow_missing,
            };
            let report = match format.as_str() {
                "containers-storage" => {
                    imagestore::build_containers_store(store_spec, skipped).await?
                }
                "rspaced-pack" => imagestore::build_image_store(store_spec, skipped).await?,
                other => anyhow::bail!(
                    "unknown --format {other:?} (containers-storage | rspaced-pack)"
                ),
            };
            println!("{}", serde_json::to_string_pretty(&report)?);
            Ok(())
        }
        Command::PackStore { store, out } => {
            let out = out.unwrap_or_else(|| store.with_extension("erofs"));
            let report = packstore::pack_store(&store, &out)?;
            println!("{}", serde_json::to_string_pretty(&report)?);
            Ok(())
        }
        Command::ImageVolume {
            rootfs,
            image_store,
            release,
            capacity,
            var_gib,
            containers_gib,
        } => {
            let spec = imagevol::ImageVolumeSpec {
                rootfs,
                image_store,
                var_gib,
                containers_gib,
                out_dir: cli.out_dir.join(format!("image-volume-{release}")),
                release,
                capacity,
            };
            let report = imagevol::build_image_volume(&spec).await?;
            println!("{}", serde_json::to_string_pretty(&report)?);
            Ok(())
        }
        Command::Provision {
            dir,
            machine_id,
            server,
        } => {
            let report = provision::provision_machine(&dir, &machine_id, &server).await?;
            println!("{}", serde_json::to_string_pretty(&report)?);
            Ok(())
        }
        Command::VerifyArtifact { dir, rootfs } => {
            let report = imagevol::verify_artifact(&dir, rootfs.as_deref()).await?;
            println!("{}", serde_json::to_string_pretty(&report)?);
            Ok(())
        }
        Command::Verify => {
            anyhow::bail!("not yet implemented: store verification — issue #1");
        }
    }
}

fn load_edition(dir: &std::path::Path, name: &str) -> anyhow::Result<EditionSpec> {
    let path = dir.join(format!("{name}.toml"));
    anyhow::ensure!(
        path.exists(),
        "no such edition {name:?} (looked for {})",
        path.display()
    );
    EditionSpec::load(path)
}
