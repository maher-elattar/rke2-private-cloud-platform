# Architecture

A three-node RKE2 Kubernetes platform spread across three independent
hypervisor failure domains, with a deliberately separated control and data
network, an overlay-free pod datapath, a Gateway API edge, replicated block
storage, and a private administrative path.

Every address, hostname and identifier on this page is synthetic. The
authoritative values live in [`config/examples/lab.yaml`](../config/examples/lab.yaml).

<!-- diagram:architecture-overview -->

```mermaid
flowchart TB
  internet(["Internet"])

  subgraph publicEdge["Public edge"]
    lb["External L4 load balancer<br/>public 203.0.113.10<br/>private 10.10.0.10<br/>TCP 6443 · 9345 · 80 · 443"]
  end

  subgraph controlFabric["Control fabric · 10.10.1.0/24 · VLAN 101 · MTU 1400"]
    ctl["Kubernetes API<br/>RKE2 supervisor<br/>etcd peer and client<br/>kubelet"]
  end

  subgraph fdA["Failure domain A · host-01"]
    n1["rke2-cp-01<br/>RKE2 server · etcd member<br/>Cilium · Traefik · Longhorn"]
  end

  subgraph fdB["Failure domain B · host-02"]
    n2["rke2-cp-02<br/>RKE2 server · etcd member<br/>Cilium · Traefik · Longhorn"]
  end

  subgraph fdC["Failure domain C · host-03"]
    n3["rke2-cp-03<br/>RKE2 server · etcd member<br/>Cilium · Traefik · Longhorn"]
  end

  subgraph podFabric["Pod fabric · 10.10.2.0/24 · VLAN 102 · MTU 1400"]
    fab["Kubernetes InternalIP<br/>Cilium native routing<br/>Longhorn replication<br/>no overlay tunnel"]
  end

  internet -->|"HTTPS · kubectl"| lb
  lb --> ctl
  ctl --> n1
  ctl --> n2
  ctl --> n3
  n1 --- fab
  n2 --- fab
  n3 --- fab

  classDef edgeStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef fabricStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  classDef nodeStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  class internet,lb edgeStyle
  class ctl,fab fabricStyle
  class n1,n2,n3 nodeStyle

  style publicEdge fill:#f7fafd,stroke:#b8cee2,stroke-width:1px,color:#12212f
  style controlFabric fill:#f6fbf8,stroke:#aecfbd,stroke-width:1px,color:#12212f
  style podFabric fill:#f6fbf8,stroke:#aecfbd,stroke-width:1px,color:#12212f
  style fdA fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
  style fdB fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
  style fdC fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
```

<!-- /diagram:architecture-overview -->

---

## 1. Design goals

The platform was designed against six goals, in priority order.

| # | Goal | How the design meets it |
| --- | --- | --- |
| 1 | Survive the loss of one physical machine without losing the cluster | Three etcd members, one per hypervisor; quorum of two |
| 2 | Keep control-plane traffic isolated from workload traffic | Separate L2 fabrics with separate node identities on each |
| 3 | Make the pod datapath explainable | Native routing, no encapsulation, ordinary Linux routes |
| 4 | Give applications a stable public entry point with automatic TLS | External L4 load balancer → Traefik → Gateway API → cert-manager |
| 5 | Let stateful workloads survive pod and node replacement | Longhorn replicas on dedicated disks in different failure domains |
| 6 | Keep administrative interfaces off the public internet | Private mesh routing into the cluster CIDRs |

An explicit non-goal: this is not a hyperscale cluster. It is a compact
platform sized for a small number of physical machines, and several decisions
(two storage replicas, servers that also run workloads, a single L4 edge) are
correct *because* of that size and would be wrong at a larger one.

---

## 2. Physical topology

Three dedicated physical machines, each running a Proxmox hypervisor, each
hosting exactly one RKE2 virtual machine.

```text
host-01 (Proxmox)          host-02 (Proxmox)          host-03 (Proxmox)
└── rke2-cp-01 (VM)        └── rke2-cp-02 (VM)        └── rke2-cp-03 (VM)
    ├── OS disk                ├── OS disk                ├── OS disk
    └── storage disk           └── storage disk           └── storage disk
```

Each VM has three network interfaces and two disks:

| Resource | Purpose |
| --- | --- |
| `eth0` | NAT egress through the hypervisor — image pulls, package updates |
| `eth1` | Control fabric — API, supervisor, etcd, kubelet, ingress from the edge |
| `eth2` | Pod fabric — pod-to-pod traffic and storage replication |
| OS disk | Operating system, RKE2, container runtime |
| Storage disk | Dedicated to Longhorn, mounted at `/var/lib/longhorn` |

