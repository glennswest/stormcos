# Test machines, and how a session gets one (#183)

A component session never provisions a machine itself. It has no root, no ssh
to pve or to a node, and it must not have either. Every test machine is
**stormcentral's**: registered there, installed by it, leased through it, and
torn down by it. A session asks stormcentral with its agent token, and gets
back a machine that is installed, registered and its own until the lease ends.

`scripts/make-testbed.sh`, which made pve VMs over `ssh root@pve`, is gone
(#183). It predated stormcentral's test machines and was usable only by
someone with root on pve.

## The route

| step | who | how |
|---|---|---|
| **choose** the machines | the master (layout) and the owner (which hardware is a test machine, stormcentral#83) | `stormcentral testhost list`: every registered machine, its role, address, default flavor and last install |
| **register** a new one | the master, through stormcentral | a `test` testhost. A pve VM (pvetest*) is created by its first install (#208); hardware is reached through its BMC |
| **install** a release on it | the master, or a session through a lease | `stormcentral testhost install <machine> <release>`: boothost repoint, wipe by boot intent, power through the BMC or pve API, checks and probes. No ssh anywhere |
| **run** a suite | a component session | `stormcentral test run <component> <suite> [--tag <machine>]`: the image is built and pushed by stormcentral, run as a Job on the machine per docs/test-standard.md |
| **hold** machines for longer work | a component session | `stormcentral testhost lease <machine \| any:pve \| any:hardware> --count N --for <minutes> --why …`: waits in line; `renew` a `--renewable` lease, `release` |
| **tear down** | stormcentral | pve test VMs are destroyed after use (owner, stormcentral#392), and the next install makes them again. Hardware is reinstalled, never repurposed by hand |

**Privileges a session needs:** the agent token at
`/etc/stormcentral/agent-token`, and nothing else. Power, wipes and installs
happen inside stormcentral, as the master's actions or under a lease.

**Isolation:** an install wipes the machine (a fresh slab: "nothing from an
earlier install" is one of its checks), so no run sees another's state. A lease
or an install holds the machine; other runs wait in its line
(`stormcentral testhost leases` shows who holds what and who is waiting).

**Ownership:**
- the machines and their layout are the master's;
- what is a test machine is the owner's;
- a session owns only its lease and its runs.

No existing host is repurposed implicitly. A machine becomes a test machine by
being registered as one.

## The flowsdn pair

flowsdn's two-node acceptance (flowsdn#291, #296) runs on **pvetest1 +
pvetest2** (stormcentral#383, decided by the master). The pair carries **the
flavor under test on both**: a `-flowsdn` release for a flowsdn run, the plain
one for cilium. A testhost's `flavor` is only its default. Installs wipe, so
nothing carries over between a cilium run and a flowsdn run.

- **One node at a time, today:** `stormcentral testhost install pvetest2 11.88-flowsdn`,
  then `stormcentral test run flowsdn short --tag pvetest2`.
- **The pair, held together:** `stormcentral testhost lease any:pve --count 2 --for … --why …`.
- **The two nodes as one cluster** (a run across nodes) is stormcentral#360. It
  installs both, forms the cluster through stormcluster, runs, and releases.
  Until it lands, the pair is two single-node installs of the flowsdn flavor.

If both flavors are ever needed at once, a pvetest3 is added the same way
(stormcentral#383, option 1).
