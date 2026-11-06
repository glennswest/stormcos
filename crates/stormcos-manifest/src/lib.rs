//! Node manifest: the single declarative node config for stormcos nodes.
//!
//! This is the MachineConfig equivalent (gap analysis §1.1: MCO collapses into
//! "TOML manifest + rspacefs layer-swap / stormblock clone-swap-reboot per pool").
//! One file per node, delivered by CloudID at provision time and updated by
//! platform-version-operator / stormos pool rollouts. Loaded from
//! `/state/config/stormcos.toml` on the node.
//!
//! Schema rules:
//! - Unknown keys are rejected (`deny_unknown_fields`): a typo in declarative
//!   node config must fail loudly at parse time, not silently no-op.
//! - Every section other than `[node]` has defaults; the minimal valid
//!   manifest is `[node]` with `hostname` and `edition`.

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::Path;

pub const DEFAULT_PATH: &str = "/state/config/stormcos.toml";

#[derive(Debug, thiserror::Error)]
pub enum ManifestError {
    #[error("failed to read manifest: {0}")]
    Io(#[from] std::io::Error),
    #[error("failed to parse manifest: {0}")]
    Parse(#[from] toml::de::Error),
    #[error("invalid manifest: {0}")]
    Invalid(String),
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NodeManifest {
    pub node: Node,
    #[serde(default)]
    pub boot: Boot,
    #[serde(default)]
    pub network: Network,
    #[serde(default)]
    pub update: Update,
    /// Kubernetes edition: kubelet settings surfaced through the manifest.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kubelet: Option<Kubelet>,
    /// Kubernetes edition: CRI-O settings (version-locked to the K8s rebase).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub crio: Option<Crio>,
    /// Node registry head (rspace_registry over the preloaded image-store
    /// volume). Defaults apply when the section is absent — every node
    /// runs the head; images in the store never need a network pull.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub registry: Option<Registry>,
    /// Fork-host role: stormfork sizing knobs.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stormfork: Option<Stormfork>,
    /// Storage role: stormblock server; other nodes: client-side hints.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stormblock: Option<Stormblock>,
    /// Device bindings (storage-role NVMe/SAS, GPU passthrough nodes).
    #[serde(default, rename = "vfio", skip_serializing_if = "Vec::is_empty")]
    pub vfio: Vec<VfioBinding>,
    /// The node's place in a cluster (#268, #38): written by stormcluster when
    /// the node joins, is promoted, demoted or split, and read by stormpump to
    /// choose its boot.d start lines (`start … roles=sno,master`,
    /// stormpump#88). Absent means a single-node cluster.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cluster: Option<Cluster>,
    /// `[kernel]`: the optional kernel module images this node takes (#276).
    /// Absent means none: the core `modules` image only.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub kernel: Option<Kernel>,
}

/// `[kernel]`: which optional module images the node takes from the forge
/// and mounts beside the core set (#254, #276). Owner, 2026-10-09: **only when
/// asked**. A node whose hardware matches a module in an image it does not
/// take *offers* it (a Node condition, "GPU present, the gpu image is not
/// taken"); setting `optional = ["gpu"]` here (written by sc, the console or
/// stormcluster) is what takes it. Nothing is pulled behind anyone's back.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kernel {
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub optional: Vec<OptionalModules>,
}

/// An optional module image, by its golden's name (build-goldens.sh's
/// modsplit: `gpu` is GPU drivers and their firmware, `misc` the wireless,
/// sound and the rest a server does not need).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum OptionalModules {
    Gpu,
    Misc,
}

impl OptionalModules {
    /// The golden's name.
    pub fn golden(self) -> &'static str {
        match self {
            OptionalModules::Gpu => "gpu",
            OptionalModules::Misc => "misc",
        }
    }

    /// Where the image mounts, where the core `modules` image's links point
    /// (build-goldens.sh's modsplit).
    pub fn mount(self) -> &'static str {
        match self {
            OptionalModules::Gpu => "/usr/lib/kernel-gpu",
            OptionalModules::Misc => "/usr/lib/kernel-wireless",
        }
    }
}

