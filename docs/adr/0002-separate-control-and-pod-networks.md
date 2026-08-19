# ADR-0002 — Separate control and pod networks

## Status

Accepted. Implemented in the source environment.

## Context

Each Kubernetes node needed three kinds of connectivity:

1. Outbound internet — image pulls, package updates, external API calls.
2. Cluster control — API server, RKE2 supervisor, etcd replication, kubelet,
   and ingress traffic arriving from the external load balancer.
3. Node-to-node data — pod traffic and, later, storage replication.

These have incompatible characteristics.

Control-plane traffic is low bandwidth and highly latency-sensitive. etcd
members exchange heartbeats continuously and replicate every write; the API
server, kubelets and the supervisor all depend on that path staying
responsive.

Pod and storage traffic is bursty, high-volume and unpredictable. A data
migration, a backup, or a Longhorn replica rebuild can saturate a link for
minutes.

Sharing one interface makes a specific failure mode available: a workload
saturates the link, etcd heartbeats are delayed, Raft triggers a leader
election, and the cluster experiences an election storm. That presents as
general instability — API latency, controller thrash, nodes flapping — and
tracing it back to "a batch job was copying data" is expensive.

The physical environment offered VLAN-backed private Layer 2 fabrics between
the hosts, so multiple isolated segments were available at no additional cost.

## Decision

**Give each node three interfaces, each carrying exactly one traffic class,
and split the node's Kubernetes identity across two of them.**

| Interface | Role | MTU | Default route |
| --- | --- | --- | --- |
| `eth0` | NAT egress | 1500 | Yes |
| `eth1` | Control fabric | 1400 | No |
| `eth2` | Pod fabric | 1400 | No |

The identity split is what makes the separation real:

```yaml
node-ip: 10.10.2.11             # pod fabric — Kubernetes InternalIP
advertise-address: 10.10.1.11   # control fabric — API server address
```

`node-ip` becomes the node's `InternalIP`, which Cilium uses as the next hop
for remote pod CIDRs and Longhorn uses for replica traffic — so data flows on
the data path. `advertise-address` is what the API server tells clients to
use, and it sits on the control fabric where the load balancer is attached.

The pod fabric deliberately has **no gateway**; it is a node-to-node segment.
The control fabric has one, used solely to reach the load balancer's private
address via an explicit static route.

## Alternatives considered

**One network for everything.** Simplest to build and to explain. Rejected:
it makes the etcd-starvation failure mode available by construction, offers no
network-level isolation, and makes traffic attribution harder during an
incident.

**Two networks — control plus a combined pod/egress network.** Fewer
interfaces. Rejected: internet egress and inter-node pod traffic have
different MTUs (1500 vs 1400) and different security postures. Egress must
reach arbitrary external hosts; the pod fabric must reach only three known
addresses. Combining them means the more permissive requirement wins.

**One network with QoS / traffic shaping.** Achieves prioritisation without
extra interfaces. Rejected: it converts a topology property into a
configuration that must be maintained, verified after every change, and
correctly understood by whoever touches it next. Physical separation is
self-evident in a way a `tc` rule is not.

**Same interface for `node-ip` and `advertise-address`.** Would have halved
the identity configuration. Rejected: this is the decision that would have
made everything else cosmetic. The interfaces would exist and one of them
would carry nothing.

## Consequences

**Gained**

- Application traffic cannot degrade etcd replication or the API server.
- Each interface has one job, so traffic classification during an incident is
  immediate: pod traffic on `eth2`, control traffic on `eth1`.
- Firewalling is simple because each fabric has one coherent rule — the
  control fabric restricts by port, the pod fabric restricts by address.
- Storage replication inherited the benefit for free. Longhorn replicates
  using node addresses, which are on the pod fabric, so rebuild traffic
  automatically avoids the control path. A substrate decision still paying off
  several layers up.
- The network roles exist *before* Kubernetes. Neither RKE2 nor Cilium creates
  these segments — Kubernetes inherits a topology that already has a distinct
  control path and data path, which makes the later CNI configuration a
  description of reality rather than an imposition on a flat network.

**Cost**

- Three interfaces, two VLANs and three bridges per node to configure and keep
  consistent. More to get wrong at build time and more to keep correct.
- Two settings (`node-ip`, `advertise-address`) that must stay correct
  together. Getting one wrong silently collapses the design — the cluster
  works, and the second fabric quietly carries nothing.
- MTU must be identical at four layers: hypervisor VLAN sub-interface,
  hypervisor bridge, guest interface, and Cilium. A single missed hop produces
  silent large-packet loss that presents as an application fault.
- Two additional L2 segments, each a potential failure domain. See
  [failure-model.md](../failure-model.md).

## Operational implications

- **The verification command is `kubectl get nodes -o wide`.** If the
  `INTERNAL-IP` column does not show pod-fabric addresses, the separation is
  not in effect regardless of what the config file says.
- **Test the MTU path directly** before testing anything above the network
  layer: `ping -M do -s 1372 <peer-pod-fabric-address>`.
- **The pod fabric needs monitoring it does not have.** Native routing
  ([ADR-0003](0003-cilium-native-routing.md)) makes cross-node pod traffic
  depend on this segment, and there is currently no probe on inter-node
  reachability — so the first signal is intermittent application errors.
- **Firewall the pod fabric by address, not by port.** With native routing the
  packets are the workloads' own traffic in whatever protocol they use, so
  there is no single port to permit. Only the three node addresses belong on
  that network, and between them all IP traffic must pass.
- **A new node means three interfaces, two VLAN attachments, one static route
  and two identity settings.** This is exactly the kind of repeated,
  error-prone work that belongs in configuration management rather than in a
  checklist.