The private fabrics are VLAN-backed Layer 2 segments shared by all three
physical machines. This architecture does not depend on a particular provider
or product for them; the requirement is that the three hosts share private L2
adjacency and that a TCP load balancer can reach them on a private network.

---

## 3. Failure domains

A failure domain here is one physical machine. Everything inside it — the
hypervisor, the VM, that node's etcd member, its Cilium agent, its Traefik
instance, its Longhorn replicas — fails together.

```text
FAILURE DOMAIN A     FAILURE DOMAIN B     FAILURE DOMAIN C
host-01              host-02              host-03
rke2-cp-01           rke2-cp-02           rke2-cp-03
etcd member 1        etcd member 2        etcd member 3
```

The rule the topology exists to enforce:

> Never place two RKE2 server VMs on the same physical host.

etcd uses Raft and needs a majority of members to acknowledge every write.
With three members the majority is two, so one member may be lost. Put two
members on one machine and that machine's failure takes both — leaving one
member out of three, no majority, and a cluster that cannot accept writes.
The three separate machines are the entire point; co-locating two nodes
converts a fault-tolerant cluster into a more expensive single point of
failure.

| Cluster size | Quorum | Tolerated member losses |
| --- | --- | --- |
| 1 | 1 | 0 |
| 2 | 2 | 0 |
| 3 | 2 | **1** |
| 5 | 3 | 2 |

Full analysis of what breaks and what survives in each scenario is in
[failure-model.md](failure-model.md).

---

## 4. The compact three-node model

All three nodes are RKE2 **servers**: control plane, etcd member, and workload
host simultaneously. There are no dedicated worker nodes.

**Why:** three machines is the smallest cluster that tolerates a machine
failure. Dedicating those three to control-plane duty and adding workers means
buying at least a fourth and fifth machine before running anything. At this
scale the control plane's own resource consumption is small relative to the
hardware, and the alternative is idle capacity.

**What it costs:**

- Every node carries the `node-role.kubernetes.io/control-plane:NoSchedule`
  taint. Any platform component that must run on these nodes has to tolerate
  it — and *every* sub-component of a multi-workload chart has to tolerate it
  independently. A single missing toleration leaves one component `Pending`
  while everything around it looks healthy.
- A workload can compete with the API server and etcd for CPU, memory and
  disk I/O on the same machine. Resource governance for tenant workloads is a
  gap; see [security-model.md](security-model.md).
- Growth is not free. Adding worker nodes later means deciding which
  workloads move, and re-checking assumptions such as the Longhorn storage
  node label — which is why storage nodes are selected by explicit label
  rather than inferred from cluster membership.

See [ADR-0001](adr/0001-compact-three-node-topology.md).

---

## 5. Embedded etcd

RKE2 runs etcd inside the server process rather than as a separately operated
cluster. Each of the three server nodes is one etcd member.

| Property | Consequence |
| --- | --- |
| No separate etcd cluster to install, certificate or upgrade | Fewer moving parts at this scale |
| etcd availability is exactly node availability | The failure domain analysis covers both at once |
| etcd peer and client traffic rides the control fabric | Latency-sensitive replication is isolated from workload bursts |
| Backup means etcd snapshots | RKE2 can take them on a schedule — **not configured in the source implementation** |

etcd is the single most latency-sensitive component in the cluster. It is the
reason the control fabric exists as a separate path: a workload saturating a
shared interface can delay heartbeats enough to trigger leader elections, and
leader election storms look like general cluster instability rather than a
network problem.

---

## 6. The external load balancer

An L4 (TCP) load balancer sits in front of the three nodes, attached to the
control fabric. It forwards, and terminates nothing.

| Port | Forwards to | Used by |
| --- | --- | --- |
| 6443 | node control address :6443 | `kubectl`, CI, in-cluster clients that need a stable API endpoint |
| 9345 | node control address :9345 | RKE2 nodes registering or re-registering with the cluster |
| 80 | node control address :80 | Public HTTP — ACME challenges and redirects |
| 443 | node control address :443 | Public HTTPS — tenant application traffic |

Three properties matter:

**A stable registration address.** Without it, each joining node would point
at one specific server's address, and that server becoming unavailable would
stop any node from re-registering. Port 9345 through the load balancer makes
registration independent of any single control-plane member.

**Health checks are TCP, not HTTP.** Traefik routes by hostname. An HTTP probe
for `/` carrying whatever `Host` header the load balancer chose can correctly
receive a `404` from a completely healthy proxy — and the load balancer will
read that as a dead backend and remove it. The question a health check should
answer here is "is something accepting connections on this port", and TCP
answers exactly that. This was a real failure during the original build.

