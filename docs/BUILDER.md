# The builder role (#1029)

**Owner, 2026-11-18:** "any stormcos node should be able to run builds."

A stormcos node already has what a build host needs: stormvm (cloud-hypervisor),
a registry that can hold the buildbox2 media golden, volumes for a VM's disk,
and a NIC on the fabric. **builder** is a day-2 role, like master, worker,
storage and forge: chosen on a running node, never at install, and turned off
without a reinstall.

## On the Node, as OpenShift marks roles

There is no separate Machine object. A node's roles are on its `Node`, as
OpenShift does it:

- **The role:** label `node-role.kubernetes.io/builder: ""`. `sc get nodes` and
  `oc get nodes` show it in the ROLES column. Setting it turns the role on,
  removing it turns the role off.
- **What the node offers:** annotation `storm.io/builder`, JSON, written by the
  role's controller and never by a person:

  ```json
  {"ready": true, "slots": 3, "inUse": 1, "cpuPerVm": 4, "memoryPerVm": "8Gi",
   "golden": "media/buildbox2@sha256:…", "message": ""}
  ```

  `slots` comes from the node's free CPU and memory, less what its workloads use.
  `ready` is false while the golden is still being pulled, and once the role is
  being turned off.

## What turning it on does

1. The node's registry pulls `media/buildbox2` from the forge: by replication,
   or on first use (`from: forge`, #271).
2. The controller writes `storm.io/builder` with the slots and `ready: true`.
3. stormcentral picks nodes whose annotation says `ready` with a free slot. It
   creates each build VM as an ordinary `VirtualMachine` in project
   **`storm-build`**: a claim cloned from the golden, a NIC on the node's bridge
   with a DHCP lease, and cloud-init with the ssh key stormcentral's service
   trusts. When the job ends it deletes the VM with its volume
   (stormcentral#1457). The VM is named for the job, so the console and
   `sc get vms -n storm-build` show builds in flight.

**Turning it off drains.** `ready` goes false, so no new builds start, and
running ones finish. The golden stays as a clone source unless the node is told
to drop it.

## Who may do what (`97-storm-build.yaml`)

stormcentral reaches a node's apiserver with its forge-CA client certificate,
as for its checks (`99-stormcentral-checks.yaml`, #572). Its build identity is
the group **`stormcentral:builds`** (the certificate's O):

| where | resources | verbs |
|---|---|---|
| `storm-build` | `virtualmachines` | get, list, watch, create, patch, delete |
| `storm-build` | `virtualmachineinstances` | get, list, watch, delete |
| `storm-build` | `persistentvolumeclaims`, `secrets`, `configmaps` | get, list, create, delete |
| `storm-build` | `events` | get, list, watch |
| cluster | `nodes` | get, list, watch (the role label and the annotation) |

Nothing in any other project, no Node writes and no RBAC.
`deploy/test/builder-rbac.sh` checks exactly this on a real rustkube. Until
stormcentral's certificate carries the group (stormcentral#807), the bindings
grant nothing.

## Who does which part

| piece | where | state |
|---|---|---|
| `storm-build`, stormcentral's build role | stormcos (`97-storm-build.yaml`) | done |
| the controller's reads: every VMI, to count the slots | stormcos (`87-stormcluster.yaml`, #1030) | done |
| the role's controller: label → golden pulled, capacity annotation, drain | stormcluster#115 | open |
| stormcentral schedules build VMs on builder nodes | stormcentral#1457 | open |
| stormcentral's certificate with `stormcentral:builds` | stormcentral#807 | open |
