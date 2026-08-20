# Network design

Three network roles, two node identities, one MTU, and a pod datapath with no
encapsulation. This document explains each choice and what it costs.

All addresses are synthetic; see [`config/examples/lab.yaml`](../config/examples/lab.yaml).

<!-- diagram:network-routing -->

```mermaid
flowchart TB
  subgraph crossNode["Cross-node pod to pod · native routing"]
    direction TB
    a1["Pod A on rke2-cp-01<br/>10.42.0.25"]
    a2["Cilium eBPF datapath<br/>policy and identity<br/>no encapsulation"]
    a3["Linux routing table<br/>10.42.4.0/22 via 10.10.2.12 dev eth2<br/>installed by autoDirectNodeRoutes"]
    a4["eth2 · pod fabric · MTU 1400<br/>the original IP packet, unchanged"]
    a5["Cilium eBPF on rke2-cp-02<br/>destination is a local endpoint"]
    a6["Pod B on rke2-cp-02<br/>10.42.4.30"]
    a1 --> a2 --> a3 --> a4 --> a5 --> a6
    na["Absent by design<br/>no VXLAN or Geneve header<br/>no tunnel endpoint state<br/>no encapsulation MTU tax"]
  end

  subgraph clusterIP["ClusterIP to backend · eBPF service forwarding"]
    direction TB
    b1["Client pod<br/>connect() to 10.43.5.20:80"]
    b2["eBPF socket hook<br/>intercepts before the<br/>packet is built"]
    b3["eBPF service map · O(1) lookup<br/>key 10.43.5.20 TCP 80<br/>value 10.42.0.50 · 10.42.4.30"]
    b4["Backend selected<br/>destination rewritten in place"]
    b5["Local delivery, or the<br/>path on the left if remote"]
    b6["Backend pod<br/>10.42.4.30:8080"]
    b1 --> b2 --> b3 --> b4 --> b5 --> b6
    nb["Absent by design<br/>no KUBE-SERVICES, KUBE-SVC<br/>or KUBE-SEP chains<br/>no linear traversal per connection"]
  end

  classDef podStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef kernStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  classDef wireStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  classDef negStyle fill:#fbeceb,stroke:#a4443c,stroke-width:2px,color:#3d1512
  class a1,a6,b1,b6 podStyle
  class a2,a5,b2,b3,b4 kernStyle
  class a3,a4,b5 wireStyle
  class na,nb negStyle

  style crossNode fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
  style clusterIP fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
```

<!-- /diagram:network-routing -->

---

## 1. Segmentation

Every node has three interfaces, and each one carries exactly one class of
traffic.

| Interface | Network | MTU | Carries | Default route |
| --- | --- | --- | --- | --- |
| `eth0` | `192.168.100.0/24` (hypervisor NAT) | 1500 | Image pulls, package updates, outbound calls from pods | Yes |
| `eth1` | `10.10.1.0/24` (control fabric, VLAN 101) | 1400 | API `:6443`, supervisor `:9345`, etcd `:2379-2380`, kubelet `:10250`, ingress `:80/:443` from the edge | No |
| `eth2` | `10.10.2.0/24` (pod fabric, VLAN 102) | 1400 | Pod-to-pod traffic, Cilium health checks, Longhorn replication | No |

The pod fabric deliberately has **no gateway**. It is a node-to-node segment
and nothing on it should be routable elsewhere. The control fabric has a
gateway used for exactly one purpose: reaching the load balancer's private
address, via an explicit static route (`10.10.0.0/16 via 10.10.1.1`). Without
that route the load balancer can reach a node while the node cannot return
traffic over the same private path.

### Why control and pod traffic are separated

The two traffic classes have opposite characteristics.

Control-plane traffic is small and latency-sensitive. etcd members exchange
heartbeats continuously and replicate every write; the API server, kubelets
and the RKE2 supervisor all depend on that path staying responsive.

Pod traffic is bursty, high-volume and unpredictable. A data migration, a
backup job, or a storage rebuild can saturate a link for minutes.

Share one interface and an application workload can delay etcd heartbeats.
Delayed heartbeats trigger leader elections. Leader election storms present as
general cluster instability — API latency, controller thrash, nodes flapping —
which is a genuinely difficult thing to trace back to "a batch job was
copying data".

Separating the paths removes that failure mode from the design instead of
mitigating it afterwards with QoS rules that also have to be maintained and
verified.

