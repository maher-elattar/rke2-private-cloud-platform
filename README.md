# RKE2 Private Cloud Platform

| <img src="docs/assets/logos/kubernetes.svg" alt="Kubernetes" width="42"> | <img src="docs/assets/logos/rke2.svg" alt="RKE2" width="42"> | <img src="docs/assets/logos/etcd.svg" alt="etcd" width="42"> | <img src="docs/assets/logos/cilium.svg" alt="Cilium" width="42"> | <img src="docs/assets/logos/ebpf.svg" alt="eBPF" width="42"> | <img src="docs/assets/logos/traefik.svg" alt="Traefik" width="42"> | <img src="docs/assets/logos/cert-manager.svg" alt="cert-manager" width="42"> | <img src="docs/assets/logos/letsencrypt.svg" alt="Let's Encrypt" width="42"> | <img src="docs/assets/logos/longhorn.svg" alt="Longhorn" width="42"> | <img src="docs/assets/logos/proxmox.svg" alt="Proxmox" width="42"> | <img src="docs/assets/logos/debian.svg" alt="Debian" width="42"> |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Kubernetes | RKE2 | etcd | Cilium | eBPF | Traefik | cert-manager | Let's Encrypt | Longhorn | Proxmox | Debian |

A production-inspired reference architecture for a highly available three-node
RKE2 private-cloud Kubernetes platform across independent Proxmox failure
domains, using Cilium eBPF native routing, Gateway API, automated TLS, Longhorn
distributed storage, and private administrative access.

![Series overview](docs/assets/diagrams/article/01-series-overview.png)

---

## Contents