/// `[cluster]`: what stormcluster records about this node's membership.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Cluster {
    /// One role or several (`role = "master"`, or `role = ["master", "forge"]`).
    /// Absent means `sno`.
    #[serde(default, skip_serializing_if = "Roles::is_empty")]
    pub role: Roles,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cluster_name: Option<String>,
    /// The cluster's apiserver endpoint (the stormlb VIP, #47).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub endpoint: Option<String>,
    /// `sha256:<hex>` of the cluster CA this node trusts.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ca_pin: Option<String>,
}

impl Cluster {
    /// The roles in force: `sno` when none is recorded.
    pub fn roles(&self) -> Vec<Role> {
        let r = self.role.as_slice();
        if r.is_empty() { vec![Role::Sno] } else { r.to_vec() }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Role {
    Sno,
    Master,
    Worker,
    Storage,
    /// Serves boot images and claims to other machines (#187, stormblock#287).
    Forge,
}

/// `role` as TOML writes it: one string or a list.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum Roles {
    One(Role),
    Many(Vec<Role>),
}

impl Default for Roles {
    fn default() -> Self {
        Roles::Many(Vec::new())
    }
}

impl Roles {
    pub fn as_slice(&self) -> &[Role] {
        match self {
            Roles::One(r) => std::slice::from_ref(r),
            Roles::Many(v) => v,
        }
    }
    pub fn is_empty(&self) -> bool {
        self.as_slice().is_empty()
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Node {
    pub hostname: String,
    /// Edition this node boots (one ships: kubernetes).
    pub edition: Edition,
    /// Rollout pool; platform-version-operator drives upgrades per pool.
    #[serde(default = "default_pool")]
    pub pool: String,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub labels: BTreeMap<String, String>,
}

fn default_pool() -> String {
    "default".into()
}

/// One edition ships: kubernetes. Node roles (stormblock server, stormfork
/// host) are activated by manifest sections, not separate editions.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Edition {
    Kubernetes,
}

/// Every node roots on a stormblock volume via ublk (`root=/dev/ublkb0`):
/// a per-machine COW snapshot of the release image volume. `mode` is the
/// steady-state *backing* of that volume; upgrade = clone-swap-reboot and
/// rollback = retained snapshot in both modes.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Boot {
    /// local: root volume lives on this node's slab-formatted media.
    /// netboot: root volume stays on a remote stormblock server (diskless).
    #[serde(default)]
    pub mode: BootMode,
    /// Rollback depth: stormblock snapshots retained per node.
    /// Minimum 1 — never GC the fallback.
    #[serde(default = "default_keep_releases")]
    pub keep_releases: u32,
    /// RAID1 flow-over (mode = local only): first boot runs from the
    /// ISO/remote source immediately, while the local disk is slab-formatted
    /// and added as a RAID1 member syncing in the background — the node is
    /// installed without ever blocking on a copy.
    #[serde(default = "default_true")]
    pub flow_to_local: bool,
}

impl Default for Boot {
    fn default() -> Self {
        Self {
            mode: BootMode::default(),
            keep_releases: default_keep_releases(),
            flow_to_local: true,
        }
    }
}

fn default_keep_releases() -> u32 {
    2
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum BootMode {
    #[default]
    Local,
    Netboot,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Network {
    /// The pod network this node runs (#245): stormpump's `network=` start
    /// condition reads it (stormpump#88). Absent: the image's own.
    #[serde(default, rename = "type", skip_serializing_if = "Option::is_none")]
    pub network_type: Option<NetworkType>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub interface: Option<String>,
    #[serde(default)]
    pub mode: NetworkMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub address: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gateway: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub dns: Vec<String>,
    // The rest of what stormpump reads (#28, stormpump docs/network.md "Keys"):
    // the manifest is deny_unknown_fields, so anything stormpump accepts and
    // this crate did not made every other reader refuse the whole file.
    /// The DHCP budget after the carrier wait; stormpump clamps it to 1-300.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dhcp_timeout_secs: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mtu: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub domain: Option<String>,
    /// Whether a learned (DHCP) router may become the node's default route.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_route: Option<bool>,
    /// The kernel driver of the device, when its name is not known.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub driver: Option<String>,
    /// Every other NIC on the node: `[[network.interfaces]]`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub interfaces: Vec<NetworkInterface>,
}

/// One `[[network.interfaces]]` entry: what stormpump configures on a NIC
/// other than the boot one (stormpump docs/network.md). `name` and `driver`
/// narrow each other; stormpump enforces that a static address needs an exact
/// name. Bridges, VLANs and bonds are not here yet (#248, #249).
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NetworkInterface {
    /// An exact interface name, or one ending in `*` for a prefix.
    #[serde(default, alias = "interface", skip_serializing_if = "Option::is_none")]
    pub name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub driver: Option<String>,
    #[serde(default)]
    pub mode: NetworkMode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub address: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub addresses: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gateway: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default_route: Option<bool>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub dns: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub domain: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mtu: Option<u32>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum NetworkType {
    Cilium,
    Flowsdn,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum NetworkMode {
    #[default]
    Dhcp,
    Static,
    /// Link only, no address (a bond member, a port a workload claims, a
    /// storage port that must not lease on a LAN). stormpump also reads it as
    /// `link` or `none`.
    #[serde(alias = "link", alias = "none")]
    Up,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Update {
    /// Release channel followed by this node's pool.
    #[serde(default = "default_channel")]
    pub channel: String,
    /// Whether the version operator may reboot this node without an operator
    /// ack (control-plane pools typically set false).
    #[serde(default = "default_true")]
    pub auto_reboot: bool,
}

impl Default for Update {
    fn default() -> Self {
        Self {
            channel: default_channel(),
            auto_reboot: true,
        }
    }
}

fn default_channel() -> String {
    "stable".into()
}

fn default_true() -> bool {
    true
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kubelet {
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub node_labels: BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_pods: Option<u32>,
    /// Escape hatch; prefer first-class fields as they grow.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub extra_args: Vec<String>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Crio {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pause_image: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub registry_mirrors: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Registry {
    /// Where the node registry head listens (CRI-O points here).
    #[serde(default = "default_registry_listen")]
    pub listen: String,
    /// Upstream mirrors for pull-through; a miss lands in the store as
    /// extracted rspacefs layers + verity manifests — ready to mount.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub mirrors: Vec<String>,
}

impl Default for Registry {
    fn default() -> Self {
        Self {
            listen: default_registry_listen(),
            mirrors: Vec::new(),
        }
    }
}

fn default_registry_listen() -> String {
    "127.0.0.1:5000".into()
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Stormfork {
    /// Guest template cache budget (rspacefs), GiB.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub template_cache_gib: Option<u64>,
    /// Clone density limit for this host.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub max_clones: Option<u32>,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Stormblock {
    /// Nothing reads this: the engine runs on every node, and a storage node is
    /// `[cluster] role` holding `storage` (stormcos#809). Still parsed, so a
    /// manifest that sets it keeps loading.
    #[serde(default)]
    pub server: bool,
    /// nvme-tcp portal addresses (client discovery override; CloudID
    /// normally supplies these).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub portals: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct VfioBinding {
    /// PCI address, e.g. "0000:03:00.0".
    pub pci_address: String,
    #[serde(default = "default_vfio_driver")]
    pub driver: String,
}

fn default_vfio_driver() -> String {
    "vfio-pci".into()
}

impl NodeManifest {
    pub fn parse(s: &str) -> Result<Self, ManifestError> {
        let manifest: Self = toml::from_str(s)?;
        manifest.validate()?;
        Ok(manifest)
    }

    pub fn load(path: impl AsRef<Path>) -> Result<Self, ManifestError> {
        Self::parse(&std::fs::read_to_string(path)?)
    }

    fn validate(&self) -> Result<(), ManifestError> {
        if self.node.hostname.is_empty() {
            return Err(ManifestError::Invalid("node.hostname is empty".into()));
        }
        if self.boot.keep_releases < 1 {
            return Err(ManifestError::Invalid(
                "boot.keep_releases must be >= 1 (rollback target must survive GC)".into(),
            ));
        }
        // Cold-start rule (issue #4): the cluster must self-host before
        // netboot exists — stormblock server nodes cannot depend on
        // stormblock to boot.
        if self.stormblock.as_ref().is_some_and(|s| s.server) && self.boot.mode == BootMode::Netboot
        {
            return Err(ManifestError::Invalid(
                "stormblock server role requires boot.mode = \"local\" (cold-start self-hosting rule)"
                    .into(),
            ));
        }
        if let Some(k) = &self.kernel {
            let mut seen = std::collections::BTreeSet::new();
            for o in &k.optional {
                if !seen.insert(*o) {
                    return Err(ManifestError::Invalid(format!(
                        "kernel.optional names {} twice",
                        o.golden()
                    )));
                }
            }
        }
        if self.network.mode == NetworkMode::Static && self.network.address.is_none() {
            return Err(ManifestError::Invalid(
                "network.mode = \"static\" requires network.address".into(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn example() -> String {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../config/stormcos.example.toml"
        );
        std::fs::read_to_string(path).expect("example manifest exists")
    }

    #[test]
    fn parses_example_manifest() {
        let m = NodeManifest::parse(&example()).unwrap();
        assert_eq!(m.node.edition, Edition::Kubernetes);
        assert_eq!(m.boot.mode, BootMode::Netboot);
        assert!(m.kubelet.is_some());
    }

    #[test]
    fn cluster_role_absent_is_sno() {
        let m = NodeManifest::parse("[node]\nhostname = \"n1\"\nedition = \"kubernetes\"\n").unwrap();
        assert!(m.cluster.is_none());
        assert_eq!(Cluster::default().roles(), vec![Role::Sno]);
    }

    #[test]
    fn cluster_role_one_or_many_round_trips() {
        let m = NodeManifest::parse(
            r#"
            [node]
            hostname = "n1"
            edition = "kubernetes"
            [cluster]
            role = "worker"
            cluster_name = "lab"
            endpoint = "https://192.168.16.50:6443"
            ca_pin = "sha256:abcd"
            [network]
            type = "flowsdn"
            "#,
        )
        .unwrap();
        let c = m.cluster.clone().unwrap();
        assert_eq!(c.roles(), vec![Role::Worker]);
        assert_eq!(c.cluster_name.as_deref(), Some("lab"));
        assert_eq!(m.network.network_type, Some(NetworkType::Flowsdn));
        let again = NodeManifest::parse(&toml::to_string(&m).unwrap()).unwrap();
        assert_eq!(again.cluster, m.cluster);
        assert_eq!(again.network.network_type, Some(NetworkType::Flowsdn));

        let m = NodeManifest::parse(
            "[node]\nhostname = \"n1\"\nedition = \"kubernetes\"\n[cluster]\nrole = [\"master\", \"forge\"]\n",
        )
        .unwrap();
        assert_eq!(m.cluster.unwrap().roles(), vec![Role::Master, Role::Forge]);
    }

    #[test]
    fn cluster_rejects_unknown_roles_and_keys() {
        let base = "[node]\nhostname = \"n1\"\nedition = \"kubernetes\"\n";
        assert!(NodeManifest::parse(&format!("{base}[cluster]\nrole = \"captain\"\n")).is_err());
        assert!(NodeManifest::parse(&format!("{base}[cluster]\nrole = \"sno\"\ncolour = 1\n")).is_err());
    }

    #[test]
    fn minimal_manifest() {
        let m = NodeManifest::parse(
            r#"
            [node]
            hostname = "n1"
            edition = "kubernetes"
            "#,
        )
        .unwrap();
        assert_eq!(m.node.pool, "default");
        assert_eq!(m.boot.keep_releases, 2);
        assert_eq!(m.boot.mode, BootMode::Local);
    }

    #[test]
    fn rejects_unknown_keys() {
        let err = NodeManifest::parse(
            r#"
            [node]
            hostname = "n1"
            edition = "kubernetes"
            hostnme_typo = "oops"
            "#,
        )
        .unwrap_err();
        assert!(matches!(err, ManifestError::Parse(_)));
    }

    #[test]
    fn rejects_netboot_stormblock_server() {
        let err = NodeManifest::parse(
            r#"
            [node]
            hostname = "s1"
            edition = "kubernetes"
            [boot]
            mode = "netboot"
            [stormblock]
            server = true
            "#,
        )
        .unwrap_err();
        assert!(matches!(err, ManifestError::Invalid(_)));
    }

    #[test]
    fn rejects_zero_keep_releases() {
        let err = NodeManifest::parse(
            r#"
            [node]
            hostname = "n1"
            edition = "kubernetes"
            [boot]
            keep_releases = 0
            "#,
        )
        .unwrap_err();
        assert!(matches!(err, ManifestError::Invalid(_)));
    }

    #[test]
    fn network_reads_what_stormpump_reads() {
        // stormpump docs/network.md's example, plus the single-form keys (#28).
        let m = NodeManifest::parse(
            r#"
            [node]
            hostname = "n1"
            edition = "kubernetes"
            [network]
            dhcp_timeout_secs = 15
            mtu = 1500
            domain = "g16.lo"
            default_route = true
            driver = "igb"

            [[network.interfaces]]
            name    = "enp1s0f0"
            mode    = "static"
            address = "10.10.0.20/24"
            mtu     = 9000

            [[network.interfaces]]
            driver  = "mlx5_core"
            mode    = "dhcp"

            [[network.interfaces]]
            interface = "eno2"
            mode = "link"

            [[network.interfaces]]
            name = "ens*"
            mode = "up"
            default_route = false
            addresses = ["10.0.0.5/24", "fd00::5/64"]
            "#,
        )
        .unwrap();
        let n = m.network;
        assert_eq!(n.dhcp_timeout_secs, Some(15));
        assert_eq!(n.default_route, Some(true));
        assert_eq!(n.interfaces.len(), 4);
        assert_eq!(n.interfaces[0].mtu, Some(9000));
        assert_eq!(n.interfaces[1].driver.as_deref(), Some("mlx5_core"));
        assert_eq!(n.interfaces[2].name.as_deref(), Some("eno2"));
        assert_eq!(n.interfaces[2].mode, NetworkMode::Up);
        assert_eq!(n.interfaces[3].mode, NetworkMode::Up);
        // Still strict: a key nobody reads is refused.
        let err = NodeManifest::parse(
            "[node]\nhostname = \"n1\"\nedition = \"kubernetes\"\n[[network.interfaces]]\nnmae = \"eth0\"\n",
        );
        assert!(err.is_err(), "a misspelt key is still refused");
    }

    #[test]
    fn kernel_optional_is_asked_for_by_name() {
        let base = "[node]\nhostname = \"n1\"\nedition = \"kubernetes\"\n";
        // Absent: the core modules only.
        assert!(NodeManifest::parse(base).unwrap().kernel.is_none());
        let m = NodeManifest::parse(&format!("{base}[kernel]\noptional = [\"gpu\"]\n")).unwrap();
        let k = m.kernel.clone().unwrap();
        assert_eq!(k.optional, vec![OptionalModules::Gpu]);
        assert_eq!(k.optional[0].golden(), "gpu");
        assert_eq!(k.optional[0].mount(), "/usr/lib/kernel-gpu");
        assert_eq!(OptionalModules::Misc.mount(), "/usr/lib/kernel-wireless");
        // Round-trips through the writer (sc, the console, stormcluster).
        let again = NodeManifest::parse(&toml::to_string(&m).unwrap()).unwrap();
        assert_eq!(again.kernel, m.kernel);
        // Strict: an image that does not exist, a repeat, a misspelt key.
        assert!(NodeManifest::parse(&format!("{base}[kernel]\noptional = [\"nvidia\"]\n")).is_err());
        assert!(NodeManifest::parse(&format!("{base}[kernel]\noptional = [\"gpu\", \"gpu\"]\n")).is_err());
        assert!(NodeManifest::parse(&format!("{base}[kernel]\noptinal = [\"gpu\"]\n")).is_err());
    }

    #[test]
    fn manifest_roundtrips() {
        let m = NodeManifest::parse(&example()).unwrap();
        let s = toml::to_string(&m).unwrap();
        let m2 = NodeManifest::parse(&s).unwrap();
        assert_eq!(m.node.hostname, m2.node.hostname);
        assert_eq!(m.vfio.len(), m2.vfio.len());
    }
}