There is a second, less obvious benefit: the network roles exist **before**
Kubernetes does. Neither RKE2 nor Cilium creates these segments. Kubernetes
inherits a topology that already has a distinct control path and data path,
which makes the later CNI configuration a description of reality rather than
an attempt to impose structure on a flat network.

See [ADR-0002](adr/0002-separate-control-and-pod-networks.md).

---

## 2. MTU

| Network | MTU |
| --- | --- |
| Egress / NAT | 1500 |
| Control fabric | 1400 |
| Pod fabric | 1400 |

The private fabrics are VLAN-backed, and VLAN tagging plus provider overhead
means the standard 1500-byte Ethernet MTU is not safe to assume. The value
must then be applied consistently at every hop:

```text
hypervisor VLAN sub-interface   MTU 1400
hypervisor bridge               MTU 1400
guest interface (eth1, eth2)    MTU 1400
Cilium                          MTU 1400
```

1400 is not a Cilium tuning parameter. Cilium is inheriting a constraint from
the physical network beneath it, and configuring it any other way would be
stating something untrue about the underlay.

**Why one inconsistent hop is dangerous.** An MTU mismatch does not fail
loudly. Small packets pass. `ping` succeeds. DNS works. TLS handshakes
complete. What breaks is large-payload transfers — a `POST` with a big body,
a database replication stream, an image layer pull — and the symptom presents
as an *application* hang, which sends you looking in the wrong layer entirely.

The direct test:

```bash
# 1372 bytes of ICMP payload + 28 bytes of IP/ICMP headers = 1400 bytes.
# -M do forbids fragmentation, so this fails if any hop is below 1400.
ping -M do -s 1372 10.10.2.12
```

Run it before testing anything above the network layer.

---

## 3. Node identity: two addresses, two jobs

Each node has three addresses, and Kubernetes needs two different answers from
them.

```yaml
# /etc/rancher/rke2/config.yaml on rke2-cp-01
node-ip: 10.10.2.11               # pod fabric — Kubernetes InternalIP
kubelet-arg:
  - "node-ip=10.10.2.11"
advertise-address: 10.10.1.11     # control fabric — API server address
```

| Setting | Interface | Who uses it | Why that interface |
| --- | --- | --- | --- |
| `node-ip` | `eth2` (pod fabric) | Cilium, as the next hop for every remote pod CIDR; Longhorn, for replica traffic | Pod and storage data must flow on the dedicated data path |
| `advertise-address` | `eth1` (control fabric) | API clients, kubelets, the load balancer | Management traffic belongs on the control path, which is where the load balancer is attached |

This split is what makes the segmentation real. Point both at the same
interface and the two fabrics collapse into one logical path — the interfaces
still exist, but nothing meaningful uses the second one.

A useful consequence: `kubectl get nodes -o wide` becomes a verification
command. If the `INTERNAL-IP` column does not show pod-fabric addresses, the
design is not in effect, regardless of what the config file says.

---

## 4. Kubernetes CIDRs

| CIDR | Purpose | Visible on the underlay? |
| --- | --- | --- |
| `10.42.0.0/16` | Pod addresses | **Yes** — as native-routed IP packets on the pod fabric |
| `10.43.0.0/16` | Service virtual IPs | No — resolved entirely in-kernel by Cilium eBPF |
| `10.43.0.10` | Cluster DNS | No — a Service IP like any other |

Neither range overlaps any underlay network. Cilium's cluster-pool IPAM carves
the pod CIDR into a per-node slice with a `/22` mask, giving each node its own
contiguous block:

```text
10.42.0.0/16  Pod CIDR
├── 10.42.0.0/22    owned by rke2-cp-01
├── 10.42.4.0/22    owned by rke2-cp-02
└── 10.42.8.0/22    owned by rke2-cp-03
```

That per-node ownership is the precondition for the routing model below: if
each node owns a contiguous block, "reach that block" is a single route entry
rather than a per-pod lookup.

---

## 5. Native routing

Cilium is configured to route pod traffic without any tunnel.

```yaml
routingMode: native
autoDirectNodeRoutes: true
ipv4NativeRoutingCIDR: "10.42.0.0/16"
nodePort:
  directRoutingDevice: eth2
```

The mental model: **each node is a router for its own pod CIDR, and the pod
fabric is the wire between those routers.**

`autoDirectNodeRoutes` installs the corresponding Linux routes automatically.
On `rke2-cp-01` the result is conceptually:

```text
Destination     Via            Device        Meaning
10.42.0.0/22    (direct)       cilium_host   my pods
10.42.4.0/22    10.10.2.12     eth2          rke2-cp-02's pods
10.42.8.0/22    10.10.2.13     eth2          rke2-cp-03's pods
```

Ordinary routes, in the ordinary routing table, visible to `ip route`.

`ipv4NativeRoutingCIDR` tells Cilium that traffic destined for `10.42.0.0/16`
is pod-to-pod and must not be masqueraded — so a receiving pod sees the real
source pod IP rather than a node address. That matters for anything that
makes decisions based on the peer address, and it is what makes packet
captures on the pod fabric legible.

`directRoutingDevice: eth2` keeps that traffic on the pod fabric rather than
letting it follow the default route out through `eth0`.

### Why this works here, and when it would not

`autoDirectNodeRoutes` requires that every node can reach every other node's
`node-ip` at Layer 2 — a next-hop route only resolves if the next hop is
directly reachable. The pod fabric is exactly that: one L2 segment shared by
all three nodes.

Different topology, different answer. Nodes behind separate L3 boundaries,
nodes in different data centres, or an underlay that will not carry the pod
CIDR all require encapsulation, because the network in between has no way to
deliver a packet addressed to `10.42.4.30`.

See [ADR-0003](adr/0003-cilium-native-routing.md).

---

## 6. Why not VXLAN

VXLAN is a good answer to a problem this underlay does not have.

| | VXLAN | Native routing |
| --- | --- | --- |
| Per-packet overhead | ~50 bytes of outer Ethernet/IP/UDP/VXLAN headers | 0 |
| Effective pod MTU on a 1400-byte fabric | ~1350 | 1400 |
| CPU cost | Encapsulate on send, decapsulate on receive, every cross-node packet | None beyond normal routing |
| State to maintain | Tunnel endpoints, VTEP tables | Linux routes |
| What `tcpdump` shows | Outer headers; real traffic is nested inside | Real pod IPs, directly |
| Underlay requirement | Any routable IP network | L2 adjacency between nodes |

The nodes already share an L2 segment. Building an overlay on top of a network
that already has direct adjacency adds a header tax, a CPU cost and a layer of
indirection during debugging, in exchange for portability that is not needed.

This is not a claim that overlays are wrong. It is a claim that an overlay
solves a problem this particular underlay does not have. Change the underlay
and the answer changes with it.

**The tradeoff being accepted:** native routing makes the pod datapath
dependent on the L2 fabric staying healthy. That dependency is real and is
covered in [failure-model.md](failure-model.md) under *pod-fabric loss*.

---

## 7. kube-proxy replacement

kube-proxy is disabled at the RKE2 level (`disable-kube-proxy: true`) and
Cilium implements Service forwarding with eBPF instead
(`kubeProxyReplacement: true`).

**What kube-proxy does normally.** It programs iptables rules that DNAT a
Service IP to one of its backend pod IPs. With `N` services and `M` endpoints
each, that is a large set of chains, and packets traverse them linearly.
Every change rewrites chains.

**What Cilium does instead.** An eBPF program attached at the socket layer
intercepts the connection before the packet is even constructed, looks the
Service up in an eBPF hash map, selects a backend and writes the real backend
address in place.

| | kube-proxy (iptables) | Cilium eBPF |
| --- | --- | --- |
| Lookup | Linear chain traversal, O(n) | Hash map, O(1) |
| Update cost | Rewrite chain on change | Update one map entry |
| Datapath | Multiple netfilter chains | One eBPF program |
| Inspectability | `iptables -L` output | eBPF maps and Hubble flow records |

Two secondary benefits at this scale matter as much as the performance
argument: there is one networking system to reason about instead of two
independent ones with overlapping responsibilities, and the same system that
forwards traffic also reports on it through Hubble.

**Requirements this creates.** eBPF-based kube-proxy replacement needs a
reasonably modern Linux kernel (5.8 or newer for full functionality; current
Debian and Ubuntu LTS images are well past that). It is worth verifying rather
than assuming, because the failure is at cluster bootstrap.

**The bootstrap ordering problem.** Cilium needs the Kubernetes API before it
starts, but the normal way to reach the API from inside the cluster is the
`kubernetes` Service — and Service forwarding is precisely what Cilium is
about to provide. The dependency is circular:

```text
kube-proxy is disabled
   ↓
Cilium will provide Service forwarding
   ↓
Cilium is not running yet
   ↓
there is no Service forwarding to reach the API with
```

It is broken by pointing Cilium at an endpoint that exists independently of
Kubernetes networking — the load balancer's private address:

```yaml
k8sServiceHost: "10.10.0.10"
k8sServicePort: "6443"
```

That endpoint must be verified reachable **before** installing Cilium, because
otherwise every subsequent symptom looks like a Cilium problem:

```bash
curl -k https://10.10.0.10:6443/readyz     # expect: ok
```

See [ADR-0004](adr/0004-cilium-kube-proxy-replacement.md).

---

## 8. Firewall model

The two fabrics need different rules, and the pod fabric's rule is
counter-intuitive.

**Control fabric** — restrict by port, between the three nodes and the load
balancer:

| Port | Protocol | Service |
| --- | --- | --- |
| 6443 | TCP | Kubernetes API |
| 9345 | TCP | RKE2 supervisor / registration |
| 2379–2380 | TCP | etcd client and peer |
| 10250 | TCP | kubelet |
| 80, 443 | TCP | Ingress, from the load balancer only |
| — | ICMP | Diagnostics, path MTU discovery |

**Pod fabric** — restrict by address, not by port:

| Source | Destination | Allow |
| --- | --- | --- |
| Node pod-fabric address | Other node pod-fabric addresses | All IP traffic |
| Anything else | Any | Deny |

With an overlay you can filter narrowly, because all pod traffic is
encapsulated inside one UDP port. With native routing there is no such
envelope — the packets are the workloads' own traffic, in whatever protocol
and on whatever port the application uses. Filtering by port on this interface
would break pod communication in ways that depend on which application is
running.

The security model for the pod fabric is therefore: **only these three nodes
are on this network, and they may say anything to each other.** Isolation
*within* the pod network is a different mechanism — Kubernetes NetworkPolicy,
enforced by Cilium — and is not implemented. See
[security-model.md](security-model.md).

---

## 9. Tradeoffs and dependencies

| Decision | Gains | Costs |
| --- | --- | --- |
| Three separate networks | Control-plane stability under load; clear traffic classification; simpler firewalling | Three interfaces, two VLANs and three bridges to configure and keep consistent per node |
| Native routing | Full MTU, no encap CPU, readable packet captures, simpler state | Hard dependency on L2 adjacency; cannot span L3 boundaries without redesign |
| kube-proxy replacement | O(1) Service lookup; one networking system; flow visibility | Kernel version requirement; a bootstrap ordering problem that must be solved explicitly |
| Node identity split | Segmentation is actually enforced, not just configured | Two settings that must stay correct together; getting one wrong silently collapses the design |
| MTU 1400 end to end | No fragmentation, no silent large-packet loss | Must be applied at four layers; a single missed hop produces confusing application-level symptoms |
| No gateway on the pod fabric | Pod-fabric traffic cannot leak elsewhere | Nothing except nodes can participate; the mesh router pod reaches services through the cluster network instead |

### The dependency worth naming explicitly

Native routing makes the pod datapath depend on a Layer 2 segment that is,
in most environments, managed infrastructure the operator does not control.
The trade was made knowingly: the fabric is reliable, the alternative costs
bandwidth and CPU on every packet, and a partial mitigation exists in that
same-node pod traffic keeps working when the fabric does not.

What makes the trade defensible is that it is monitorable. Inter-node
reachability on the pod fabric is a directly testable property, and it should
be a monitored one — which is future work, not something the source
implementation had.

---

## 10. Verifying the design is actually in effect

Configuration files describe intent. These commands report what the system
is doing.

```bash
# Node identity is on the pod fabric
kubectl get nodes -o wide                 # INTERNAL-IP must be 10.10.2.x

# kube-proxy really is absent
kubectl -n kube-system get pods | grep -i kube-proxy      # expect: no output

# Cilium's own view of the datapath
kubectl -n kube-system exec ds/cilium -- cilium status --verbose

# Remote pod CIDRs are reachable as ordinary routes over the pod interface
ip route | grep 10.42                     # expect: via 10.10.2.x dev eth2

# The 1400-byte path holds end to end
ping -M do -s 1372 10.10.2.12

# Real pod IPs cross the fabric — no VXLAN outer header
tcpdump -ni eth2 net 10.42.0.0/16
```

The last one is the decisive test. If the capture shows pod source and
destination addresses directly, the datapath is the one that was designed.
