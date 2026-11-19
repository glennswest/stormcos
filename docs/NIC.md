# Host NICs at runtime: settings, state and counters (#959)

Owner, 2026-11-14: "We need card settings and card stats and counters for all
cards. needing to use a preboot tool for ifconfig stuff is horrid." A running
node owns its NICs, every card and every port, with no shell and no ethtool
binary. stormbootx keeps only what the preboot needs (the boot NIC up, the FEC
pin at boot).

| piece | who | issue | state |
|---|---|---|---|
| The rule for FEC: 25G → RS, pinned by our end on a module insert or a link drop; `/etc/stormcos/port-fec.toml` | stormpump (the one writer per host port, every flavour, #958 A); the file is stormcos's | stormpump#235, #958 | file shipped (018ab49); pin open |
| A `NetworkPort` object per physical port (`network.storm.io/v1alpha1`, cluster-scoped, `<node>-<ifname>`, `kubectl get np`; stormpump docs/ports.md): `spec` is the wanted settings (FEC, autoneg, speed, MTU, pause, rings, offloads), `status` the live state and the module | stormpump, as the controller; the CRD is defined in its repo | stormpump#236 | built; shipped via #960 |
| Per-port metrics (link, speed, FEC, FEC corrected/uncorrected, rx/tx, errors, drops, pause, module temperature/power) scraped by the node's ironprom | stormpump serves them; stormcos adds the ironprom job and the check-metrics row | stormpump#236 | open |
| The node's Network page (settings edited as a `spec` patch) and a Network graph panel over ironprom | stormconsole | stormconsole#336 | built (stormconsole@a915fb0) |
| `testhost nic <machine>`; install/upgrade verdicts flag a down or non-RS 25G port by name | stormcentral | stormcentral#1397 | open |
| `stormport` in the stormpump image (`/usr/lib/stormport`, its own root) and its boot.d unit `62-stormport`: `/run/stormpump` ro then `ports.d` rw, tier-0 ro, host network, metrics on `127.0.0.1:9112`; the CRD (`99-networkport-crds.yaml`) and stormpump's role (`99-stormport.yaml`), both verbatim but for the addon label; the `kube-system/stormport` token; ironprom's `stormport` job and the check-metrics row | stormcos | #960 | built |
| RBAC for the console: `networkports` get/list/watch on its own role (`89-stormconsole.yaml`, copied from stormconsole's `deploy/rbac/stormconsole.yaml`); a `spec` change is a patch as the signed-in user. `stormcentral:checks` lists them (#960) | stormcos | #959 | built |

Counters go to ironprom, the time-series store cadvisor already feeds. cadvisor
sees containers and network namespaces, not the physical ports' PHY and FEC
counters, so the port owner exports those.

**stormport has the full capability set** today, like every node service: boot.d
has no directive to drop them (stormpump README, `Spec.caps`: node services
keep the default). It uses none: it never writes a port and opens only its
binds. What limits it is what it can reach: its own root, `ports.json`,
`ports.d` and tier-0 read-only.