**It is a bootstrap dependency, not just an edge device.** Cilium needs to
reach the Kubernetes API before Service forwarding exists, because Cilium is
what will provide Service forwarding. It therefore points at the load
balancer's private address directly, not at the `kubernetes` Service.

---

## 7. Platform layers

```text
physical machines  ─── three hypervisors, three failure domains
        │
hypervisor         ─── Proxmox: bridges, VLAN sub-interfaces, NAT, VMs
        │
guest OS           ─── Debian: three interfaces, routing, kernel settings,
        │               iSCSI support, dedicated storage mount
        │
Kubernetes         ─── RKE2 servers, embedded etcd, no CNI, no kube-proxy
        │
network            ─── Cilium: pod IPAM, native routing, eBPF Service
        │               forwarding, Hubble flow visibility
        │
edge               ─── Traefik on host ports 80/443, Gateway API only
        │
certificates       ─── cert-manager, ACME HTTP-01 through Gateway API
        │
storage            ─── Longhorn on dedicated disks, replicated across domains
        │
access             ─── private mesh router into the pod and Service CIDRs
        │
workloads          ─── tenant applications in their own namespaces
```

Each layer only assumes what the layer below has already established. The
ordering is not incidental — it is a dependency chain, and several of the
harder problems in the original build were caused by a layer being asked for
something the layer beneath it had not yet provided.

---

## 8. Component responsibilities

| Component | Owns | Explicitly does not own |
| --- | --- | --- |
| **Proxmox** | Bridges, VLAN sub-interfaces, NAT egress, VM lifecycle, disk attachment | Anything inside the guest |
| **RKE2** | Control plane, embedded etcd, kubelet, container runtime, node identity | Pod networking, Service forwarding, ingress — all deliberately disabled |
| **Cilium** | Pod IPAM, pod-to-pod routing, Service forwarding via eBPF, masquerading, flow visibility | Getting external traffic into the cluster |
| **Traefik** | Terminating external connections on host ports 80/443, implementing Gateway API objects | Moving traffic once it is inside the cluster |
| **Gateway API** | Describing listeners, hostnames, TLS references and routing rules | Proxying anything — it is a specification, not a data plane |
| **cert-manager** | Certificate lifecycle, ACME orders, challenge routing, writing TLS Secrets | Deciding which hostnames a tenant is allowed to claim |
| **Longhorn** | Replicated block volumes, replica placement, volume attach/detach and expansion | Backups. Replication is not backup |
| **Mesh router** | Advertising the pod and Service CIDRs to authorised peers | Authentication for the individual services behind it |

The Traefik/Cilium boundary is worth stating plainly, because it is the one
most often blurred:

> Traefik is responsible for getting a request **into** Kubernetes.
> Cilium is responsible for moving it **inside** Kubernetes.

---

## 9. Platform boundaries

What the platform offers upward, and what it deliberately leaves to whatever
runs on top of it.

**The platform provides:**

- A Kubernetes API that survives one machine failure
- A pod network with no encapsulation and a routing table you can read
- A public HTTPS entry point with automatic certificate issuance and renewal
- A default StorageClass that gives any PVC replicated, expandable block
  storage without the workload knowing what implements it
- A private path for operators to reach cluster-internal services
- Namespace-scoped tenant permissions

**The platform does not provide (and this is not hidden):**

| Missing | Consequence | Where discussed |
| --- | --- | --- |
| Backups of etcd or volume data | No recovery from site loss or logical corruption | [storage-design.md](storage-design.md) |
| Monitoring, alerting, log aggregation | Failures are noticed by people, not systems | [failure-model.md](failure-model.md) |
| Admission control on hostname ownership | RBAC alone cannot stop a tenant claiming another tenant's hostname | [security-model.md](security-model.md) |
| Network policies | Any pod can reach any pod | [security-model.md](security-model.md) |
| Resource quotas and limit ranges | A tenant workload can starve the control plane sharing its node | [security-model.md](security-model.md) |
| Automated disaster-recovery rehearsal | Recovery procedures are untested | [failure-model.md](failure-model.md) |

The gap list is part of the architecture. A design that only documents what it
does well is not describing a system anyone has to operate.

---

## 10. Where to go next

| Question | Document |
| --- | --- |
| Why three networks, and why no overlay? | [network-design.md](network-design.md) |
| What exactly happens to a packet? | [traffic-flows.md](traffic-flows.md) |
| What breaks when X fails? | [failure-model.md](failure-model.md) |
| How is state kept, and how safe is it? | [storage-design.md](storage-design.md) |
| What are the trust boundaries? | [security-model.md](security-model.md) |
| Why was each choice made? | [adr/](adr/) |
| What did building this actually teach? | [case-study.md](case-study.md) |
