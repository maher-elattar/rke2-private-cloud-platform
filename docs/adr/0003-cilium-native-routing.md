# ADR-0003 — Cilium native routing instead of an overlay

## Status

Accepted. Implemented and validated in the source environment.

## Context

RKE2 was bootstrapped with `cni: none`, leaving pod networking to be chosen
deliberately. The question was how pod traffic should cross between nodes.

The relevant property of the environment: all three nodes share a single
Layer 2 segment — the pod fabric ([ADR-0002](0002-separate-control-and-pod-networks.md)).
They have direct L2 adjacency, and each node's `node-ip` is directly
reachable from every other node.

Overlays exist to carry pod traffic across a network that cannot route pod
IPs — nodes in different subnets, different data centres, or an underlay the
operator does not control. VXLAN wraps each packet in outer Ethernet, IP, UDP
and VXLAN headers so the underlay only ever sees node-to-node traffic.

That is a real problem with a good solution. It is not this network's problem.

Cilium was selected as the CNI for reasons independent of routing mode: it
supports full eBPF kube-proxy replacement ([ADR-0004](0004-cilium-kube-proxy-replacement.md)),
it is a first-class supported option in RKE2, it includes Hubble for flow
visibility without sidecars, and it is a CNCF graduated project. It supports
both native routing and encapsulation, so the routing mode remained a separate
decision.

## Decision

**Configure Cilium in native routing mode with no encapsulation.**

```yaml
routingMode: native
autoDirectNodeRoutes: true
ipv4NativeRoutingCIDR: "10.42.0.0/16"
nodePort:
  directRoutingDevice: eth2
MTU: 1400
ipam:
  mode: cluster-pool
  operator:
    clusterPoolIPv4PodCIDRList: ["10.42.0.0/16"]
    clusterPoolIPv4MaskSize: 22
```

Each node becomes a router for its own `/22` slice of the pod CIDR.
`autoDirectNodeRoutes` installs ordinary Linux routes on every node pointing
at its peers:

```text
10.42.0.0/22    (direct)      cilium_host
10.42.4.0/22    10.10.2.12    eth2
10.42.8.0/22    10.10.2.13    eth2
```

`ipv4NativeRoutingCIDR` suppresses masquerading for pod-to-pod traffic, so a
receiving pod sees the real source pod address. `directRoutingDevice: eth2`
keeps that traffic on the pod fabric rather than following the default route
out through the egress interface. `MTU: 1400` inherits the fabric's
constraint — it is not a Cilium tuning value.

## Alternatives considered

**VXLAN encapsulation.** Cilium's default and the most portable choice.
Rejected here:

| | VXLAN | Native routing |
| --- | --- | --- |
| Overhead per cross-node packet | ~50 bytes | 0 |
| Effective pod MTU on a 1400-byte fabric | ~1350 | 1400 |
| CPU | Encapsulate on send, decapsulate on receive | None beyond routing |
| State | Tunnel endpoints, VTEP tables | Linux routes |
| `tcpdump` output | Outer headers, real traffic nested | Real pod IPs |
| Underlay requirement | Any routable IP network | L2 adjacency |

Roughly a 3.5% bandwidth tax and per-packet CPU, to solve a problem this
underlay does not have.

**Geneve.** Same tradeoff as VXLAN with a more extensible header. Same
rejection.

**BGP-based routing.** Cilium can peer with the underlay and advertise pod
CIDRs. Appropriate when nodes span L3 boundaries and the operator controls the
routers. Rejected: it requires BGP infrastructure and configuration that does
not exist here, to reach the same outcome that three static-equivalent routes
already achieve on a shared segment.

**A different CNI (Flannel, Calico, Canal).** Flannel and Canal are
overlay-oriented and have no full kube-proxy replacement. Calico supports
native routing but its eBPF datapath was less mature for this use, and its
kube-proxy replacement less complete. Cilium's eBPF datapath was built on eBPF
from the start rather than added later.

## Consequences

**Gained**

- Full 1400-byte MTU available to pods. No tunnel tax.
- No encapsulation or decapsulation CPU on any cross-node packet.
- No tunnel state to maintain, diverge or debug.
- Packet captures are legible. `tcpdump -ni eth2 net 10.42.0.0/16` shows real
  pod source and destination addresses directly. This turned out to be as
  valuable operationally as the performance benefit was on paper.
- Pods see real peer addresses, because pod-to-pod traffic is not masqueraded.
- Fewer distinct concepts: routing is routing, and `ip route` explains it.

**Cost**

- **A hard dependency on L2 adjacency.** `autoDirectNodeRoutes` installs
  next-hop routes, and a next hop only resolves if it is directly reachable.
  Lose the pod fabric and there is no overlay to fall back on. This is
  scenario 5 in [failure-model.md](../failure-model.md) and is the most
  significant risk the design accepts.
- **Not portable to a different topology.** Nodes behind separate L3
  boundaries, or in different sites, require encapsulation. This choice would
  have to be revisited, not merely re-tuned.
- **The underlay must carry pod CIDRs.** Any firewall on the pod fabric must
  permit all IP traffic between node addresses, since the packets are the
  workloads' own traffic in whatever protocol they use — there is no single
  UDP port to permit as there would be with VXLAN.
- **MTU consistency becomes load-bearing.** With an overlay, a mismatch is
  partly absorbed by the tunnel's own MTU accounting. Here, one inconsistent
  hop silently drops large packets and the symptom appears at the application
  layer.

## Operational implications

- **Verification is direct.** Confirm remote pod CIDRs appear as routes on the
  pod interface:

  ```bash
  ip route | grep 10.42     # expect: via 10.10.2.x dev eth2
  ```

  and confirm the wire carries unencapsulated packets:

  ```bash
  tcpdump -ni eth2 net 10.42.0.0/16
  ```

  Real pod IPs in the capture is the decisive test that the intended datapath
  is in use.

- **Test the MTU path before testing applications:**
  `ping -M do -s 1372 <peer>`. An MTU fault here presents as an application
  hang, not as a network error.

- **Monitor pod-fabric inter-node reachability.** This is the dependency the
  decision creates and it is currently unmonitored. It should be a probe with
  an alert, not something discovered through intermittent request failures.

- **Revisit this ADR if the topology changes.** Adding a node outside the L2
  segment, splitting across sites, or moving to a provider without private L2
  invalidates the premise. The decision is correct for this underlay, not
  universally.