1. [Problem statement](#1-problem-statement)
2. [Solution overview](#2-solution-overview)
3. [Architecture](#3-architecture)
4. [Network design](#4-network-design)
5. [Traffic flows](#5-traffic-flows)
6. [Public application edge](#6-public-application-edge)
7. [Automated TLS](#7-automated-tls)
8. [Persistent storage](#8-persistent-storage)
9. [Private administrative access](#9-private-administrative-access)
10. [Multi-tenancy boundaries](#10-multi-tenancy-boundaries)
11. [Failure model](#11-failure-model)
12. [Security model](#12-security-model)
13. [Component baseline](#13-component-baseline)
14. [Verification](#14-verification)
15. [Repository layout](#15-repository-layout)
16. [Architecture decisions](#16-architecture-decisions)
17. [References](#17-references)

---

## 1. Problem statement

### 1.1 Operating context

An organisation running its own physical servers needs Kubernetes: somewhere to
run internal services and customer-facing web workloads, with persistent state,
automatic TLS, and a real high-availability story rather than a single node and
a good backup.

Managed Kubernetes answers the hard questions on your behalf and hides them.
On owned hardware, every one of them has to be answered explicitly:

| Question | Consequence when unanswered |
| --- | --- |
| Where do the control-plane members physically live? | A single machine failure can take the majority of etcd and stop the cluster |
| What happens to etcd when a workload saturates a link? | Delayed heartbeats trigger leader elections, which present as general cluster instability |
| Does pod traffic pay a tunnel tax it does not need? | Bandwidth and CPU spent on encapsulation the underlay never required |
| How does an application get a public hostname and a valid certificate? | Manual certificate work on every new hostname, and expiry incidents |
| What happens to data when a pod is rescheduled or a node dies? | State lives on one machine and disappears with it |
| How do operators reach internal dashboards? | Either an ad-hoc tunnel per service, or an administrative UI published to the internet |
| What stops one tenant reaching another tenant's traffic? | Namespaces that look isolated but are not |

### 1.2 What the cluster inherits

The distinction this platform is built around: **a cluster schedules pods; a
platform gives an application a stable public hostname, a certificate that
renews itself, storage that outlives the pod, and a boundary a team can
operate inside.** The gap between those two things is where the engineering
went.

The second distinction is that most of the answers are not Kubernetes
settings. They are properties of the network and hardware underneath, decided
before RKE2 is installed. Kubernetes inherits a topology; the CNI cannot
compensate for one that was never designed.

### 1.3 Derived requirements

1. Survive the loss of one physical machine without losing the cluster.
2. Prevent workload traffic from destabilising the control plane.
3. Give applications a public HTTPS endpoint with certificates that renew
   themselves.
4. Provide persistent storage that survives pod rescheduling and node loss.
5. Keep administrative interfaces off the public internet.
6. Let a tenant operate inside a namespace without cluster-wide rights.

---

## 2. Solution overview

### 2.1 What the platform delivers

Three physical machines, each running a Proxmox hypervisor, each hosting one
RKE2 virtual machine. The three nodes form a control plane with embedded etcd
and also run the workloads.

Underneath Kubernetes, three separate networks carry three classes of traffic.
Inside Kubernetes, Cilium routes pod traffic natively with no overlay and
replaces kube-proxy with eBPF. At the edge, Traefik implements Gateway API on
the nodes' own ports 80 and 443, and cert-manager issues and renews every
certificate. Longhorn turns a dedicated disk on each node into replicated block
storage. A mesh router pod gives operators a private path into the cluster
networks without publishing anything.

![Platform capabilities](docs/assets/diagrams/article/08-platform-capabilities.png)

### 2.2 Design principles

| Principle | Rationale |
| --- | --- |
| One node per physical failure domain | etcd needs a majority; two members on one machine makes that machine a single point of failure |
| Control traffic and workload traffic never share a wire | etcd is latency-sensitive, pod traffic is bursty; separation removes the interaction rather than mitigating it |
| No overlay where the underlay already provides adjacency | An encapsulation header is a permanent cost paid to solve a problem this network does not have |
| One routing model, not three | Gateway API only; Ingress and controller-specific CRDs disabled, so there is one place to audit what is published |
| Replica count matches the failure the system can survive | Two storage replicas, because losing two of three nodes already costs etcd quorum |
| Safe failure modes over convenient ones | `Retain` keeps data after an accidental delete; the cost is manual cleanup |
| Internal services are unreachable by absence of a route | Not by a rule that could be misconfigured |
| Test the property, not its proxy | A `Running` pod does not prove a port is bound; a `Bound` PVC does not prove data persists |

### 2.3 The layers

```text
Physical machines  ── three hypervisors, three independent failure domains
Proxmox            ── bridges, VLAN sub-interfaces, NAT, VM lifecycle
Debian + RKE2      ── control plane, embedded etcd, no CNI, no kube-proxy
Cilium             ── pod IPAM, native routing, eBPF services, Hubble
Traefik            ── host ports 80/443, Gateway API only
cert-manager       ── ACME HTTP-01 through Gateway API
Longhorn           ── replicated volumes on dedicated disks
Mesh router        ── private path into the pod and Service networks
Workloads          ── tenant applications in their own namespaces
```

![Platform summary](docs/assets/diagrams/article/16-platform-summary.png)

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

```text
host-01 (Proxmox)          host-02 (Proxmox)          host-03 (Proxmox)
└── rke2-cp-01 (VM)        └── rke2-cp-02 (VM)        └── rke2-cp-03 (VM)
    ├── OS disk                ├── OS disk                ├── OS disk
    └── storage disk           └── storage disk           └── storage disk

FAILURE DOMAIN A           FAILURE DOMAIN B           FAILURE DOMAIN C
```

The rule the whole topology exists to enforce:

> **Never place two RKE2 server VMs on the same physical host.**

etcd uses Raft and needs a majority to acknowledge every write. Three members
means the majority is two, so one may be lost. Put two members on one machine
and that machine's failure takes both — leaving one of three, no majority, and
a cluster that cannot accept writes. Co-locating converts a fault-tolerant
cluster into a more expensive single point of failure.

| Cluster size | Quorum | Tolerated losses |
| --- | --- | --- |
| 1 | 1 | 0 |
| 2 | 2 | 0 |
| **3** | **2** | **1** |
| 5 | 3 | 2 |

### 3.3 The compact three-node model

All three nodes are RKE2 **servers**: control plane, etcd member and workload
host at once. There are no dedicated workers.

Three machines is the smallest cluster that tolerates a machine failure.
Dedicating those three to control-plane duty and adding workers means buying a
fourth and fifth machine before running anything.

The cost is real and worth stating: every node carries the
`node-role.kubernetes.io/control-plane:NoSchedule` taint, so every platform
component must tolerate it — and every sub-component of a multi-workload chart
must tolerate it independently.

![Architecture overview](docs/assets/diagrams/rendered/architecture-overview.svg)

> Full detail: **[docs/architecture.md](docs/architecture.md)** — design goals,
> physical topology, embedded etcd, the external load balancer, platform
> layers, component responsibilities and platform boundaries.

---

## 4. Network design

### 4.1 Three networks, three roles

![Control and pod networks](docs/assets/diagrams/article/02-control-and-pod-networks.png)

| Interface | Network | MTU | Carries |
| --- | --- | --- | --- |
| `eth0` | NAT egress | 1500 | Image pulls, package updates, outbound calls |
| `eth1` | Control fabric (VLAN) | 1400 | API `:6443`, supervisor `:9345`, etcd `:2379-2380`, kubelet `:10250`, ingress from the edge |
| `eth2` | Pod fabric (VLAN) | 1400 | Pod-to-pod traffic, Cilium health checks, Longhorn replication |

The two traffic classes have opposite characteristics. Control-plane traffic is
low bandwidth and highly latency-sensitive. Pod traffic is bursty, high-volume
and unpredictable — a data migration or a storage rebuild can saturate a link
for minutes.

Share one interface and an application workload can delay etcd heartbeats.
Delayed heartbeats trigger leader elections, and election storms present as
general cluster instability rather than as a network problem. Separating the
paths removes that failure mode by construction.

The pod fabric deliberately has **no gateway** — it is a node-to-node segment.
The control fabric has one, used solely to reach the load balancer's private
address.

### 4.2 How the networks reach the VM

![Proxmox three networks](docs/assets/diagrams/article/03-proxmox-three-networks.png)

Each hypervisor exposes the private VLANs to its guest through bridges over
VLAN sub-interfaces, plus a local NAT bridge for egress. The Kubernetes VM
never needs a public address.

### 4.3 Node identity — two addresses, two jobs

Each node has three addresses and Kubernetes needs two different answers.

```yaml
# /etc/rancher/rke2/config.yaml
node-ip: 10.10.2.11               # pod fabric  — Kubernetes InternalIP
kubelet-arg:
  - "node-ip=10.10.2.11"
advertise-address: 10.10.1.11     # control fabric — API server address
```

`node-ip` becomes the node's `InternalIP`, which Cilium uses as the next hop
for remote pod CIDRs and Longhorn uses for replica traffic. `advertise-address`
is what the API server tells clients to use, and it lives on the control fabric
where the load balancer is attached.

**This split is what makes the segmentation real.** Point both at the same
interface and the two fabrics collapse into one logical path.

### 4.4 MTU as an inherited constraint

The VLAN fabrics run at MTU 1400, and that value must hold at every hop:
hypervisor VLAN sub-interface, hypervisor bridge, guest interface, and Cilium.

1400 is not a Cilium tuning parameter — Cilium is inheriting a constraint from
the physical network beneath it.

One inconsistent hop does not fail loudly. `ping` succeeds, DNS resolves, TLS
handshakes complete, small requests return `200`. What breaks is large-payload
transfer, and the symptom looks like an application fault.

```bash
# 1372 bytes payload + 28 bytes headers = 1400. -M do forbids fragmentation.
ping -M do -s 1372 10.10.2.12
```

### 4.5 Native routing instead of an overlay

![VXLAN vs native routing](docs/assets/diagrams/article/07-vxlan-vs-native-routing.png)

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

| | VXLAN | Native routing |
| --- | --- | --- |
| Overhead per cross-node packet | ~50 bytes | 0 |
| Effective pod MTU on a 1400 fabric | ~1350 | 1400 |
| CPU | Encapsulate + decapsulate | None beyond routing |
| `tcpdump` shows | Outer headers, traffic nested | Real pod IPs |
| Underlay requirement | Any routable IP network | L2 adjacency |

The nodes already share an L2 segment. An overlay would cost a header on every
packet to solve a problem that does not exist here. **The tradeoff accepted:**
the pod datapath now depends on that L2 fabric, with no tunnel to fall back on.

### 4.6 eBPF service forwarding

kube-proxy is disabled at the distribution level and Cilium implements Service
forwarding with eBPF. An eBPF program at the socket layer intercepts
`connect()` before the packet is built, looks the Service up in a hash map,
and writes the real backend address in place.

| | kube-proxy (iptables) | Cilium eBPF |
| --- | --- | --- |
| Lookup | Linear chain traversal, O(n) | Hash map, O(1) |
| Update cost | Rewrite chain on change | One map entry |
| Inspectability | `iptables -L` | eBPF maps and Hubble flows |

Beyond performance: one networking system instead of two with overlapping
responsibilities, and the system that forwards traffic also reports on it.

### 4.7 The bootstrap dependency this creates

![Cilium bootstrap](docs/assets/diagrams/article/06-cilium-bootstrap-kube-proxy.png)

Cilium needs the Kubernetes API before it starts, but the normal in-cluster
route to the API is the `kubernetes` Service — and Service forwarding is
precisely what Cilium is about to provide. The dependency is circular.

It is broken by pointing Cilium at an endpoint that exists independently of
Kubernetes networking: the load balancer's private address.

```yaml
k8sServiceHost: "10.10.0.10"
k8sServicePort: "6443"
```

That endpoint must be proven reachable **before** installing Cilium. Otherwise
every later symptom looks like a CNI problem and the investigation starts in
the wrong place.

![Network routing](docs/assets/diagrams/rendered/network-routing.svg)

> Full detail: **[docs/network-design.md](docs/network-design.md)** —
> segmentation, MTU, node identity, CIDRs, native routing, kube-proxy
> replacement, the firewall model and verification commands.

---

## 5. Traffic flows

### 5.1 External HTTPS request

![Public request path](docs/assets/diagrams/article/09-public-request-path.png)

```text
Client → DNS → external L4 load balancer :443 → node :443
      → Traefik (hostNetwork) → Gateway (listener, hostname, TLS)
      → HTTPRoute (paths, backends) → ClusterIP Service
      → Cilium eBPF service map → Pod (any node)
```

Two layers with distinct responsibilities:

> **Traefik gets a request into Kubernetes. Cilium moves it inside Kubernetes.**

### 5.2 Cross-node pod to pod

```text
Pod A 10.42.0.25 → Cilium eBPF → Linux route 10.42.4.0/22 via 10.10.2.12
                 → eth2 → pod fabric (L2) → eth2 on the peer
                 → Cilium eBPF → Pod B 10.42.4.30
```

The IP packet is never modified. Source and destination are the same at every
hop, and the full 1400-byte MTU is available to the workload.

### 5.3 ClusterIP to backend

```text
connect(10.43.5.20:80)
  → eBPF socket hook intercepts the syscall
  → eBPF service map, O(1):  {10.43.5.20, TCP, 80} → backend list
  → backend selected, destination rewritten in place
  → local delivery, or across the pod fabric if remote
```

No `KUBE-SERVICES`, `KUBE-SVC-*` or `KUBE-SEP-*` chains are consulted, because
kube-proxy is not running.

### 5.4 Operator to a private service

Covered in [section 9](#9-private-administrative-access).

> Full detail: **[docs/traffic-flows.md](docs/traffic-flows.md)** — four packet
> paths hop by hop, plus a table for distinguishing failures that present
> identically.

---

## 6. Public application edge

### 6.1 Gateway API instead of Ingress

![Ingress vs Gateway API](docs/assets/diagrams/article/10-ingress-vs-gateway-api.png)

A traditional `Ingress` object mixes the hostname, the TLS certificate, the
accepted paths and the backend service into one resource. That works when one
team owns both the cluster and the application. It stops working when the
cluster is a platform, because there is no seam between platform-owned and
tenant-owned concerns.

Gateway API splits the same functionality across three resources with three
owners:

```text
Cluster operator  →  GatewayClass   which controller implements Gateways
Platform          →  Gateway        listeners, hostnames, TLS, allowed namespaces
Tenant            →  HTTPRoute      paths, headers, backend services
```

A tenant can change where their own traffic goes without being able to redefine
the public listener or the TLS configuration.

**Gateway API is the only routing model in the cluster.** Traefik's own CRD
provider and the Ingress provider are both disabled, so there is one answer to
"how does traffic reach this application" and one place to audit.

### 6.2 Traefik as a host-network DaemonSet

The load balancer already forwards ports 80 and 443 to every node, so Traefik
runs as a DaemonSet with `hostNetwork: true` and binds the nodes' real ports.
No Service in front, no NodePort layer:

```text
LB → node:443 → Traefik            instead of
LB → node:32xxx → Service → Traefik
```

Every load-balancer backend therefore has a local proxy. The tradeoff is that
ports 80 and 443 belong to Traefik on every node — which is why RKE2's bundled
ingress controller is disabled.

### 6.3 Binding privileged ports without running as root

![Traefik port binding](docs/assets/diagrams/article/11-traefik-port-binding.png)

Ports below 1024 need `CAP_NET_BIND_SERVICE`, and the capability must be on the
binary itself. The image filesystem is read-only, so an init container copies
the binary into a writable volume, a second applies `setcap`, and the main
container runs unprivileged as UID 65532.

`allowPrivilegeEscalation: true` is required — not to gain privilege, but
because `no_new_privs` would otherwise stop the file capability taking effect
at exec. All other capabilities are dropped.

### 6.4 Health checks are TCP, not HTTP

Traefik routes by hostname. An HTTP probe for `/` carrying whatever `Host`
header the load balancer chose can correctly return `404` from a completely
healthy proxy — and the load balancer reads that as a dead backend.

The question a health check should answer here is "is something accepting
connections on this port", and TCP answers exactly that.

![Load balancer services](docs/assets/diagrams/article/04-load-balancer-services.png)

The load balancer exposes four TCP services: `6443` for the Kubernetes API,
`9345` for RKE2 node registration, and `80`/`443` for application traffic.
Port 9345 through the load balancer is what makes node registration
independent of any single control-plane member.

![Private network subnets](docs/assets/diagrams/article/05-private-network-subnets.png)

---

## 7. Automated TLS

![Automatic TLS flow](docs/assets/diagrams/article/12-automatic-tls-flow.png)

cert-manager issues and renews every certificate through an ACME HTTP-01 solver
that uses Gateway API:

```text
Certificate created
  → cert-manager creates an ACME Order and Challenge
  → cert-manager creates a temporary HTTPRoute on the Gateway's http listener
  → the challenge token becomes reachable through the same public edge
  → certificate issued → TLS Secret written → temporary route removed
```

Two details make this work.

**The naming contract.** A shared `ClusterIssuer` attaches its solver route to
a `Gateway` in the requesting namespace, so it must know that Gateway's name
and listener name in advance. Every tenant Gateway is therefore named
`platform-gateway` with a listener named `http`.

**The bootstrap loop.** The HTTPS listener cannot initialise without the TLS
Secret; the Secret does not exist until validation succeeds; validation needs a
route attached to a Gateway that has not initialised. Broken with:

```yaml
metadata:
  annotations:
    cert-manager.io/issue-temporary-certificate: "true"
```

which creates a placeholder immediately so the listener comes up, the challenge
route attaches, and the real certificate replaces the placeholder.

Staging before production, always — production ACME rate limits mean a routing
mistake against production turns one problem into two.

![Gateway and TLS flow](docs/assets/diagrams/rendered/gateway-tls-flow.svg)

---

## 8. Persistent storage

![Longhorn volume placement](docs/assets/diagrams/article/14-longhorn-volume-placement.png)

### 8.1 A dedicated disk per node

Each node has a second disk mounted at `/var/lib/longhorn`, by filesystem UUID
with `noatime`.

If a workload fills its volume and that volume lives on `/`, the kubelet's
working directories fill, the container runtime cannot write, and a node that
is also an etcd member and API server starts failing. One application's storage
problem becomes a control-plane outage. A separate device makes a full disk a
storage error, which is what it is.

### 8.2 Two replicas, not three

| | 2 replicas | 3 replicas |
| --- | --- | --- |
| Raw capacity per logical GB | 2× | 3× |
| Write amplification | 2 copies | 3 copies |
| Survives one node loss | Yes | Yes |
| Survives two node losses | No | Storage might — but etcd quorum is already gone |

On a three-node cluster, losing two nodes means the control plane has lost
quorum: nothing schedules, nothing attaches, the platform is not serving. Data
surviving that event does not make the platform available. The third replica
costs 50% more capacity and a third of every write to buy durability in a state
where the system is down.

> The correct replica count is not the largest available. It is the number that
> matches the failure the rest of the system can still survive.

### 8.3 The StorageClass

```yaml
provisioner: driver.longhorn.io
allowVolumeExpansion: true
reclaimPolicy: Retain
parameters:
  numberOfReplicas: "2"
  dataLocality: "best-effort"
  replicaAutoBalance: "best-effort"
  fsType: "ext4"
```

Being the default is the point: a workload asks for `storage: 10Gi` and does
not need to know what implements it. Same contract a managed cloud Kubernetes
offers, on owned hardware.

`Retain` means deleting a PVC releases the volume but does not erase the data.
The cost is that released volumes accumulate and reclaiming capacity is a
deliberate action — that manual step is the safety property being paid for.

### 8.4 Replication rides the pod fabric

Longhorn replicates using the Kubernetes node addresses, which sit on the pod
fabric. A rebuild can saturate a link for a long time, and it does so without
touching etcd. A networking decision from the substrate layer still paying off
several layers up.

### 8.5 Persistence is not backup

Two replicas across two failure domains is a high-availability property. It
protects against **hardware failure** and nothing else — not corruption, not
ransomware, not accidental mass deletion, not site loss. A corrupt write is
replicated faithfully to both copies.

![Storage and failure domains](docs/assets/diagrams/rendered/storage-failure-domains.svg)

> Full detail: **[docs/storage-design.md](docs/storage-design.md)** — disks,
> replica placement, `Retain`, expansion, and the distinction between
> persistence and backup.

---

## 9. Private administrative access

![Private access](docs/assets/diagrams/article/15-private-access.png)

The Longhorn UI makes the general problem concrete. It works perfectly as a
ClusterIP Service. Reaching it means either `kubectl port-forward` — fine once,
not an access model — or publishing it through Traefik, which turns an
administrative surface into an internet-facing one.

Neither scales, and the list of internal services only grows: storage UI, flow
observability, database consoles, operator dashboards, internal APIs.

**The answer is one mesh peer running as a pod inside the cluster**,
advertising the whole pod and Service CIDRs to a private overlay. Authorised
devices get a route to `10.42.0.0/16` and `10.43.0.0/16`, and internal services
stay ordinary ClusterIP Services with no `Gateway`, no `HTTPRoute` and no
public hostname.

The property that makes it scale: **adding an internal service requires no
access-path work.** The route to the network it lives on already exists.

The property that makes it safe: from the internet there is no route at all.
The boundary is the absence of a path, not a rule that could be misconfigured.

Two pod settings do the actual work:

- `net.ipv4.ip_forward=1` — the pod receives packets addressed to *other*
  destinations and must forward them. Without it the packet arrives and stops.
- `NET_ADMIN` — the peer creates and manages its interface and routes inside
  the pod network namespace.

Masquerading is required for the return path: without it a backend pod receives
a packet from a mesh address and has no route to reply, because nothing in the
cluster routing table knows the mesh address space.

![Private administrative access](docs/assets/diagrams/rendered/private-access.svg)

---

## 10. Multi-tenancy boundaries

![RBAC vs admission policy](docs/assets/diagrams/article/13-rbac-vs-admission-policy.png)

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

### The boundary RBAC cannot express

RBAC authorises **verbs on resource kinds**:

> this subject may `create` `gateways` in namespace `tenant-a`

It cannot express:

> this subject may only create Gateways for hostnames it owns

The hostname is a *field inside the object*, and Kubernetes authorisation
operates on the API call, not on field values. Closing that gap requires
admission control backed by authoritative tenant-to-domain records.

This is named rather than buried: a platform that looks multi-tenant but
enforces tenancy by operator discipline should say so.

---

## 11. Failure model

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
decisions made elsewhere in this document:

**Pod fabric loss** is the failure mode created by choosing native routing.
Cross-node pod traffic stops and there is no overlay to fall back on. The
control plane is unaffected and same-node traffic continues, so the cluster
looks healthy in `kubectl get nodes` while Services intermittently fail
depending on which endpoint eBPF selects.

**Two-node loss** is the design limit of a three-node cluster, and it is the
reason the storage layer uses two replicas rather than three.

> Full detail: **[docs/failure-model.md](docs/failure-model.md)** — each
> scenario with expected effect, what continues, what fails and mitigations in
> place.

---

## 12. Security model

### 12.1 Trust boundaries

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

### 12.2 What is enforced

| Control | Effect |
| --- | --- |
| Hostname routing | A request only reaches a backend if `Host`/SNI matches a declared listener |
| TLS per hostname | Certificates issued and renewed automatically, referenced by Secret |
| `allowedRoutes … from: Same` | A route cannot attach to another namespace's Gateway |
| Gateway API only | One way to publish a route, one place to audit |
| Traefik unprivileged | UID 65532, all capabilities dropped except `NET_BIND_SERVICE`, `seccompProfile: RuntimeDefault` |
| Namespace-scoped tenant Role | No cluster-wide rights; ACME objects read-only |
| Administrative services unrouted | No Gateway, no HTTPRoute, no public hostname |
| Secrets outside version control | Cluster token, mesh enrolment key and ACME account material live in a vault |

### 12.3 The pod fabric firewall rule

With an overlay you can filter narrowly, because all pod traffic is inside one
UDP port. With native routing the packets are the workloads' own traffic, in
whatever protocol they use. The security model for that interface is therefore
**restrict by address, not by port**: only the three node addresses belong on
that network, and between them all IP traffic must pass.

> Full detail: **[docs/security-model.md](docs/security-model.md)** — trust
> boundaries, control-plane exposure, secrets, namespace boundaries, storage
> risks, supply chain and known limitations.

---

## 13. Component baseline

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

eBPF kube-proxy replacement requires Linux kernel 5.8 or newer — a precondition
to verify rather than assume, because the failure appears at cluster bootstrap.

---

## 14. Verification

The principle throughout: **assert the property, not its proxy.**

| Weak assertion | What it proves | Strong assertion |
| --- | --- | --- |
| Traefik pod is `Running` | The scheduler was satisfied | `ss -lntp` shows the host bound on :80 and :443 |
| PVC is `Bound` | Provisioning worked | Write, delete the pod, read the same bytes from its replacement |
| Helm release is `deployed` | The chart applied | Read the setting back from the cluster |
| Node is `Ready` | The kubelet is talking | `INTERNAL-IP` is on the pod fabric |

### Network substrate

```bash
ip -br addr && ip route
ping -M do -s 1372 <peer-pod-fabric-address>    # 1400-byte path, no fragmentation
curl -k https://<lb-private>:6443/readyz         # before installing the CNI
```

### Cilium datapath

```bash
kubectl get nodes -o wide                        # INTERNAL-IP on the pod fabric
kubectl -n kube-system get pods | grep -i kube-proxy   # expect: no output
kubectl -n kube-system exec ds/cilium -- cilium status --verbose
ip route | grep 10.42                            # remote pod CIDRs via eth2
tcpdump -ni eth2 net 10.42.0.0/16                # real pod IPs, no VXLAN header
```

The `tcpdump` is the decisive test: real pod source and destination addresses
on the wire mean the datapath is the one that was designed.

### Services and DNS

```bash
kubectl run curl-test --rm -it --image=curlimages/curl --restart=Never -- \
  curl -I http://<service>.<namespace>.svc.cluster.local
```

One `200` exercises CoreDNS, Service allocation, eBPF forwarding, endpoint
selection and — if the backend is remote — cross-node native routing.

### Edge and TLS

```bash
ss -lntp | egrep ':80|:443'                      # the host port is actually bound
kubectl auth can-i get endpointslices.discovery.k8s.io \
  --as system:serviceaccount:traefik-system:traefik
curl -i --resolve app.example.com:80:<lb-ip> \
  "http://app.example.com/.well-known/acme-challenge/<token>"
curl -kI --resolve app.example.com:443:<lb-ip> https://app.example.com/
```

### Storage

```bash
kubectl -n longhorn-system get nodes.longhorn.io
kubectl -n longhorn-system get settings.longhorn.io default-replica-count
kubectl get storageclass -o wide
# persistence: write from a pod, delete it, read from its replacement
kubectl -n <ns> exec "$POD" -- tail -20 /data/test.txt
kubectl -n <ns> delete pod "$POD"
kubectl -n <ns> exec "$NEW_POD" -- tail -20 /data/test.txt
```

The second habit worth extracting: **read state back from the system**, not
from the file that requested it. A values file records what was asked for;
`kubectl get settings.longhorn.io` records what was accepted.

### Debugging discoveries

Failures where the symptom pointed at the wrong layer:

| Symptom | Actual cause |
| --- | --- |
| Load balancer reports port 80 unhealthy, Traefik is fine | HTTP health check against hostname-based routing returns a legitimate `404` |
| Traefik `Running` but nothing listening on :80 | The `setcap` capability chain, broken at one of five links |
| Gateway never becomes ready | Missing TLS Secret — a bootstrap ordering problem, not a misconfiguration |
| Longhorn components stay `Pending` | One sub-component missing a control-plane toleration |
| Cilium cannot reach the API | The endpoint it bootstraps against was never verified |
| Mesh route exists, destination times out | Three different causes, indistinguishable without a capture at the router |

That last one is worth the technique: attaching a debug container to the router
pod's own network namespace converts "the private network is broken" into a
question with three distinguishable answers.

```bash
kubectl -n netbird debug -it pod/$NBPOD \
  --image=nicolaka/netshoot --target=netbird -- bash
# no packets → mesh policy · packets in, none out → forwarding
# packets out, no reply → masquerade or return route
```

> Full narrative: **[docs/case-study.md](docs/case-study.md)** — constraints,
> the decisions that were load-bearing, validation performed, tradeoffs and
> known risks.

---

## 15. Repository layout

```text
├── README.md                  this document
├── config/
│   ├── README.md              configuration rules and conventions
│   └── examples/lab.yaml      the platform configuration contract
├── docs/
│   ├── architecture.md        topology, failure domains, layers, boundaries
│   ├── network-design.md      segmentation, MTU, identity, native routing, eBPF
│   ├── traffic-flows.md       four packet paths, hop by hop
│   ├── storage-design.md      disks, replicas, Retain, persistence vs backup
│   ├── failure-model.md       ten scenarios with effects and mitigations
│   ├── security-model.md      trust boundaries, controls, limitations
│   ├── case-study.md          engineering narrative and debugging discoveries
│   ├── articles.md            the published write-up this reconstructs
│   ├── adr/                   eight architecture decision records
│   └── assets/
│       ├── logos/             component logos used in this document
│       └── diagrams/
│           ├── article/       figures from the published articles
│           ├── sources/       D2 diagram sources
│           └── rendered/      committed SVG renders
├── scripts/
│   └── check-public-safety.sh publication safety scan
├── .github/workflows/         documentation and secret-scanning CI
├── Makefile                   check, lint, links, diagrams, safety
└── SECURITY.md CONTRIBUTING.md LICENSE
```

### Configuration contract

[`config/examples/lab.yaml`](config/examples/lab.yaml) is the single
machine-readable expression of an environment: three failure domains, three
network roles, MTUs, CIDRs, node identities, load-balancer services and every
platform component setting, fully commented.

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

### Working with the repository

```bash
make check          # markdown lint, internal links, structure, safety scan
make diagrams       # re-render D2 sources to SVG
make publish-check  # full pre-publication audit
```

---

## 16. Architecture decisions

Each record states the situation that forced the decision, what was chosen,
what was rejected and why, and what the choice costs to operate.

| # | Decision | Turns on |
| --- | --- | --- |
| [0001](docs/adr/0001-compact-three-node-topology.md) | Compact three-node topology | Three machines is the minimum for etcd fault tolerance and the maximum available |
| [0002](docs/adr/0002-separate-control-and-pod-networks.md) | Separate control and pod networks | etcd is latency-sensitive; pod traffic is bursty; sharing a wire couples them |
| [0003](docs/adr/0003-cilium-native-routing.md) | Cilium native routing instead of an overlay | The nodes already share L2 adjacency |
| [0004](docs/adr/0004-cilium-kube-proxy-replacement.md) | Cilium eBPF kube-proxy replacement | O(1) service lookup, and one networking system instead of two |
| [0005](docs/adr/0005-gateway-api.md) | Gateway API instead of Ingress | Ingress has no seam between platform-owned and tenant-owned concerns |
| [0006](docs/adr/0006-traefik-host-network.md) | Traefik as a host-network DaemonSet | The load balancer already forwards the standard ports to every node |
| [0007](docs/adr/0007-longhorn-replication.md) | Longhorn replication and storage policy | The replica count should match the failure the system can survive |
| [0008](docs/adr/0008-private-administrative-access.md) | Private administrative access | Adding an internal service should not mean adding an access path |

0001 and 0002 are load-bearing: change either and most of the rest has to be
reconsidered rather than adjusted.

---

## 17. References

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
| [Configuration contract](config/README.md) | Environment schema and conventions |
| [Diagrams](docs/assets/diagrams/README.md) | Diagram sources, rendering and content rules |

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
hardware. This repository is the reference write-up of that work.

The prose, the configuration contract and the D2 diagrams use a synthetic
example topology — `example.com`, `host-01`–`host-03`, `rke2-cp-01`–`rke2-cp-03`,
and addresses from RFC 1918 and the RFC 5737 documentation ranges. The figures
under [`docs/assets/diagrams/article/`](docs/assets/diagrams/article) are
reproduced from the published articles as they appear there, and some of them
show the original lab's private VLAN IDs and RFC 1918 addressing.

No credentials, tokens or key material appear anywhere in this repository, and
nothing here connects to a running system.
[`scripts/check-public-safety.sh`](scripts/check-public-safety.sh) and Gitleaks
enforce that on every push.

Adapt this to your own environment, failure model and security requirements
before running it.

## License

[MIT](LICENSE) © 2026 Ahmed Maher.
