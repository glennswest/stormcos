# Host NICs at runtime: settings, state and counters (#959)

Owner, 2026-11-14: "We need card settings and card stats and counters for all
cards. needing to use a preboot tool for ifconfig stuff is horrid." A running
node owns its NICs, every card and every port, with no shell and no ethtool
binary. stormbootx keeps only what the preboot needs (the boot NIC up, the FEC
pin at boot).

| piece | who | issue | state |
|---|---|---|---|
| The rule for FEC: 25G → RS, pinned by our end on a module insert or a link drop; `/etc/stormcos/port-fec.toml` | stormpump (the one writer per host port, every flavour, #958 A); the file is stormcos's | stormpump#235, #958 | file shipped (018ab49); pin open |
| A `NetworkPort` object per physical port (suggested `network.storm.io/v1alpha1`, cluster-scoped, `spec.node`): `spec` is the wanted settings (FEC, autoneg, speed, MTU, pause, rings, offloads), `status` the live state and the module | stormpump, as the controller; the CRD is defined in its repo | stormpump#236 | open |
| Per-port metrics (link, speed, FEC, FEC corrected/uncorrected, rx/tx, errors, drops, pause, module temperature/power) scraped by the node's ironprom | stormpump serves them; stormcos adds the ironprom job and the check-metrics row | stormpump#236 | open |
| The node's Network page (settings edited as a `spec` patch) and a Network graph panel over ironprom | stormconsole | stormconsole#336 | open |
| `testhost nic <machine>`; install/upgrade verdicts flag a down or non-RS 25G port by name | stormcentral | stormcentral#1397 | open |
| The CRD copied verbatim into the apiserver's manifests; RBAC for the controller (networkports get/list/watch/create/patch, networkports/status patch), the console (read, patch spec) and `stormcentral:checks` (read); the controller's token mint and its unit, if it is not PID 1 | stormcos | #959 | after stormpump#236 |

Counters go to ironprom, the time-series store cadvisor already feeds. cadvisor
sees containers and network namespaces, not the physical ports' PHY and FEC
counters, so the port owner exports those.
