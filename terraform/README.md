# Terraform — underlay and virtual machines

Terraform owns everything that exists before an operating system boots: the
private fabrics, the external load balancer, and the three virtual machines
with their interfaces and disks.

The boundary is deliberate. Terraform creates resources that have an identity
in a provider's API. Configuration *inside* a machine belongs to Ansible, and
anything inside Kubernetes belongs to Helmfile or a manifest. Where two tools
could plausibly own something, the rule is that the one which can destroy it
owns it.

## Layout

```text
modules/
  underlay-network/   private L2 fabrics, subnets, L4 load balancer, health checks
  proxmox-rke2-vm/    one VM: three NICs, MTU, OS disk, dedicated storage disk
environments/
  <env>/              one directory per environment, selected by PLATFORM_ENV
```

## What the modules must produce

| Module | Creates | Reads from |
| --- | --- | --- |
| `underlay-network` | Two tagged L2 fabrics at MTU 1400, one subnet each; an L4 load balancer with four TCP services and TCP health checks, backed by the node control-fabric addresses | `networks` and `loadBalancer` in the environment configuration |
| `proxmox-rke2-vm` | One VM per failure domain, three NICs mapped to the egress, control and pod bridges, an OS disk, and a second disk reserved for Longhorn | `failureDomains` and `nodes` |

## Contract

Every value comes from the environment configuration described in
[`config/README.md`](../config/README.md). Nothing is hard-coded: not a
hostname, not an address, not a VLAN identifier, not a disk size.

- **State is remote and locked.** State contains addresses and resource
  identifiers for a whole environment, so it is never committed. See
  [`.gitignore`](../.gitignore).
- **Credentials arrive from the environment.** Provider tokens come from
  environment variables or a secret manager, never from a `.tfvars` file in
  version control.
- **Destroy is guarded.** Replacing a fabric or a load balancer detaches every
  node at once. Those resources carry lifecycle guards so that an accidental
  replacement fails the plan rather than the cluster.
- **MTU is set here, once.** 1400 has to hold at the fabric, the bridge, the
  guest interface and the CNI. This is the first of those four places, and the
  value is read from configuration so the four cannot disagree.

## Preconditions this layer does not automate

Some provider operations have no safe API path and are documented as
preconditions instead of being pretended away:

- Physical attachment of a host to a private L2 fabric, where that is done
  through a provider's hardware console.
- Initial hypervisor installation and its management network.

A precondition that is written down is an operational step. A precondition
hidden inside automation that half-performs it is an outage.

## Current state

The module interfaces and the environment contract above are specified; the
Terraform sources are not yet committed. The deployment sequence in the
[project README](../README.md) describes the stage this layer performs.
