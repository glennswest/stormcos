# install-config.yaml: first-boot input to a node (#82)

**Owner, 2026-09-29:** an OpenShift-shaped `install-config.yaml` that "gives
initial install info … ssh, and any registry info if needed". All nodes start
as single-node clusters (SNOs), and clusters are made in a day-2 operation,
so the file never forms a cluster. **Owner, 2026-10-02:** it is written by
**storminstall**, a cross-platform TUI.

## The path, end to end

| step | who | where | state |
|---|---|---|---|
| Schema and validation | storminstall | `crates/install-config` (serde, serde_yaml, thiserror; unknown keys round-trip) | done |
| Write it into the boot ISO | storminstall | `\stormboot\install-config.yaml` on the media's ESP, beside `stormboot.conf` (storminstall `docs/config-slot.md`) | done |
| Carry it from the media to the node | stormbootx (+ the initramfs) | lands in `/state/config/install-config.yaml`, beside `stormcos.toml`, on first boot only | stormbootx#79 (open; the carrier is stormbootx's choice) |
| Apply it on first boot | stormpump | `sshKey` → login keys; `pullSecret` and registry settings; this host from `hosts[]` by `bootMACAddress` (name, interface, static address or DHCP) | stormpump#78 (open) |
| `apiToken` as an admin bearer | rustkube (apiserver) | `sc` and the console log in with it | with stormpump#78 |
| `options` → `Option` resources enabled once | stormcos-options | #128 | open |
| Forge role, network type | storminstall#7, #187; #245 | read from the same file | open |

**After the first boot**, nothing re-reads the file. A change goes through the
cluster's own objects. `/state` survives updates, so what was applied stays
applied.

## The fields stormcos uses

| field | used for |
|---|---|
| `metadata.name`, `baseDomain` | the cluster's name and DNS domain |
| `sshKey` | the fedora login container's `authorized_keys`, and the VM default (stormimds) |
| `pullSecret` | the node registry's upstream credentials |
| `apiToken` | an admin bearer for `sc` and the console |
| `networking.networkType` | cilium or flowsdn: the flavor today, the per-node network type later (#245) |
| `options` | optional services enabled at first boot (#128) |
| `hosts[]` | this machine's name, interface and address (by `bootMACAddress`) |

The OpenShift fields stormcos does not act on (`controlPlane`, `compute`,
`platform`, `fips`) are kept and validated by the crate, and ignored on the
node.
