# Ansible — hypervisor networking, host preparation, RKE2

Ansible owns configuration inside machines that already exist: hypervisor
bridges, guest interfaces, kernel settings, storage disks, and the RKE2
servers themselves.

Every role has to be safe to run twice. A second run reporting no changes is
the property that makes this layer trustworthy, because it is the difference
between automation you can re-run during an incident and a script you are
afraid of.

## Layout

```text
inventories/
  example/            hosts and group variables generated from the environment config
playbooks/
  prepare-proxmox.yml       bridges, VLAN sub-interfaces, NAT, forwarding
  prepare-nodes.yml         packages, kernel modules, sysctls, swap, iSCSI
  prepare-longhorn-disks.yml  filesystem and UUID mount for the storage disk
  bootstrap-rke2.yml        first server, then the remaining two
roles/
  common/             packages, sysctls, swap state, iSCSI
  proxmox_network/    bridges and VLAN sub-interfaces at the fabric MTU
  rke2_server/        node configuration, install, service, kubeconfig
  longhorn_disk/      device allowlist, filesystem, UUID mount
```

## Contract

| Concern | Rule |
| --- | --- |
| Host networking | Applied `serial: 1` with a config backup taken first and connectivity re-tested before moving to the next host. Reconfiguring three hypervisors in parallel can remove the path you are managing them over |
| Storage disks | An explicit device allowlist, and a required confirmation variable. Formatting is destructive and must never be reachable by accident |
| Mounts | By filesystem UUID, never by kernel device name. Device names depend on discovery order |
| RKE2 node identity | `node-ip` on the pod fabric, `advertise-address` on the control fabric. Both derived from the node's entry in the environment configuration |
| Cluster token | Read from a secret store at run time. Never templated into a file that version control can see |
| Kubeconfig | Mode `0600`. The RKE2 default of `0644` makes cluster-admin readable by every local user |
| Join path | The second and third servers register through the load balancer's supervisor endpoint, so joining does not depend on the first node still being reachable |

## Ordering that matters

`prepare-nodes.yml` must complete before `bootstrap-rke2.yml`, because RKE2
inherits kernel settings rather than setting them. Two in particular are
preconditions rather than tuning:

- IP forwarding, without which pod traffic cannot cross a node.
- A kernel new enough for eBPF-based service forwarding, which is checked
  rather than assumed, since the failure appears at cluster bootstrap and looks
  like a CNI problem.

The MTU test also belongs here, before any workload exists. A fabric that
drops large packets while answering `ping` produces application-level symptoms
weeks later.

## Current state

The playbook set, role responsibilities and the invariants above are
specified; the Ansible sources are not yet committed. See the deployment
sequence in the [project README](../README.md).
