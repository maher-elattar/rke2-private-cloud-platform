# RKE2 Private Cloud Platform

| <img src="docs/assets/logos/kubernetes.svg" alt="Kubernetes" width="42"> | <img src="docs/assets/logos/rke2.svg" alt="RKE2" width="42"> | <img src="docs/assets/logos/etcd.svg" alt="etcd" width="42"> | <img src="docs/assets/logos/cilium.svg" alt="Cilium" width="42"> | <img src="docs/assets/logos/ebpf.svg" alt="eBPF" width="42"> | <img src="docs/assets/logos/traefik.svg" alt="Traefik" width="42"> | <img src="docs/assets/logos/cert-manager.svg" alt="cert-manager" width="42"> | <img src="docs/assets/logos/letsencrypt.svg" alt="Let's Encrypt" width="42"> | <img src="docs/assets/logos/longhorn.svg" alt="Longhorn" width="42"> | <img src="docs/assets/logos/proxmox.svg" alt="Proxmox" width="42"> | <img src="docs/assets/logos/debian.svg" alt="Debian" width="42"> |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Kubernetes | RKE2 | etcd | Cilium | eBPF | Traefik | cert-manager | Let's Encrypt | Longhorn | Proxmox | Debian |

A production cluster architecture for a highly available three-node RKE2
private-cloud Kubernetes platform across independent Proxmox failure domains,
using Cilium eBPF native routing, Gateway API, automated TLS, Longhorn
distributed storage, and private administrative access.

![The platform and the components it is built from](docs/assets/diagrams/article/01-series-overview.png)

---

## Contents

