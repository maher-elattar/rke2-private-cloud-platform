# Related writing

This architecture was written up in a two-part series. Those articles are the
narrative account: how the platform was assembled, in what order, and why each
decision was made at the point it was made.

This repository is the reference documentation for the same architecture,
organised by concern rather than by build order.

---

## The series

### Part 1 — Installing RKE2, Cilium, eBPF native routing

<https://medium.com/@ahmedmaherbf/building-a-distributed-system-for-private-cloud-part-1-installing-rke2-cilium-ebpf-native-routing-a71a82a71f99>

![Part 1 cover](assets/diagrams/article/01-series-overview.png)

Covers the substrate:

- Building the network Kubernetes inherits, before Kubernetes exists
- Why the control network and the pod network are separated
- MTU as a constraint inherited from the physical fabric
- Exposing private VLAN fabrics to guests through hypervisor bridges
- Three interfaces per node, and the two node identities RKE2 needs
- Bootstrapping RKE2 with no CNI and no kube-proxy
- The kube-proxy-free bootstrap problem, and why Cilium needs an API endpoint
  that exists independently of Kubernetes networking
- Cilium with native routing — and why there is no VXLAN in this topology
- Proving the datapath: `INTERNAL-IP` placement, absent kube-proxy, remote pod
  CIDRs in the routing table, the 1400-byte path, and real pod IPs in a
  capture on the pod interface

Corresponding documentation here:
[network-design.md](network-design.md),
[ADR-0002](adr/0002-separate-control-and-pod-networks.md),
[ADR-0003](adr/0003-cilium-native-routing.md),
[ADR-0004](adr/0004-cilium-kube-proxy-replacement.md).

### Part 2 — Gateway API, distributed storage, and automated TLS

<https://medium.com/@ahmedmaherbf/building-a-distributed-system-for-private-cloud-part-2-gateway-api-distributed-storage-and-d231c5e6d831>

![Part 2 cover](assets/diagrams/article/08-platform-capabilities.png)

Covers the platform layer built on that substrate:

- Gateway API explained against Ingress, and the ownership split it enables
- Traefik as a DaemonSet on `hostNetwork`, and binding privileged ports
  without running as root
- Making Gateway API the only routing model in the cluster
- cert-manager with an ACME HTTP-01 solver through Gateway API
- The `ClusterIssuer` naming contract, and the certificate bootstrap
  dependency
- Namespace-scoped tenant permissions — and why RBAC cannot express hostname
  ownership
- Dedicated disks for Longhorn, and why two replicas rather than three
- `Retain` as the default reclaim policy
- Proving data survives the pod, not just that a PVC binds
- Private administrative access through a mesh router pod
- A debugging section covering the failures that pointed at the wrong layer

Corresponding documentation here:
[traffic-flows.md](traffic-flows.md),
[storage-design.md](storage-design.md),
[security-model.md](security-model.md),
[ADR-0005](adr/0005-gateway-api.md),
[ADR-0006](adr/0006-traefik-host-network.md),
[ADR-0007](adr/0007-longhorn-replication.md),
[ADR-0008](adr/0008-private-administrative-access.md).

---

## How the articles and this repository differ

| | Articles | This repository |
| --- | --- | --- |
| Form | Narrative, in build order | Reference, organised by concern |
| Identifiers | The environment as built | An example topology — `example.com`, `host-0N`, `rke2-cp-0N`, documentation IP ranges |
| Purpose | Explain how it was built and why | Be a reusable reference architecture |
| Scope | What was built | What was built, plus what it does not do and what it would take to close each gap |

The articles record decisions at the moment they were made. This repository
restates them as decisions with alternatives and consequences
([ADRs](adr/)), and adds the failure and security analysis that a narrative
does not naturally carry.

---

## On the series title

The articles are part of a longer series, in which this Kubernetes platform is
Parts 1 and 2 — the foundation beneath a distributed private-cloud control
plane that the later parts build.

This repository covers **only that foundation**. It is a Kubernetes platform:
infrastructure, networking, edge, storage and access. The distributed control
plane is separate work in a separate repository. Keeping the boundary explicit
is deliberate — a platform and the distributed system running on it are
different artefacts with different failure models and different reasons to
exist.

---

## Figures

The figures under [`assets/diagrams/article/`](assets/diagrams/article) are
reproduced from the two articles. They are the author's own diagrams, published
as they appear here — which means some of them show the original environment's
private VLAN identifiers and RFC 1918 addressing.

The prose, the configuration contract and the Mermaid diagrams in this
repository use an example topology instead — `example.com`,
`host-01`–`host-03`, `rke2-cp-01`–`rke2-cp-03`, and addresses from RFC 1918 and
the RFC 5737 documentation ranges. The two article covers above are the only
figures used decoratively; every other one is referenced from the section it
illustrates.

No credentials, tokens or key material appear anywhere in this repository. See
[SECURITY.md](../SECURITY.md) and
[`scripts/check-public-safety.sh`](../scripts/check-public-safety.sh).
