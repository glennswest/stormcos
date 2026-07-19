//! Edition spec: what goes into one edition image (editions/*.toml).
//!
//! An edition composes as ordered rspacefs layers over the dm-verity base:
//!   base (immutable rootfs) → driver layers (issue #8) → edition layer.
//! Donor lineage: stormbase editions/*.toml + rspaced compose_rspaced
//! artifact model.

use serde::{Deserialize, Serialize};
use std::path::Path;

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EditionSpec {
    pub edition: EditionMeta,
    pub kernel: Kernel,
    #[serde(default)]
    pub layers: Layers,
    #[serde(default, rename = "component")]
    pub components: Vec<Component>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct EditionMeta {
    pub name: String,
    pub description: String,
    pub boot: BootSupport,
}

/// Which boot paths this edition's image must support.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum BootSupport {
    Local,
    Netboot,
    /// Both artifacts are produced (kubernetes: control plane local, workers netboot).
    Mixed,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kernel {
    /// Only "rhel-kabi" today (issue #10): the stable-kABI contract is what
    /// lets vendor kmod RPMs load unmodified.
    pub lineage: String,
    /// Pinned by the platform release; settable here only for dev builds.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Layers {
    /// Driver layers composed after base, in order (names resolve to
    /// artifacts produced by the driver-layer pipeline).
    #[serde(default)]
    pub driver: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Component {
    pub name: String,
    pub kind: ComponentKind,
    /// "repo:<sibling repo>" for storm-native components,
    /// "upstream:<project>" for consumed release artifacts.
    pub source: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version: Option<String>,
    /// Pinned OCI reference (container components only) — what the
    /// image-store builder pulls and packs store-native. Container
    /// components without one (repo images not yet published) are skipped
    /// with a warning at store-build time.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub image: Option<String>,
    /// How the component is launched on/into the cluster. Recorded so the
    /// node image ships every component's run definition (audit 2026-07-18).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub run: Option<RunMechanism>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum ComponentKind {
    /// Static binary installed into the edition layer.
    Binary,
    /// OCI image preloaded into the node-local store.
    Container,
}

/// How a component runs. Binaries run at the node level (init / systemd unit
/// / on-demand exec / kubelet static pod); containers run as Kubernetes
/// workloads.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum RunMechanism {
    /// PID1 init/supervisor (stormd).
    Init,
    /// systemd unit in the rootfs.
    SystemdUnit,
    /// CRI-O `mount_program`, exec'd on demand — no long-lived daemon.
    MountProgram,
    /// Helper binary invoked per-operation (VMM per microVM, criu per
    /// checkpoint, a CRI runtime handler) — not a standing daemon.
    OnDemand,
    /// kubelet static pod (manifest in the static-pod dir).
    StaticPod,
    /// Kubernetes DaemonSet (one per node).
    Daemonset,
    /// Kubernetes Deployment.
    Deployment,
    /// Kubernetes StatefulSet.
    Statefulset,
}

impl RunMechanism {
    /// Node-level run mechanisms (a Binary is launched this way).
    fn is_node_level(self) -> bool {
        matches!(
            self,
            RunMechanism::Init
                | RunMechanism::SystemdUnit
                | RunMechanism::MountProgram
                | RunMechanism::OnDemand
                | RunMechanism::StaticPod
        )
    }
}

impl EditionSpec {
    pub fn load(path: impl AsRef<Path>) -> anyhow::Result<Self> {
        let path = path.as_ref();
        let text = std::fs::read_to_string(path)
            .map_err(|e| anyhow::anyhow!("reading {}: {e}", path.display()))?;
        let spec: Self = toml::from_str(&text)
            .map_err(|e| anyhow::anyhow!("parsing {}: {e}", path.display()))?;
        spec.validate()?;
        Ok(spec)
    }

    fn validate(&self) -> anyhow::Result<()> {
        anyhow::ensure!(
            self.kernel.lineage == "rhel-kabi",
            "edition {}: unknown kernel lineage {:?} (only \"rhel-kabi\" is supported)",
            self.edition.name,
            self.kernel.lineage,
        );
        // Runtime-only userland is also enforced structurally: there is no
        // component kind that could express a toolchain install.
        anyhow::ensure!(
            !self.components.is_empty(),
            "edition {}: no components",
            self.edition.name
        );
        for c in &self.components {
            anyhow::ensure!(
                c.kind == ComponentKind::Container || c.image.is_none(),
                "edition {}: component {:?} is not a container but pins an image",
                self.edition.name,
                c.name,
            );
            // A binary runs at the node level; a container runs as a workload
            // (a static pod is the one shape a binary can also take).
            if let Some(run) = c.run {
                let ok = match c.kind {
                    ComponentKind::Binary => run.is_node_level(),
                    ComponentKind::Container => {
                        !run.is_node_level() || run == RunMechanism::StaticPod
                    }
                };
                anyhow::ensure!(
                    ok,
                    "edition {}: component {:?} ({:?}) has an incompatible run mechanism {:?}",
                    self.edition.name,
                    c.name,
                    c.kind,
                    run,
                );
            }
        }
        Ok(())
    }

    /// The ordered layer plan for this edition image.
    pub fn plan(&self) -> Plan {
        let mut layers = vec![PlannedLayer {
            name: "base".into(),
            kind: LayerKind::VerityBase,
        }];
        layers.extend(self.layers.driver.iter().map(|d| PlannedLayer {
            name: format!("driver/{d}"),
            kind: LayerKind::Driver,
        }));
        layers.push(PlannedLayer {
            name: format!("edition/{}", self.edition.name),
            kind: LayerKind::Edition,
        });

        // The release artifact carries two stormblock volumes: the OS root
        // (composed from `layers`) and the preloaded rspacefs image store
        // holding every container component — nodes never pull to boot.
        let preloaded = self
            .components
            .iter()
            .filter(|c| c.kind == ComponentKind::Container)
            .map(|c| c.name.clone())
            .collect();
        let volumes = vec![
            PlannedVolume {
                name: "root".into(),
                kind: VolumeKind::Root,
                preloaded_images: Vec::new(),
            },
            PlannedVolume {
                name: "image-store".into(),
                kind: VolumeKind::ImageStore,
                preloaded_images: preloaded,
            },
        ];

        Plan {
            edition: self.edition.name.clone(),
            boot: self.edition.boot,
            layers,
            volumes,
        }
    }
}

#[derive(Debug, Serialize)]
pub struct Plan {
    pub edition: String,
    pub boot: BootSupport,
    pub layers: Vec<PlannedLayer>,
    pub volumes: Vec<PlannedVolume>,
}

#[derive(Debug, Serialize)]
pub struct PlannedVolume {
    pub name: String,
    pub kind: VolumeKind,
    /// Container images baked into the store at build time (rspacefs
    /// layer dirs + verity manifests, mountable in place).
    pub preloaded_images: Vec<String>,
}

#[derive(Debug, Clone, Copy, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum VolumeKind {
    /// OS rootfs (boot-template-stormcos-<release>).
    Root,
    /// Preloaded rspacefs layer store served by the node registry head
    /// (image-store-stormcos-<release>).
    ImageStore,
}