1. [Overview](#1-overview)
2. [Design principles](#2-design-principles)
3. [Architecture](#3-architecture)
4. [Configuration and gates](#4-configuration-and-gates)
5. [Network foundation](#5-network-foundation)
6. [Cluster provisioning](#6-cluster-provisioning)
7. [Pod networking and traffic flows](#7-pod-networking-and-traffic-flows)
8. [Public application edge](#8-public-application-edge)
9. [Automated TLS](#9-automated-tls)
10. [Persistent storage](#10-persistent-storage)
11. [Private administrative access](#11-private-administrative-access)
12. [Multi-tenancy boundaries](#12-multi-tenancy-boundaries)
13. [Failure model](#13-failure-model)
14. [Security model](#14-security-model)
15. [Component baseline](#15-component-baseline)
16. [Verification](#16-verification)
17. [Operations](#17-operations)
18. [Repository layout](#18-repository-layout)
19. [Architecture decisions](#19-architecture-decisions)
20. [References](#20-references)

---

## 1. Overview

### 1.1 The cluster

Three dedicated servers, each running a Proxmox hypervisor, each hosting one
RKE2 virtual machine. All three nodes are control-plane and etcd members, and
they also run the workloads.

```text
host-01 (Proxmox)          host-02 (Proxmox)          host-03 (Proxmox)
└── rke2-cp-01 (VM)        └── rke2-cp-02 (VM)        └── rke2-cp-03 (VM)
    ├── OS disk                ├── OS disk                ├── OS disk
    └── storage disk           └── storage disk           └── storage disk

FAILURE DOMAIN A           FAILURE DOMAIN B           FAILURE DOMAIN C
```

Three networks carry three classes of traffic, and the separation is decided
before RKE2 is installed:

```text
eth0  NAT egress      192.168.100.0/24  MTU 1500  image pulls, updates, outbound
eth1  control fabric  10.10.1.0/24      MTU 1400  API, supervisor, etcd, kubelet
eth2  pod fabric      10.10.2.0/24      MTU 1400  pod-to-pod, storage replication
```

Kubernetes then inherits that topology rather than creating it:

- **Cilium** for pod networking, with native routing over the shared Layer 2
  pod fabric and eBPF in place of kube-proxy.
- **Traefik** for traffic entering the cluster, bound to each node's own ports
  80 and 443.
- **Gateway API** for defining how that traffic is routed.
- **cert-manager** for automated TLS certificates.
- **Longhorn** for replicated persistent storage on the dedicated disks.
- **NetBird** for private administrative access.

Phases 1 to 4 of the build leave Kubernetes healthy, but still only a cluster.
A cluster can schedule pods and provide internal networking. It does not give
an application a stable public entry point, a certificate that renews itself,
storage that outlives the pod, or a safe way for an operator to reach a private
cluster network. Phases 5 and 6 add that layer, and sections 8 to 12 are where
each piece of it is documented.

![Every layer of the finished platform and how they depend on each other](docs/assets/diagrams/article/16-platform-summary.png)

### 1.2 What this repository delivers

| What it contains | Where |
| --- | --- |
| The full architecture, layer by layer, with the tradeoff each choice carries | Sections 3 to 12 |
| Every phase of the build, as an ordered flow with the command that runs it | [Section 1.3](#13-build-flow) |
| One machine-readable description of an environment, and a checker for it | [`config/`](config/README.md) |
| Eight decisions written up with the alternatives that were rejected | [`docs/adr/`](docs/adr/) |
| Six operational runbooks, each stating whether it has been exercised | [`docs/runbooks/`](docs/runbooks/README.md) |
| Ten failure scenarios, with what continues and what stops in each | [`docs/failure-model.md`](docs/failure-model.md) |
| Tooling that refuses to publish a leaked identifier or a credential | [`scripts/`](scripts/README.md) |

### 1.3 Build flow

The platform is built as an ordered sequence, because the dependencies are
real. Each phase has one command, and the section it links to explains what
that phase does and how to prove it worked.

| Phase | Command | Builds | Detail |
| --- | --- | --- | --- |
| 0 | `make validate-config` | Nothing. Checks the configuration and tool versions | [§4](#4-configuration-and-gates) |
| 1 | `make underlay` | The two private fabrics, the L4 load balancer, three virtual machines | [§5](#5-network-foundation) · [ADR-0002](docs/adr/0002-separate-control-and-pod-networks.md) |
| 2 | `make hosts` | Hypervisor bridges, packages, kernel settings, swap and iSCSI | [§5.6](#56-deploying-the-network-foundation) |
| 2 | `make storage-disks` | A dedicated `ext4` disk per node at `/var/lib/longhorn` | [§10.5](#105-deploying-storage) |
| 3 | `make cluster` | Three RKE2 servers with embedded etcd, no CNI, no kube-proxy | [§6](#6-cluster-provisioning) · [ADR-0001](docs/adr/0001-compact-three-node-topology.md) |
| 4 | `make cni` | Gateway API definitions, then Cilium native routing and eBPF services | [§7](#7-pod-networking-and-traffic-flows) · [ADR-0003](docs/adr/0003-cilium-native-routing.md) · [ADR-0004](docs/adr/0004-cilium-kube-proxy-replacement.md) |
| 5 | `make edge` | Traefik on each node's own ports 80 and 443, and the `GatewayClass` | [§8](#8-public-application-edge) · [ADR-0005](docs/adr/0005-gateway-api.md) · [ADR-0006](docs/adr/0006-traefik-host-network.md) |
| 5 | `make tls` | cert-manager, and the staging and production ACME issuers | [§9](#9-automated-tls) |
| 5 | `make storage` | Longhorn, and the default storage class | [§10](#10-persistent-storage) · [ADR-0007](docs/adr/0007-longhorn-replication.md) |
| 6 | `make access` | The mesh router pod, and the tenant namespace boundary | [§11](#11-private-administrative-access) · [ADR-0008](docs/adr/0008-private-administrative-access.md) |
| 7 | `make verify` | Nothing. Asserts every property this document claims | [§16](#16-verification) |

`make bootstrap` runs phases 1 to 3 and `make platform` runs 4 and 5, for when
you are building rather than working through it a step at a time. The full
walkthrough is [`docs/runbooks/bootstrap.md`](docs/runbooks/bootstrap.md).

Two of those phases have a gate that has to pass before the next one starts —
the MTU path after phase 2, and the API endpoint after phase 3. Both are in
[§4.1](#41-the-two-gates), and both exist because proceeding past them produces
symptoms that point at the wrong layer.

### 1.4 Why three nodes

The arithmetic decides it. etcd uses Raft, which needs a majority of members to
acknowledge every write, so three members tolerate the loss of one and two
members tolerate nothing:

> Three members is the smallest configuration that tolerates any failure at
> all. Two is strictly worse than one for availability: it doubles the failure
> surface without adding fault tolerance.
>
> — [ADR-0001](docs/adr/0001-compact-three-node-topology.md)

Three machines existed, so all three are servers rather than three
control-plane nodes plus workers, which would have needed five. The cost is
that every node carries the control-plane taint and every platform component
has to tolerate it.

That is the pattern throughout: the topology is chosen first, and Kubernetes
inherits it. The clearest example is pod networking, where the nodes already
share a Layer 2 segment and an overlay would add a header to every packet to
solve a problem this underlay does not have:

> That is a real problem with a good solution. It is not this network's
> problem.
>
> — [ADR-0003](docs/adr/0003-cilium-native-routing.md)

---

## 2. Design principles

| Principle | Rationale |
| --- | --- |
| One node per physical failure domain | etcd needs a majority; two members on one machine makes that machine a single point of failure |
| Control traffic and workload traffic never share a wire | etcd is latency-sensitive and pod traffic is bursty; separation removes the interaction rather than mitigating it |
| No overlay where the underlay already provides adjacency | An encapsulation header is a permanent cost paid to solve a problem this network does not have |
| One routing model, not three | Gateway API only, with Ingress and controller-specific resources disabled, so there is one place to audit what is published |
| Replica count matches the failure the system can survive | Two storage replicas, because losing two of three nodes already costs etcd quorum |
| Safe failure modes over convenient ones | `Retain` keeps data after an accidental delete; the cost is manual cleanup |
| Internal services are unreachable by absence of a route | Not by a rule that could be misconfigured |
| Test the property, not its proxy | A `Running` pod does not prove a port is bound; a `Bound` claim does not prove data persists |

The layers those principles produce, bottom to top:

```text
Physical machines  ── three hypervisors, three independent failure domains
Proxmox            ── bridges, VLAN sub-interfaces, NAT, VM lifecycle
Debian + RKE2      ── control plane, embedded etcd, no CNI, no kube-proxy
Cilium             ── pod IPAM, native routing, eBPF services, Hubble
Traefik            ── host ports 80 and 443, Gateway API only
cert-manager       ── ACME HTTP-01 through Gateway API
Longhorn           ── replicated volumes on dedicated disks
Mesh router        ── private path into the pod and Service networks
Workloads          ── tenant applications in their own namespaces
```

---

## 3. Architecture

### 3.1 Component inventory

Each component owns exactly one concern.

| | Component | Role |
| --- | --- | --- |
| <img alt="Proxmox" src="docs/assets/logos/proxmox.svg" width="20"> | **Proxmox VE** | Hypervisor. Bridges, VLAN sub-interfaces, NAT egress, VM lifecycle, disk attachment |
| <img alt="Debian" src="docs/assets/logos/debian.svg" width="20"> | **Debian** | Guest OS. Three interfaces, routing, kernel settings, iSCSI support, dedicated storage mount |
| <img alt="RKE2" src="docs/assets/logos/rke2.svg" width="20"> | **RKE2** | Kubernetes distribution. Control plane, kubelet, container runtime, node identity. CIS-hardened defaults |
| <img alt="etcd" src="docs/assets/logos/etcd.svg" width="20"> | **etcd** | Cluster state, embedded in each RKE2 server. Three members, quorum of two |
| <img alt="Cilium" src="docs/assets/logos/cilium.svg" width="20"> | **Cilium** | CNI. Pod IPAM, native routing, eBPF Service forwarding, masquerading, Hubble flow visibility |
| <img alt="eBPF" src="docs/assets/logos/ebpf.svg" width="20"> | **eBPF** | The kernel datapath. Replaces kube-proxy's iptables rules with in-kernel programs and maps |
| <img alt="Kubernetes" src="docs/assets/logos/kubernetes.svg" width="20"> | **Gateway API** | The routing contract. `GatewayClass`, `Gateway` and `HTTPRoute` split across three owners |
| <img alt="Traefik" src="docs/assets/logos/traefik.svg" width="20"> | **Traefik** | Gateway API implementation. Terminates external connections on the nodes' own ports 80 and 443 |
| <img alt="cert-manager" src="docs/assets/logos/cert-manager.svg" width="20"> | **cert-manager** | Certificate lifecycle. ACME orders, challenge routing, TLS Secret creation and renewal |
| <img alt="Let's Encrypt" src="docs/assets/logos/letsencrypt.svg" width="20"> | **Let's Encrypt** | Certificate authority. Staging and production issuers |
| <img alt="Longhorn" src="docs/assets/logos/longhorn.svg" width="20"> | **Longhorn** | Distributed block storage. Replicated volumes on dedicated per-node disks |
| <img alt="Helm" src="docs/assets/logos/helm.svg" width="20"> | **Helm** | Platform component installation with pinned chart versions |

External to the cluster: an **L4 TCP load balancer** in front of the three
nodes, and a **private mesh** for administrative access.

### 3.2 Physical topology and failure domains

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

The rule the whole topology exists to enforce:

> Never place two RKE2 server VMs on the same physical host.

Put two etcd members on one machine and that machine's failure takes both,
leaving one of three, no majority, and a cluster that cannot accept writes.
Co-locating converts a fault-tolerant cluster into a more expensive single
point of failure. The arithmetic behind that is in
[section 1.4](#14-why-three-nodes).

### 3.3 What the compact model costs

All three nodes are RKE2 **servers**: control plane, etcd member and workload
host at once. There are no dedicated workers, because there were three
machines and a conventional split would have needed five.

The cost is worth stating plainly: every node carries the
`node-role.kubernetes.io/control-plane:NoSchedule` taint, so every platform
component must tolerate it — and every sub-component of a multi-workload chart
must tolerate it independently. A single sub-component missing that toleration
is the most common way an install of this shape half-succeeds, which is why it
appears in [troubleshooting](docs/runbooks/troubleshooting.md).

> Full detail: **[docs/architecture.md](docs/architecture.md)** — design
> goals, physical topology, embedded etcd, the external load balancer,
> platform layers, component responsibilities and platform boundaries.

---

## 4. Configuration and gates

The build flow and the command for each phase are in
[section 1.3](#13-build-flow). This section covers the two places where order
is load-bearing, and how an environment is selected.

### 4.1 The two gates

Most ordering mistakes are recoverable. These two are not, in the sense that
proceeding past them produces symptoms that point at the wrong layer for as
long as nobody thinks to go back and check.

**After phase 2 — the MTU path must hold end to end.** A single hop at the
wrong MTU does not fail loudly. Small requests succeed, DNS resolves, TLS
handshakes complete, and `ping` at default size works. What breaks is
large-payload transfer, weeks later, looking like an application bug.

**After phase 3 — the API endpoint must answer before the CNI installs.**
Cilium cannot bootstrap through the `kubernetes` Service, because Service
forwarding is exactly what Cilium is about to provide. It is pointed at the
load balancer's private address instead. Install the CNI against an endpoint
nobody verified and every later symptom looks like a CNI fault.

### 4.2 Selecting an environment

Every phase reads one file, and which file is the only thing that distinguishes
one environment from another:

```bash
export PLATFORM_ENV=production
export PLATFORM_CONFIG=config/environments/production.yaml

make validate-config
```

Files under `config/environments/` are untracked by design — the `config/`
allowlist in [`.gitignore`](.gitignore) admits only this repository's schema
and its worked example, so a real environment file dropped into the directory
stays out of version control by default rather than by discipline.

Start a new environment from the shipped example:

```bash
mkdir -p config/environments
cp config/examples/lab.yaml config/environments/production.yaml
```

Nothing else changes between environments. The Terraform workspace, the Ansible
inventory and the Helmfile environment are all selected by `PLATFORM_ENV`, so
the same commands build a lab and a production topology.

Before changing anything, read what the change would be:

```bash
make plan
```

If the plan does not describe what you intended, the correction belongs in the
configuration rather than in a manual adjustment afterwards.

### 4.3 The configuration contract

[`config/examples/lab.yaml`](config/examples/lab.yaml) is the single
machine-readable description of an environment: three failure domains, three
network roles, MTUs, CIDRs, node identities, load-balancer services and every
platform component setting. Hypervisor networks, VM definitions, RKE2 server
configuration and Helm values are all derived from it rather than restating
it.

```yaml
networks:
  control:
    role: control
    subnet: 10.10.1.0/24
    mtu: 1400               # match the private L2 fabric
    interface: eth1
  podFabric:
    role: pod-fabric
    subnet: 10.10.2.0/24
    gateway: null           # deliberately no gateway: node-to-node only
    interface: eth2
```

`make validate-config` validates it against [`config/schema.json`](config/schema.json)
and then checks the things a schema cannot express: that no two nodes share a
failure domain, that node identity is on the pod fabric and the advertise
address on the control fabric, that the MTU is the same number in every place
that has to agree, that cluster CIDRs do not collide with the underlay, and
that the CNI bootstrap endpoint is reachable rather than a Service.

Those are the mistakes that produce a cluster which builds successfully and
then misbehaves, which is why they are checked before anything is created.

---

## 5. Network foundation

### 5.1 Three networks, three roles

![The control network and the pod fabric carry different traffic classes](docs/assets/diagrams/article/02-control-and-pod-networks.png)

| Interface | Network | MTU | Carries |
| --- | --- | --- | --- |
| `eth0` | NAT egress | 1500 | Image pulls, package updates, outbound calls |
| `eth1` | Control fabric (VLAN 101) | 1400 | API `:6443`, supervisor `:9345`, etcd `:2379-2380`, kubelet `:10250`, ingress from the edge |
| `eth2` | Pod fabric (VLAN 102) | 1400 | Pod-to-pod traffic, Cilium health checks, Longhorn replication |

The two traffic classes have opposite characteristics. Control-plane traffic
is low bandwidth and highly latency-sensitive. Pod traffic is bursty,
high-volume and unpredictable — a data migration or a storage rebuild can
saturate a link for minutes.

Share one interface and an application workload can delay etcd heartbeats.
Delayed heartbeats trigger leader elections, and election storms present as
general cluster instability rather than as a network problem. Separating the
paths removes that failure mode by construction.

The pod fabric deliberately has **no gateway** — it is a node-to-node segment.
The control fabric has one, used solely to reach the load balancer's private
address.

### 5.2 How the networks reach the virtual machine

![Each hypervisor exposes three bridges to its guest](docs/assets/diagrams/article/03-proxmox-three-networks.png)

Each hypervisor exposes the private VLANs to its guest through bridges over
VLAN sub-interfaces, plus a local NAT bridge for egress. The Kubernetes VM
never needs a public address.

```text
vmbr100  →  NAT egress            →  VM eth0
vmbr101  →  control fabric VLAN 101  →  VM eth1
vmbr102  →  pod fabric VLAN 102      →  VM eth2
```

### 5.3 Node identity — two addresses, two jobs

Each node has three addresses, and Kubernetes needs two different answers.

```yaml
# /etc/rancher/rke2/config.yaml
node-ip: 10.10.2.11               # pod fabric — Kubernetes InternalIP
kubelet-arg:
  - "node-ip=10.10.2.11"
advertise-address: 10.10.1.11     # control fabric — API server address
```

`node-ip` becomes the node's `InternalIP`, which Cilium uses as the next hop
for remote pod CIDRs and Longhorn uses for replica traffic.
`advertise-address` is what the API server tells clients to use, and it lives
on the control fabric where the load balancer is attached.

**This split is what makes the segmentation real.** Point both at the same
interface and the two fabrics collapse into one logical path, while every
diagram still shows two.

### 5.4 MTU as an inherited constraint

The VLAN fabrics run at MTU 1400, and that value must hold at every hop:
hypervisor VLAN sub-interface, hypervisor bridge, guest interface, and Cilium.

1400 is not a Cilium tuning parameter. Cilium is inheriting a constraint from
the physical network beneath it, and the requirement is consistency rather
than any particular number.

### 5.5 The external load balancer

![The load balancer exposes four TCP services](docs/assets/diagrams/article/04-load-balancer-services.png)

Four TCP services: `6443` for the Kubernetes API, `9345` for RKE2 node
registration, and `80` and `443` for application traffic. Port 9345 through
the load balancer is what makes node registration independent of any single
control-plane member.

Health checks are TCP, never HTTP. Traefik routes by hostname, so an HTTP
probe for `/` carrying whatever `Host` header the load balancer chose can
correctly return `404` from a completely healthy proxy — and the load balancer
reads that as a dead backend. The question a health check should answer here
is whether something is accepting connections on that port.

![Address plan across the private fabrics](docs/assets/diagrams/article/05-private-network-subnets.png)

### 5.6 Deploying the network foundation

**Step 1 — validate the configuration.** Nothing is created yet.

```bash
make validate-config
make plan
```

**Step 2 — create the fabrics, load balancer and machines.**

```bash
make underlay
```

**Step 3 — configure the hosts.** The hypervisor bridges are applied one host
at a time, taking a configuration backup and re-testing connectivity before
moving on. Reconfiguring three hypervisors in parallel can remove the path you
are managing them over.

Then the guests: packages, kernel modules, sysctls, swap state and iSCSI
support.

```bash
make hosts
```

Two of these are preconditions rather than tuning. IP forwarding, without
which pod traffic cannot cross a node. And a kernel new enough for eBPF-based
service forwarding — 5.8 or newer — which is checked rather than assumed,
because the failure appears at cluster bootstrap and looks like a CNI problem.

**Step 5 — the MTU gate.** Between all three nodes, before any workload
exists.

```bash
ip -br addr && ip route

# 1372 bytes of payload plus 28 of headers is exactly 1400.
# -M do forbids fragmentation, so this fails rather than silently splitting.
ping -M do -s 1372 10.10.2.12
ping -M do -s 1372 10.10.2.13
```

> Full detail: **[docs/network-design.md](docs/network-design.md)** —
> segmentation, MTU, node identity, CIDRs, native routing, kube-proxy
> replacement, the firewall model and verification commands.

---

## 6. Cluster provisioning

### 6.1 The RKE2 configuration contract

Every node receives the same shape of configuration, differing only in its own
identity. Four settings are architectural rather than incidental:

```yaml
# /etc/rancher/rke2/config.yaml
node-name: rke2-cp-01

node-ip: 10.10.2.11                 # InternalIP on the pod fabric
kubelet-arg:
  - "node-ip=10.10.2.11"
advertise-address: 10.10.1.11       # API address on the control fabric

tls-san:
  - 203.0.113.10                    # load balancer, public
  - 10.10.0.10                      # load balancer, private
  - 10.10.1.11
  - 10.10.1.12
  - 10.10.1.13

cluster-cidr: 10.42.0.0/16
service-cidr: 10.43.0.0/16
cluster-dns: 10.43.0.10
cluster-domain: cluster.local

cni: none                           # Cilium supplies it
disable-kube-proxy: true            # Cilium replaces it with eBPF

write-kubeconfig-mode: "0600"

disable:
  - rke2-ingress-nginx              # would contend for host ports 80 and 443
```

`cni: none` and `disable-kube-proxy: true` are the two that shape everything
downstream. They mean the cluster comes up deliberately incomplete, with no
pod networking at all, and stays that way until stage 4. A node reporting
`NotReady` at this point is correct.

`write-kubeconfig-mode: "0600"` differs from the RKE2 default of `0644`, which
would make cluster-admin credentials readable by every local user on a node.

### 6.2 Deploying the cluster

**Step 1 — bootstrap the first server, then join the other two.**

```bash
make cluster
```

The second and third servers register through the load balancer's supervisor
endpoint on port 9345, so joining never depends on one particular node being
reachable.

The cluster token is read from the secret store at run time. It is never
templated into a file that version control can see, and rotating it re-keys
the cluster.

**Step 2 — confirm identity before going further.**

```bash
kubectl get nodes -o wide
```

All three nodes should appear, `NotReady`, each with its `INTERNAL-IP` on the
pod fabric (`10.10.2.x`). If node identity landed on the control fabric
instead, correct it now — Cilium will build its routing table on top of
whatever this says.

**Step 3 — the API endpoint gate.**

```bash
curl -k https://10.10.0.10:6443/readyz     # private load-balancer address
curl -k https://203.0.113.10:6443/readyz   # public, if used
```

Expect `ok`. This is the endpoint the CNI will bootstrap against in the next
stage, and it is the single most valuable check in the whole sequence.

---

## 7. Pod networking and traffic flows

### 7.1 Native routing instead of an overlay

![Encapsulated versus natively routed pod traffic](docs/assets/diagrams/article/07-vxlan-vs-native-routing.png)

```yaml
routingMode: native
autoDirectNodeRoutes: true
ipv4NativeRoutingCIDR: "10.42.0.0/16"
nodePort:
  directRoutingDevice: eth2
```

Each node becomes a router for its own `/22` slice of the pod CIDR, and
`autoDirectNodeRoutes` installs ordinary Linux routes pointing at its peers:

```text
10.42.0.0/22    (direct)       cilium_host   my pods
10.42.4.0/22    10.10.2.12     eth2          rke2-cp-02's pods
10.42.8.0/22    10.10.2.13     eth2          rke2-cp-03's pods
```

| | Overlay (VXLAN) | Native routing |
| --- | --- | --- |
| Overhead per cross-node packet | ~50 bytes | 0 |
| Effective pod MTU on a 1400 fabric | ~1350 | 1400 |
| CPU | Encapsulate and decapsulate | None beyond routing |
| `tcpdump` shows | Outer headers, traffic nested | Real pod addresses |
| Underlay requirement | Any routable IP network | Layer 2 adjacency |

The nodes already share a Layer 2 segment. An overlay would cost a header on
every packet to solve a problem that does not exist here.

**The tradeoff accepted:** the pod datapath now depends on that fabric, with
no tunnel to fall back on. That cost is not hypothetical — it is failure 5 in
[section 13](#13-failure-model), and it is the one that presents most
confusingly.

### 7.2 eBPF service forwarding

kube-proxy is disabled at the distribution level and Cilium implements Service
forwarding with eBPF. A program at the socket layer intercepts `connect()`
before the packet is built, looks the Service up in a hash map, and writes the
real backend address in place.

| | kube-proxy (iptables) | Cilium eBPF |
| --- | --- | --- |
| Lookup | Linear chain traversal, O(n) | Hash map, O(1) |
| Update cost | Rewrite the chain on change | One map entry |
| Inspectability | `iptables -L` | eBPF maps and Hubble flows |

Beyond performance: one networking system instead of two with overlapping
responsibilities, and the system that forwards traffic is also the one that
reports on it.

Cilium is pointed at the load balancer's private address rather than at the
`kubernetes` Service, because Service forwarding is what Cilium is about to
provide:

```yaml
k8sServiceHost: "10.10.0.10"
k8sServicePort: "6443"
```

### 7.3 The two datapaths

<!-- diagram:network-routing -->

```mermaid
flowchart TB
  subgraph podPath["Pod on node one to pod on node two"]
    direction TB
    a1["Pod on rke2-cp-01<br/>10.42.0.25"]
    a2["Each node acts as a router<br/>for the pod range assigned to it"]
    a3["Cilium installs ordinary Linux routes<br/>10.42.0.0/22 directly connected<br/>10.42.4.0/22 via 10.10.2.12<br/>10.42.8.0/22 via 10.10.2.13"]
    a4["Crosses the underlay<br/>as a normal IP packet<br/>no VXLAN outer packet<br/>no VTEP state to maintain"]
    a5["Pod on rke2-cp-02<br/>10.42.4.30"]
    a1 --> a2 --> a3 --> a4 --> a5
  end

  subgraph svcPath["Service forwarding without kube-proxy"]
    direction TB
    b1["Service<br/>10.43.5.20:80"]
    b2["eBPF service map<br/>forwarding state lives in<br/>kernel eBPF maps,<br/>not iptables rules"]
    b3["10.42.0.50:8080<br/>10.42.4.30:8080<br/>10.42.8.10:8080"]
    b1 --> b2 --> b3
  end

  proof["On eth2 you see<br/>real pod IPs crossing<br/>the pod fabric"]
  a4 -.-> proof

  classDef podStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef kernStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  classDef wireStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  classDef proofStyle fill:#fdf6e3,stroke:#a8801f,stroke-width:2px,color:#3d2f08
  class a1,a5,b1,b3 podStyle
  class a2,b2 kernStyle
  class a3,a4 wireStyle
  class proof proofStyle

  style podPath fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
  style svcPath fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
```

<!-- /diagram:network-routing -->

An external request crosses both, plus the edge:

![An external HTTPS request from client to backend pod](docs/assets/diagrams/article/09-public-request-path.png)

```text
Client → DNS → external L4 load balancer :443 → node :443
      → Traefik (hostNetwork) → Gateway (listener, hostname, TLS)
      → HTTPRoute (paths, backends) → ClusterIP Service
      → Cilium eBPF service map → Pod (any node)
```

Two layers with distinct responsibilities:

> Traefik gets a request into Kubernetes. Cilium moves it inside Kubernetes.

### 7.4 Deploying the CNI

**Step 1 — install the Gateway API definitions first.** Both Traefik and
cert-manager watch these kinds, and a controller that starts before its
definitions exist logs errors and needs restarting.

```bash
make cni          # Gateway API definitions first, then Cilium
```

**Step 2 — install the CNI.**

```bash
make cni
```

**Step 3 — prove the datapath is the one that was designed**, not merely one
that works.

```bash
kubectl get nodes -o wide                        # all three now Ready
kubectl -n kube-system get pods | grep -i kube-proxy   # expect no output
kubectl -n kube-system exec ds/cilium -- cilium status --verbose
ip route | grep 10.42                            # remote pod CIDRs via eth2
tcpdump -ni eth2 net 10.42.0.0/16                # real pod IPs, no outer header
```

The `tcpdump` is the decisive test. Real pod source and destination addresses
on the wire mean traffic is routed natively. An outer encapsulation header
would mean an overlay is in use, and both the MTU budget and the security
model would then be different from what is documented here.

**Step 4 — exercise service routing end to end.**

```bash
kubectl run curl-test --rm -it --image=curlimages/curl --restart=Never -- \
  curl -I http://<service>.<namespace>.svc.cluster.local
```

One `200` exercises CoreDNS, Service allocation, eBPF forwarding, endpoint
selection and — if the backend is on another node — cross-node native
routing.

> Full detail: **[docs/traffic-flows.md](docs/traffic-flows.md)** — four
> packet paths hop by hop, plus a table for distinguishing failures that
> present identically.

---

## 8. Public application edge

### 8.1 Gateway API instead of Ingress

![Ingress mixes concerns that Gateway API separates](docs/assets/diagrams/article/10-ingress-vs-gateway-api.png)

An `Ingress` object mixes the hostname, the TLS certificate, the accepted
paths and the backend service into one resource. That works when one team owns
both the cluster and the application. It stops working when the cluster is a
platform, because there is no seam between platform-owned and tenant-owned
concerns.

Gateway API splits the same functionality across three resources with three
owners:

A tenant can change where their own traffic goes without being able to
redefine the public listener or the TLS configuration.

**Gateway API is the only routing model in the cluster.** Traefik's own
resource provider and the Ingress provider are both disabled, so there is one
answer to "how does traffic reach this application" and one place to audit.

### 8.2 The edge as a host-network DaemonSet

The load balancer already forwards ports 80 and 443 to every node, so Traefik
runs as a DaemonSet with `hostNetwork: true` and binds the nodes' real ports.
No Service in front, no NodePort layer:

```text
LB → node:443 → Traefik            instead of
LB → node:32xxx → Service → Traefik
```

Every load-balancer backend therefore has a local proxy. The tradeoff is that
ports 80 and 443 belong to Traefik on every node, which is why RKE2's bundled
ingress controller is disabled in [section 6.1](#61-the-rke2-configuration-contract).

### 8.3 Binding privileged ports without running as root

![The capability chain that lets an unprivileged process bind port 80](docs/assets/diagrams/article/11-traefik-port-binding.png)

Ports below 1024 need `CAP_NET_BIND_SERVICE`, and the capability must be on
the binary itself rather than merely granted to the container. The image
filesystem is read-only, so an init container copies the binary into a
writable volume, a second applies `setcap`, and the main container runs
unprivileged as UID 65532.

`allowPrivilegeEscalation: true` is required — not to gain privilege, but
because `no_new_privs` would otherwise stop the file capability taking effect
at exec. All other capabilities are dropped.

Five links in that chain, and breaking any one produces a pod that starts,
reports healthy, and binds nothing.

### 8.4 Deploying the edge

**Step 1 — install the edge controller.**

```bash
make edge
```

The values that matter, all templated from the environment configuration:

```yaml
deployment:
  kind: DaemonSet
hostNetwork: true
service:
  enabled: false          # no Service: the host ports are the entry point
ingressClass:
  enabled: false
providers:
  kubernetesGateway:
    enabled: true         # the only routing model
  kubernetesCRD:
    enabled: false
  kubernetesIngress:
    enabled: false
securityContext:
  runAsNonRoot: true
  runAsUser: 65532
  allowPrivilegeEscalation: true    # for the file capability, not for privilege
  capabilities:
    drop: [ALL]
    add: [NET_BIND_SERVICE]
tolerations:
  - key: node-role.kubernetes.io/control-plane
    operator: Exists
    effect: NoSchedule
```

**Step 2 — create the routing contract.**

```bash
kubectl apply -k kubernetes/platform/gateway-api

kubectl get gatewayclass
```

**Step 3 — verify on the host, not in the API.**

```bash
# On a node. A Running pod does not prove a port is bound; this does.
ss -lntp | egrep ':80|:443'

# The edge needs to read EndpointSlices to resolve backends.
kubectl auth can-i get endpointslices.discovery.k8s.io \
  --as system:serviceaccount:traefik-system:traefik
```

Then confirm the load balancer reports all three backends healthy, with TCP
health checks.

---

## 9. Automated TLS

### 9.1 How issuance works

![The full certificate issuance path](docs/assets/diagrams/article/12-automatic-tls-flow.png)

cert-manager issues and renews every certificate through an ACME HTTP-01
solver that uses Gateway API.

### 9.2 The naming contract

A shared `ClusterIssuer` attaches its solver route to a `Gateway` in the
requesting namespace, so it must know that Gateway's name and listener name in
advance. Every tenant Gateway is therefore named `platform-gateway` with a
listener named `http`.

This is a contract rather than a preference. Break it in one namespace and
certificate issuance fails for that tenant alone, which is an unpleasant thing
to debug from the outside.

Certificates also carry a temporary-certificate annotation, so that the HTTPS
listener comes up before a real certificate exists and the solver route has
something to attach to:

```yaml
metadata:
  annotations:
    cert-manager.io/issue-temporary-certificate: "true"
```

### 9.3 Deploying certificate automation

**Step 1 — install cert-manager with Gateway API support enabled.**

```bash
make tls
```

**Step 2 — create both issuers.** Staging first, always.

```bash
kubectl apply -k kubernetes/platform/cert-issuers

kubectl get clusterissuer
```

```yaml
apiVersion: cert-manager.io/v1
kind: ClusterIssuer
metadata:
  name: platform-acme-issuer-staging
spec:
  acme:
    server: https://acme-staging-v02.api.letsencrypt.org/directory
    email: <acme-account-email>        # from the secret store
    privateKeySecretRef:
      name: platform-acme-staging-account-key
    solvers:
      - http01:
          gatewayHTTPRoute:
            serviceType: ClusterIP
            parentRefs:
              - group: gateway.networking.k8s.io
                kind: Gateway
                name: platform-gateway     # the naming contract
                sectionName: http
```

**Step 3 — publish a hostname.** A tenant Gateway, a certificate, and a route.

```bash
kubectl apply -k kubernetes/examples/echo-tls
```

```yaml
apiVersion: gateway.networking.k8s.io/v1
kind: Gateway
metadata:
  name: platform-gateway
  namespace: tenant-demo
spec:
  gatewayClassName: traefik
  listeners:
    - name: http
      protocol: HTTP
      port: 80
      hostname: app.example.com
      allowedRoutes:
        namespaces:
          from: Same
    - name: https
      protocol: HTTPS
      port: 443
      hostname: app.example.com
      tls:
        mode: Terminate
        certificateRefs:
          - kind: Secret
            name: app-example-com-tls
      allowedRoutes:
        namespaces:
          from: Same
```

**Step 4 — watch issuance, and test the challenge path if it stalls.**

```bash
kubectl -n tenant-demo get gateway,httproute,certificate -o wide
kubectl -n tenant-demo get certificate -w

# If a challenge exists but never completes, serve the token yourself
kubectl -n tenant-demo get challenge
curl -i --resolve app.example.com:80:203.0.113.10 \
  "http://app.example.com/.well-known/acme-challenge/<token>"
```

**Step 5 — promote to production only after staging succeeds.**

```bash
kubectl -n tenant-demo patch certificate app-example-com-tls --type=merge \
  -p '{"spec":{"issuerRef":{"kind":"ClusterIssuer","name":"platform-acme-issuer"}}}'

kubectl -n tenant-demo delete secret app-example-com-tls --ignore-not-found
kubectl -n tenant-demo delete challenge,order,certificaterequest --all

kubectl -n tenant-demo get certificate -w
curl -kI --resolve app.example.com:443:203.0.113.10 https://app.example.com/
```

Production ACME rate limits mean a routing mistake made against production
turns one problem into two, with a waiting period attached.

---

## 10. Persistent storage

### 10.1 A dedicated disk per node

![Volume replicas placed across separate physical nodes](docs/assets/diagrams/article/14-longhorn-volume-placement.png)

Each node has a second disk mounted at `/var/lib/longhorn`, by filesystem UUID
with `noatime`.

If a workload fills its volume and that volume lives on `/`, the kubelet's
working directories fill, the container runtime cannot write, and a node that
is also an etcd member and API server starts failing. One application's
storage problem becomes a control-plane outage. A separate device makes a full
disk a storage error, which is what it is.

Mounting by UUID rather than by kernel device name matters because device
names depend on discovery order and are not stable identifiers.

### 10.2 Two replicas, not three

| | 2 replicas | 3 replicas |
| --- | --- | --- |
| Raw capacity per logical GB | 2× | 3× |
| Write amplification | 2 copies | 3 copies |
| Survives one node loss | Yes | Yes |
| Survives two node losses | No | Storage might — but etcd quorum is already gone |

On a three-node cluster, losing two nodes means the control plane has lost
quorum: nothing schedules, nothing attaches, the platform is not serving. Data
surviving that event does not make the platform available. The third replica
costs 50% more capacity and a third of every write to buy durability in a
state where the system is already down.

> The correct replica count is not the largest available. It is the number
> that matches the failure the rest of the system can still survive.

### 10.3 The storage class

Being the default is the point: a workload asks for `storage: 10Gi` and does
not need to know what implements it. The same contract a managed cloud
Kubernetes offers, on owned hardware.

`Retain` means deleting a claim releases the volume but does not erase the
data. The cost is that released volumes accumulate and reclaiming capacity
becomes a deliberate action — that manual step is the safety property being
paid for.

### 10.4 Persistence is not backup

Two replicas across two failure domains is a high-availability property. It
protects against **hardware failure** and nothing else — not corruption, not
ransomware, not accidental mass deletion, not site loss. A corrupt write is
replicated faithfully to both copies, promptly and correctly.

This platform ran without an off-cluster backup target. That is recorded as a
gap in [docs/storage-design.md](docs/storage-design.md) and the recovery path
is written up in
[docs/runbooks/longhorn-restore.md](docs/runbooks/longhorn-restore.md), which
is explicit that configuring a target is the outstanding work rather than
something already done.

### 10.5 Deploying storage

**Step 1 — prepare the dedicated disks.** This formats a device, so it
requires explicit confirmation and refuses anything outside its allowlist.

```bash
make storage-disks
```

```bash
# What the role does, on each node
findmnt /var/lib/longhorn
df -h /var/lib/longhorn
```

**Step 2 — mark which nodes are storage nodes.** Explicitly, so that a node
added later does not silently become one.

```bash
for n in rke2-cp-01 rke2-cp-02 rke2-cp-03; do
  kubectl label node "$n" node.longhorn.io/create-default-disk=true --overwrite
done
```

**Step 3 — install Longhorn.**

```bash
make storage

kubectl -n longhorn-system get pods -o wide
```

Every sub-component needs a control-plane toleration independently. A single
one missed leaves that workload `Pending` while everything else runs, which is
the most common failure at this step.

**Step 4 — create the default storage class.**

```bash
kubectl apply -k kubernetes/platform/storage
```

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: platform-block
  annotations:
    storageclass.kubernetes.io/is-default-class: "true"
provisioner: driver.longhorn.io
allowVolumeExpansion: true
reclaimPolicy: Retain
parameters:
  numberOfReplicas: "2"
  dataLocality: "best-effort"
  replicaAutoBalance: "best-effort"
  fsType: "ext4"
```

**Step 5 — read the settings back from the cluster**, not from the values file
that requested them.

```bash
kubectl get storageclass -o wide
kubectl -n longhorn-system get nodes.longhorn.io
kubectl -n longhorn-system get settings.longhorn.io default-replica-count
kubectl -n longhorn-system get settings.longhorn.io default-data-path
```

**Step 6 — prove persistence, rather than provisioning.** A `Bound` claim
proves provisioning worked. It says nothing about whether data survives.

```bash
kubectl apply -k kubernetes/examples/persistence

POD=$(kubectl -n storage-demo get pod -l app=writer \
  -o jsonpath='{.items[0].metadata.name}')
kubectl -n storage-demo exec "$POD" -- tail -5 /data/test.txt

kubectl -n storage-demo delete pod "$POD"
sleep 20

POD=$(kubectl -n storage-demo get pod -l app=writer \
  -o jsonpath='{.items[0].metadata.name}')
kubectl -n storage-demo exec "$POD" -- tail -5 /data/test.txt
```

The same bytes read back from a different pod is the assertion that matters.

> Full detail: **[docs/storage-design.md](docs/storage-design.md)** — disks,
> replica placement, `Retain`, expansion, and the distinction between
> persistence and backup.

---

## 11. Private administrative access

### 11.1 The problem, made concrete

![The private path in, set against the public path it does not use](docs/assets/diagrams/article/15-private-access.png)

The Longhorn interface makes the general problem concrete. It works perfectly
as a ClusterIP Service. Reaching it means either `kubectl port-forward` — fine
once, not an access model — or publishing it through Traefik, which turns an
administrative surface into an internet-facing one.

Neither scales, and the list of internal services only grows: storage
interface, flow observability, database consoles, operator dashboards,
internal APIs.

### 11.2 One mesh peer inside the cluster

<!-- diagram:private-access -->

```mermaid
flowchart LR
  subgraph publicPath["Public edge · tenant application traffic"]
    direction TB
    u1["Any internet client"]
    u2["External load balancer<br/>:80 and :443"]
    u3["Traefik and Gateway API<br/>hostname-routed, TLS terminated"]
    u4["Tenant application services<br/>published deliberately"]
    u1 --> u2 --> u3 --> u4
  end

  subgraph privatePath["Private administrative path"]
    direction TB
    d1["Authorised device<br/>enrolled mesh peer<br/>in the admin group"]
    d2["Private mesh overlay<br/>identity-based policy"]
    d3["Mesh router pod<br/>ip_forward = 1 · NET_ADMIN<br/>advertises 10.42.0.0/16<br/>and 10.43.0.0/16"]
    d4["Cluster-internal networks<br/>Pod CIDR 10.42.0.0/16<br/>Service CIDR 10.43.0.0/16"]
    s1["Storage UI<br/>ClusterIP only"]
    s2["Flow observability<br/>ClusterIP only"]
    s3["Internal APIs<br/>ClusterIP only"]
    d1 --> d2 --> d3 -->|"forwards and SNATs"| d4
    d4 --> s1
    d4 --> s2
    d4 --> s3
  end

  blocked["Internet client reaching for<br/>an administrative service"]
  blocked -.->|"no route exists to follow"| d4

  classDef pubStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef privStyle fill:#f1ecfa,stroke:#5f4a9b,stroke-width:2px,color:#1d1533
  classDef innerStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  classDef adminStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  classDef warnStyle fill:#fbeceb,stroke:#a4443c,stroke-width:2px,color:#3d1512
  class u1,u2,u3,u4 pubStyle
  class d1,d2,d3 privStyle
  class d4 innerStyle
  class s1,s2,s3 adminStyle
  class blocked warnStyle

  style publicPath fill:#f7fafd,stroke:#b8cee2,stroke-width:1px,color:#12212f
  style privatePath fill:#fdfbff,stroke:#cdc0e4,stroke-width:1px,color:#1d1533
```

<!-- /diagram:private-access -->

A single peer runs as a pod and advertises the whole pod and Service CIDRs to
a private overlay. Authorised devices get a route to `10.42.0.0/16` and
`10.43.0.0/16`, and internal services stay ordinary ClusterIP Services with no
`Gateway`, no `HTTPRoute` and no public hostname.

**The property that makes it scale:** adding an internal service requires no
access-path work. The route to the network it lives on already exists.

**The property that makes it safe:** from the internet there is no route at
all. The boundary is the absence of a path, not a rule that could be
misconfigured.

Two pod settings do the actual work:

- `net.ipv4.ip_forward=1` — the pod receives packets addressed to *other*
  destinations and must forward them. Without it the packet arrives and stops.
- `NET_ADMIN` — the peer creates and manages its interface and routes inside
  the pod network namespace.

Masquerading is required for the return path. Without it a backend pod
receives a packet from a mesh address and has no route to reply, because
nothing in the cluster routing table knows the mesh address space.

### 11.3 Deploying private access

**Step 1 — create the enrolment secret from the secret store.** Never from a
file in this repository.

```bash
kubectl create namespace netbird
kubectl -n netbird create secret generic mesh-setup-key \
  --from-literal=NB_SETUP_KEY="$(read-from-your-secret-store mesh-setup-key)"
```

**Step 2 — deploy the router.**

```bash
kubectl apply -k kubernetes/access/netbird

kubectl -n netbird rollout status deploy/netbird-router --timeout=5m
kubectl -n netbird exec deploy/netbird-router -- netbird status -d
```

```yaml
spec:
  template:
    spec:
      securityContext:
        sysctls:
          - name: net.ipv4.ip_forward
            value: "1"
      containers:
        - name: netbird
          image: netbirdio/netbird:<pinned-version>   # never :latest
          securityContext:
            capabilities:
              add: [NET_ADMIN]
```

**Step 3 — advertise the routes in the mesh control plane.**

```text
Routing peer:  rke2-platform-mesh-router
Networks:      10.42.0.0/16, 10.43.0.0/16
Masquerade:    enabled
Policy:        administrators group → cluster networks
```

**Step 4 — verify from inside, then from outside.**

```bash
# From the router pod's own network namespace
NBPOD=$(kubectl -n netbird get pod -l app=netbird-router \
  -o jsonpath='{.items[0].metadata.name}')
kubectl -n netbird debug -it pod/$NBPOD --image=curlimages/curl \
  --target=netbird -- \
  curl -I http://longhorn-frontend.longhorn-system.svc.cluster.local

# From an enrolled administrative device
netbird status -d
ip route get 10.43.0.50
curl -I --connect-timeout 5 http://10.43.0.50
```

**Step 5 — confirm the negative.** From an unenrolled network, the
administrative service must be unreachable. That is the actual security
property, and it is the one nobody tests.

If a route exists but the destination times out, there are three possible
causes and they are indistinguishable from the client — see
[docs/runbooks/troubleshooting.md](docs/runbooks/troubleshooting.md) for the
technique that separates them.

---

## 12. Multi-tenancy boundaries

### 12.1 Namespace-scoped RBAC

![What RBAC can express, and where admission control becomes necessary](docs/assets/diagrams/article/13-rbac-vs-admission-policy.png)

Tenants get a namespace-scoped `Role` — deliberately not a `ClusterRole`:

| Resources | Verbs |
| --- | --- |
| `services`, `secrets`, `configmaps`, `pods`, `persistentvolumeclaims` | full CRUD |
| `deployments`, `replicasets` | full CRUD |
| `gateways`, `httproutes` | full CRUD |
| `certificates`, `certificaterequests` | full CRUD |
| `orders`, `challenges` (ACME) | **read-only** — cert-manager owns their lifecycle |

`allowedRoutes.namespaces.from: Same` on the Gateway means an `HTTPRoute` in
one namespace cannot attach itself to another namespace's entry point.

### 12.2 The boundary RBAC cannot express

RBAC authorises **verbs on resource kinds**:

> this subject may `create` `gateways` in namespace `tenant-a`

It cannot express:

> this subject may only create Gateways for hostnames it owns

The hostname is a *field inside the object*, and Kubernetes authorisation
operates on the API call rather than on field values. Closing that gap
requires admission control backed by authoritative tenant-to-domain records.

This is named rather than buried. A platform that looks multi-tenant but
enforces tenancy by operator discipline should say so, and this one does:
until `kubernetes/platform/admission-policies/` is enforced, hostname
ownership is a convention.

### 12.3 Deploying a tenant

```bash
kubectl apply -k kubernetes/platform/tenant-rbac
kubectl apply -k kubernetes/examples/tenant
```

The bundle creates a namespace, a ServiceAccount, the namespace-scoped Role
and its RoleBinding, Pod Security Admission labels, a default-deny
NetworkPolicy with DNS and ingress allowances, a ResourceQuota and a
LimitRange.

```bash
# Assert the boundary rather than assuming it
kubectl auth can-i --list \
  --as system:serviceaccount:tenant-demo:tenant-selfservice -n tenant-demo

# These must all be denied
kubectl auth can-i create clusterroles \
  --as system:serviceaccount:tenant-demo:tenant-selfservice
kubectl auth can-i get secrets -n other-tenant \
  --as system:serviceaccount:tenant-demo:tenant-selfservice
kubectl auth can-i update challenges -n tenant-demo \
  --as system:serviceaccount:tenant-demo:tenant-selfservice
```

A permission model is only as good as the denials you have actually checked.

---

## 13. Failure model

| # | Failure | Cluster serving? | Data at risk? |
| --- | --- | --- | --- |
| 1 | One physical host lost | Yes | No |
| 2 | One RKE2 node lost | Yes | No |
| 3 | One etcd member lost | Yes | No |
| 4 | Two nodes lost | **No** | Yes, if the wrong two |
| 5 | Pod fabric lost | Partially | Yes — rebuild risk |
| 6 | Control fabric lost | **No** | No |
| 7 | Load balancer lost | Internally yes, externally no | No |
| 8 | MTU mismatch | Appears to, then does not | No |
| 9 | Longhorn replica lost | Yes | Reduced redundancy |
| 10 | Storage corruption | Yes | **Yes** |

Two entries deserve emphasis, because they are the direct cost of design
decisions made elsewhere in this document.

**Pod fabric loss** is the failure mode created by choosing native routing.
Cross-node pod traffic stops and there is no overlay to fall back on. The
control plane is unaffected and same-node traffic continues, so the cluster
looks healthy in `kubectl get nodes` while Services fail intermittently
depending on which endpoint eBPF selects.

**Two-node loss** is the design limit of a three-node cluster, and it is the
reason the storage layer uses two replicas rather than three.

> Full detail: **[docs/failure-model.md](docs/failure-model.md)** — each
> scenario with expected effect, what continues, what fails and mitigations in
> place. Recovery procedures are in
> [docs/runbooks/](docs/runbooks/README.md).

---

## 14. Security model

### 14.1 Trust boundaries

```text
INTERNET            untrusted; four TCP ports reachable
  ↓
PUBLIC EDGE         hostname routing, TLS termination, namespace attachment
  ↓
CLUSTER NETWORK     pod and Service CIDRs
  ↓
NAMESPACE           RBAC on API verbs and resource kinds

ADMIN PATH          private mesh → router pod → cluster CIDRs
CONTROL FABRIC      API, supervisor, etcd, kubelet — nodes and LB only
POD FABRIC          node-to-node only; all IP traffic between the three nodes
```

### 14.2 What is enforced

| Control | Effect |
| --- | --- |
| Hostname routing | A request only reaches a backend if `Host` or SNI matches a declared listener |
| TLS per hostname | Certificates issued and renewed automatically, referenced by Secret |
| `allowedRoutes … from: Same` | A route cannot attach to another namespace's Gateway |
| Gateway API only | One way to publish a route, one place to audit |
| Edge runs unprivileged | UID 65532, all capabilities dropped except `NET_BIND_SERVICE`, `seccompProfile: RuntimeDefault` |
| Namespace-scoped tenant Role | No cluster-wide rights; ACME objects read-only |
| Administrative services unrouted | No Gateway, no HTTPRoute, no public hostname |
| Kubeconfig mode `0600` | Cluster-admin credentials are not world-readable on a node |
| Secrets outside version control | Cluster token, mesh enrolment key and ACME account material live in a secret store |

### 14.3 The pod fabric firewall rule

With an overlay you can filter narrowly, because all pod traffic is inside one
UDP port. With native routing the packets are the workloads' own traffic, in
whatever protocol they use. The security model for that interface is therefore
**restrict by address, not by port**: only the three node addresses belong on
that network, and between them all IP traffic must pass.

> Full detail: **[docs/security-model.md](docs/security-model.md)** — trust
> boundaries, control-plane exposure, secrets, namespace boundaries, storage
> risks, supply chain and known limitations.

---

## 15. Component baseline

Versions deployed and exercised together.

| | Component | Version | Notes |
| --- | --- | --- | --- |
| <img alt="RKE2" src="docs/assets/logos/rke2.svg" width="18"> | RKE2 | `v1.35.5+rke2r2` | `cni: none`, `disable-kube-proxy: true`, bundled ingress disabled |
| <img alt="Cilium" src="docs/assets/logos/cilium.svg" width="18"> | Cilium | `1.19.4` | Native routing, kube-proxy replacement, cluster-pool IPAM `/22`, MTU 1400, Hubble |
| <img alt="Kubernetes" src="docs/assets/logos/kubernetes.svg" width="18"> | Gateway API | `v1.5.1` | Standard channel, server-side apply |
| <img alt="Traefik" src="docs/assets/logos/traefik.svg" width="18"> | Traefik | `v3.7.5` | DaemonSet, hostNetwork, Gateway API provider only |
| <img alt="cert-manager" src="docs/assets/logos/cert-manager.svg" width="18"> | cert-manager | `v1.20.2` | `enableGatewayAPI: true` |
| <img alt="Longhorn" src="docs/assets/logos/longhorn.svg" width="18"> | Longhorn | `1.12.0` | Dedicated disks, 2 replicas, `Retain`, control-plane tolerations |
| <img alt="Debian" src="docs/assets/logos/debian.svg" width="18"> | Debian | `13` | Guest OS |
| <img alt="Kubernetes" src="docs/assets/logos/kubernetes.svg" width="18"> | Pod CIDR | `10.42.0.0/16` | `/22` per node |
| <img alt="Kubernetes" src="docs/assets/logos/kubernetes.svg" width="18"> | Service CIDR | `10.43.0.0/16` | Cluster DNS `10.43.0.10` |

Two preconditions to verify rather than assume, because both fail at cluster
bootstrap in ways that look like something else:

- eBPF kube-proxy replacement requires Linux kernel 5.8 or newer.
- The chart version and the application version must agree. A values file can
  pin an application version while the chart around it moves, and the two then
  disagree silently. Every chart is pinned in
  [`helmfile/`](helmfile/README.md) for that reason.

---

## 16. Verification

The principle throughout: **assert the property, not its proxy.**

| Weak assertion | What it proves | Strong assertion |
| --- | --- | --- |
| The edge pod is `Running` | The scheduler was satisfied | `ss -lntp` shows the host bound on `:80` and `:443` |
| A claim is `Bound` | Provisioning worked | Write, delete the pod, read the same bytes from its replacement |
| A Helm release is `deployed` | The chart applied | Read the setting back from the cluster |
| A node is `Ready` | The kubelet is talking | Its `INTERNAL-IP` is on the pod fabric |

```bash
make verify      # static checks, then behavioural assertions
make evidence    # sanitized record of what ran and what it found
```

The per-stage verification commands are in each deployment subsection above.
[`tests/README.md`](tests/README.md) describes the three levels and — more
usefully — what each level cannot prove. A single-node Kubernetes environment
cannot reproduce three failure domains, a shared Layer 2 pod fabric, a
1400-byte underlay, real host port binding on separate machines, or replica
placement across physical nodes. Those are the properties this architecture
rests on.

### Failures where the symptom pointed at the wrong layer

| Symptom | Actual cause |
| --- | --- |
| Load balancer reports port 80 unhealthy, the edge is fine | HTTP health check against hostname-based routing returns a legitimate `404` |
| Edge pod `Running` but nothing listening on `:80` | The `setcap` capability chain, broken at one of five links |
| `Gateway` never becomes ready | Missing TLS Secret — a bootstrap ordering problem, not a misconfiguration |
| Storage components stay `Pending` | One sub-component missing a control-plane toleration |
| CNI cannot reach the API | The endpoint it bootstraps against was never verified |
| Mesh route exists, destination times out | Three different causes, indistinguishable without a capture at the router |

That last one is worth the technique: attaching a debug container to the
router pod's own network namespace converts "the private network is broken"
into a question with three distinguishable answers.

> Full narrative: **[docs/case-study.md](docs/case-study.md)** — constraints,
> the decisions that were load-bearing, validation performed, tradeoffs and
> known risks.

---

## 17. Operations

| Runbook | Use it when |
| --- | --- |
| [bootstrap](docs/runbooks/bootstrap.md) | Building a new environment, or rebuilding one |
| [upgrade](docs/runbooks/upgrade.md) | Moving RKE2 or a component to a new version |
| [node-failure](docs/runbooks/node-failure.md) | A machine or a node has been lost |
| [etcd-restore](docs/runbooks/etcd-restore.md) | Cluster state must be restored from a snapshot |
| [longhorn-restore](docs/runbooks/longhorn-restore.md) | Volume data must be recovered |
| [troubleshooting](docs/runbooks/troubleshooting.md) | A symptom is pointing at the wrong layer |

Two operational constraints follow directly from the topology, and both are
easy to get wrong:

**Upgrades take one node at a time.** Three nodes with a quorum of two means
that during an upgrade the cluster is running at exactly its minimum with no
margin. A second failure in that window stops the cluster, which is why a
current snapshot comes first.

**Losing a machine is recoverable; losing two is a restore.** The replacement
node belongs in the *same* failure domain — a different physical host from the
other two. Rebuilding onto a host that already runs a node recreates the
condition the topology exists to prevent.

Each runbook states whether its procedure has been exercised. The recovery
paths largely have not, and they say so: a recovery procedure nobody has run
is a plan rather than a capability.

---

## 18. Repository layout

```text
├── README.md                    this document
├── config/
│   ├── schema.json              the configuration contract, machine-checkable
│   ├── examples/lab.yaml        a complete worked environment
│   └── environments/            real environments, untracked by design
├── terraform/                   underlay: fabrics, load balancer, machines
│   ├── modules/underlay-network/
│   ├── modules/proxmox-rke2-vm/
│   └── environments/<env>/
├── ansible/                     hypervisor networking, hosts, RKE2
│   ├── inventories/<env>/
│   ├── playbooks/
│   └── roles/
├── helmfile/                    pinned platform components, in order
│   ├── helmfile.yaml.gotmpl
│   ├── environments/
│   └── values/
├── kubernetes/                  authored platform resources
│   ├── platform/                routing, issuers, storage, tenancy, policy
│   ├── access/netbird/          the private administrative path
│   └── examples/                echo-tls, persistence, tenant
├── scripts/
│   ├── validate-config         configuration and invariant checks
│   ├── sync-diagrams.sh         keep embedded diagrams matching their sources
│   └── check-public-safety.sh   publication safety scan
├── tests/                       static, smoke, failure
├── evidence/                    sanitized verification records
├── docs/
│   ├── architecture.md          topology, failure domains, layers, boundaries
│   ├── network-design.md        segmentation, MTU, identity, native routing
│   ├── traffic-flows.md         four packet paths, hop by hop
│   ├── storage-design.md        disks, replicas, Retain, persistence vs backup
│   ├── failure-model.md         ten scenarios with effects and mitigations
│   ├── security-model.md        trust boundaries, controls, limitations
│   ├── case-study.md            engineering narrative and debugging discoveries
│   ├── articles.md              the published write-up behind this work
│   ├── adr/                     eight architecture decision records
│   ├── runbooks/                six operational procedures
│   └── assets/
│       ├── logos/               component logos used in this document
│       └── diagrams/
│           ├── article/         figures from the published articles
│           └── mermaid/         diagram sources embedded in the documents
├── .github/workflows/           validate, docs, security
├── Makefile                     stages and checks
└── SECURITY.md CONTRIBUTING.md LICENSE
```

Each of `terraform/`, `ansible/`, `helmfile/`, `kubernetes/`, `tests/` and
`evidence/` carries a README stating the contract that layer must satisfy and
its current state.

### Working with the repository

```bash
make check           # markdown lint, links, structure, diagram sync, safety scan
make diagrams        # write each diagram source into the documents that embed it
make publish-check   # full pre-publication audit, including Git history
```

Diagrams are Mermaid sources under
[`docs/assets/diagrams/mermaid/`](docs/assets/diagrams/mermaid), embedded in
the documents as fenced blocks that GitHub renders directly. A reader needs no
toolchain, the diagrams stay diffable as text, and `make diagrams-check` fails
if an embedded copy has drifted from its source.

---

## 19. Architecture decisions

Each record states the situation that forced the decision, what was chosen,
what was rejected and why, and what the choice costs to operate.

| # | Decision | Turns on |
| --- | --- | --- |
| [0001](docs/adr/0001-compact-three-node-topology.md) | Compact three-node topology | Three machines is the minimum for etcd fault tolerance and the maximum available |
| [0002](docs/adr/0002-separate-control-and-pod-networks.md) | Separate control and pod networks | etcd is latency-sensitive; pod traffic is bursty; sharing a wire couples them |
| [0003](docs/adr/0003-cilium-native-routing.md) | Cilium native routing instead of an overlay | The nodes already share Layer 2 adjacency |
| [0004](docs/adr/0004-cilium-kube-proxy-replacement.md) | Cilium eBPF kube-proxy replacement | O(1) service lookup, and one networking system instead of two |
| [0005](docs/adr/0005-gateway-api.md) | Gateway API instead of Ingress | Ingress has no seam between platform-owned and tenant-owned concerns |
| [0006](docs/adr/0006-traefik-host-network.md) | Traefik as a host-network DaemonSet | The load balancer already forwards the standard ports to every node |
| [0007](docs/adr/0007-longhorn-replication.md) | Longhorn replication and storage policy | The replica count should match the failure the system can survive |
| [0008](docs/adr/0008-private-administrative-access.md) | Private administrative access | Adding an internal service should not mean adding an access path |

0001 and 0002 are load-bearing: change either and most of the rest has to be
reconsidered rather than adjusted.

---

## 20. References

Full implementation write-up:

- [Building a Distributed System for Private Cloud — Part 1: Installing RKE2, Cilium, eBPF Native Routing](https://medium.com/@ahmedmaherbf/building-a-distributed-system-for-private-cloud-part-1-installing-rke2-cilium-ebpf-native-routing-a71a82a71f99)
- [Building a Distributed System for Private Cloud — Part 2: Gateway API, Distributed Storage, and Automated TLS](https://medium.com/@ahmedmaherbf/building-a-distributed-system-for-private-cloud-part-2-gateway-api-distributed-storage-and-d231c5e6d831)

Project documentation:

| Document | Contents |
| --- | --- |
| [Architecture](docs/architecture.md) | Topology, failure domains, platform layers, component responsibilities |
| [Network design](docs/network-design.md) | Segmentation, MTU, node identity, native routing, eBPF services |
| [Traffic flows](docs/traffic-flows.md) | Four packet paths documented hop by hop |
| [Storage design](docs/storage-design.md) | Disks, replica placement, Retain, persistence versus backup |
| [Failure model](docs/failure-model.md) | Ten scenarios with effects, mitigations and gaps |
| [Security model](docs/security-model.md) | Trust boundaries, controls and known limitations |
| [Case study](docs/case-study.md) | Engineering narrative, tradeoffs and debugging discoveries |
| [Architecture decisions](docs/adr/) | Eight ADRs with rejected alternatives |
| [Runbooks](docs/runbooks/README.md) | Bootstrap, upgrade, node failure, restore, troubleshooting |
| [Configuration contract](config/README.md) | Environment schema and conventions |
| [Diagrams](docs/assets/diagrams/README.md) | Diagram sources, embedding and content rules |

Upstream projects:

| | Component | Reference |
| --- | --- | --- |
| <img alt="RKE2" src="docs/assets/logos/rke2.svg" width="20"> | RKE2 | [docs.rke2.io](https://docs.rke2.io/) |
| <img alt="Kubernetes" src="docs/assets/logos/kubernetes.svg" width="20"> | Gateway API | [gateway-api.sigs.k8s.io](https://gateway-api.sigs.k8s.io/) |
| <img alt="Cilium" src="docs/assets/logos/cilium.svg" width="20"> | Cilium | [cilium.io](https://cilium.io/) |
| <img alt="eBPF" src="docs/assets/logos/ebpf.svg" width="20"> | eBPF | [ebpf.io](https://ebpf.io/) |
| <img alt="Traefik" src="docs/assets/logos/traefik.svg" width="20"> | Traefik | [traefik.io](https://traefik.io/) |
| <img alt="cert-manager" src="docs/assets/logos/cert-manager.svg" width="20"> | cert-manager | [cert-manager.io](https://cert-manager.io/) |
| <img alt="Let's Encrypt" src="docs/assets/logos/letsencrypt.svg" width="20"> | Let's Encrypt | [letsencrypt.org](https://letsencrypt.org/) |
| <img alt="Longhorn" src="docs/assets/logos/longhorn.svg" width="20"> | Longhorn | [longhorn.io](https://longhorn.io/) |
| <img alt="etcd" src="docs/assets/logos/etcd.svg" width="20"> | etcd | [etcd.io](https://etcd.io/) |
| <img alt="Proxmox" src="docs/assets/logos/proxmox.svg" width="20"> | Proxmox VE | [proxmox.com](https://www.proxmox.com/) |
| <img alt="Helm" src="docs/assets/logos/helm.svg" width="20"> | Helm | [helm.sh](https://helm.sh/) |

---

## Notes on this repository

The architecture documented here was designed and implemented on owned
hardware, and this repository is the reference write-up of that work.

The prose, the configuration contract and the Mermaid diagrams use a synthetic
example topology — `example.com`, `host-01`–`host-03`, `rke2-cp-01`–`rke2-cp-03`,
and addresses from RFC 1918 and the RFC 5737 documentation ranges. The figures
under [`docs/assets/diagrams/article/`](docs/assets/diagrams/article) are
reproduced from the published articles as they appear there, and some of them
show the original environment's private VLAN identifiers and RFC 1918
addressing.

The commands in each deployment section describe the interface this repository
defines for building the platform. The declarative sources behind that
interface are being committed layer by layer; each of
[`terraform/`](terraform/README.md), [`ansible/`](ansible/README.md),
[`helmfile/`](helmfile/README.md), [`kubernetes/`](kubernetes/README.md) and
[`tests/`](tests/README.md) states the contract it must satisfy and how far it
has got. Where an operational procedure has not been exercised on a real
cluster, the runbook for it says so rather than implying otherwise.

No credentials, tokens or key material appear anywhere in this repository, and
nothing here connects to a running system.
[`scripts/check-public-safety.sh`](scripts/check-public-safety.sh) and Gitleaks
enforce that on every push.

Adapt this to your own environment, failure model and security requirements
before running it.

## License

[MIT](LICENSE) © 2026 Ahmed Maher.
