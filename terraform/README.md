# Terraform

**Status: Planned — v0.2**

Infrastructure provisioning: hypervisor networking and the virtual machines
that become RKE2 nodes.

## Why this is empty

The source implementation was built by hand from a documented procedure. A
procedure describes a system that might exist; code describes one that can be
rebuilt. Converting the former into the latter is
[v0.2](../ROADMAP.md) work, and it deliberately follows the architecture
documentation rather than preceding it — automation that encodes an
undocumented design is harder to review and harder to correct.

## What will belong here

Everything below the operating system.

| Area | Detail |
| --- | --- |
| Hypervisor networks | Linux bridges, VLAN sub-interfaces, MTU, the NAT bridge and its masquerade rule |
| Virtual machines | One RKE2 server VM per host, pinned to its own failure domain |
| Network interfaces | Three per VM, each attached to the correct bridge |
| Disks | OS disk plus a dedicated storage disk per node |
| Load balancer | TCP services on 6443, 9345, 80 and 443, with TCP health checks, where the provider is API-driven |
| Outputs | Node addresses and identity values, consumed by `../ansible/` |

Inputs come from [`../config/examples/lab.yaml`](../config/examples/lab.yaml),
which is the schema this will target.

## What does not belong here

- **Anything inside the guest.** Host preparation, kernel settings, RKE2
  installation and configuration are [`../ansible/`](../ansible/).
- **Kubernetes resources.** Cluster-level objects belong in
  [`../kubernetes/`](../kubernetes/); Helm releases belong in
  [`../helmfile/`](../helmfile/).
- **State files.** `.tfstate` contains resource attributes and frequently
  secrets. It is excluded by `.gitignore` and checked for by
  [`../scripts/check-public-safety.sh`](../scripts/check-public-safety.sh).
- **Real environment values.** Committed examples use the synthetic topology
  only. A real environment's variables live outside this repository.
- **Credentials.** No provider tokens, no SSH private keys, no
  `terraform.tfvars` containing secrets.

## Constraints the code must enforce

Two of these are correctness properties rather than preferences, and the
automation should make them impossible to get wrong rather than merely
documenting them:

1. **One node per failure domain.** Two RKE2 servers on one hypervisor removes
   two of three etcd members when that machine fails — losing quorum and the
   cluster. See [ADR-0001](../docs/adr/0001-compact-three-node-topology.md).
2. **MTU consistency.** The fabric MTU must be applied identically to the VLAN
   sub-interface, the bridge and the guest interface. One inconsistent hop
   produces silent large-packet loss that presents as an application fault.
   See [network-design.md](../docs/network-design.md).
3. Three interfaces per node, each on the correct bridge, with a default route
   only on the egress interface.
4. A dedicated storage device per node, separate from the OS disk. See
   [ADR-0007](../docs/adr/0007-longhorn-replication.md).

## Planned layout

```text
terraform/
├── README.md
├── main.tf
├── variables.tf
├── outputs.tf
├── versions.tf            # pinned provider versions
└── modules/
    ├── network/           # bridges, VLAN interfaces, NAT
    ├── node/              # one VM: interfaces, disks, placement
    └── loadbalancer/      # TCP services and health checks
```

## Definition of done for v0.2

- `terraform plan` is clean against a documented lab topology.
- Re-running `apply` produces no changes — idempotent.
- `destroy` followed by `apply` reproduces a working substrate.
- The one-node-per-failure-domain constraint is enforced by the code, not by a
  comment.
- No secrets in state, variables or outputs; verified by CI.