#[derive(Debug, Serialize)]
pub struct PlannedLayer {
    pub name: String,
    pub kind: LayerKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum LayerKind {
    /// squashfs + dm-verity immutable rootfs (stormbase heritage).
    VerityBase,
    /// /lib/modules + /lib/firmware extracted from vendor RPMs, MOK-signed.
    Driver,
    /// Edition binaries + preloaded containers + default config.
    Edition,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn editions_dir() -> std::path::PathBuf {
        std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../editions")
    }

    #[test]
    fn all_shipped_editions_parse_and_plan() {
        let mut seen = 0;
        for entry in std::fs::read_dir(editions_dir()).unwrap() {
            let path = entry.unwrap().path();
            if path.extension().is_none_or(|e| e != "toml") {
                continue;
            }
            let spec =
                EditionSpec::load(&path).unwrap_or_else(|e| panic!("{}: {e}", path.display()));
            let plan = spec.plan();
            assert_eq!(plan.layers.first().unwrap().name, "base");
            assert!(plan.layers.last().unwrap().name.starts_with("edition/"));
            seen += 1;
        }
        assert_eq!(seen, 1, "one edition ships: kubernetes");
    }

    #[test]
    fn kubernetes_edition_supports_both_boot_paths() {
        let spec = EditionSpec::load(editions_dir().join("kubernetes.toml")).unwrap();
        assert_eq!(spec.edition.boot, BootSupport::Mixed);
        assert!(spec.components.iter().any(|c| c.name == "kubelet"));
        assert!(
            spec.components
                .iter()
                .any(|c| c.name == "stormblock-server")
        );
    }

    #[test]
    fn plan_preloads_all_containers_into_image_store() {
        let spec = EditionSpec::load(editions_dir().join("kubernetes.toml")).unwrap();
        let plan = spec.plan();
        assert_eq!(plan.volumes.len(), 2, "root + image-store");
        let store = &plan.volumes[1];
        assert_eq!(store.name, "image-store");
        for img in ["cilium-agent", "multus", "stormblock-csi", "ironprom"] {
            assert!(
                store.preloaded_images.iter().any(|i| i == img),
                "{img} must be preloaded — nodes never pull to boot"
            );
        }
    }

    #[test]
    fn openshift_shape_node_agents_systemd_control_plane_static_pods() {
        // OpenShift shape always wins: kubelet/kube-proxy are systemd-unit
        // node binaries; control plane + etcd are kubelet-managed static-pod
        // containers (containerized rustkube/fastetcd).
        let spec = EditionSpec::load(editions_dir().join("kubernetes.toml")).unwrap();
        let by = |n: &str| spec.components.iter().find(|c| c.name == n).cloned();
        for (name, src, kind, run) in [
            ("kubelet", "repo:rustkube-node", ComponentKind::Binary, RunMechanism::SystemdUnit),
            ("kube-proxy", "repo:rustkube-node", ComponentKind::Binary, RunMechanism::SystemdUnit),
            ("kube-apiserver", "repo:rustkube", ComponentKind::Container, RunMechanism::StaticPod),
            ("etcd", "repo:fastetcd", ComponentKind::Container, RunMechanism::StaticPod),
        ] {
            let c = by(name).unwrap_or_else(|| panic!("{name} missing"));
            assert_eq!(c.kind, kind, "{name} kind");
            assert_eq!(c.source, src, "{name} source");
            assert_eq!(c.run, Some(run), "{name} run");
        }
    }

    #[test]
    fn every_component_declares_a_run_mechanism() {
        let spec = EditionSpec::load(editions_dir().join("kubernetes.toml")).unwrap();
        for c in &spec.components {
            assert!(c.run.is_some(), "{} has no run mechanism", c.name);
        }
    }
}
