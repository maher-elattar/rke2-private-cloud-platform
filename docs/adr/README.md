# Architecture decision records

Each record captures one decision: the situation that forced it, what was
chosen, what was rejected and why, and what the choice costs to live with.

They are written so that someone can disagree with a decision on its merits —
which means the alternatives are argued rather than dismissed, and the
consequences include the ones that are inconvenient.

All eight decisions below were made and implemented in the source
environment. Nothing here is retrospective justification for a choice made
elsewhere.

## Records

| # | Decision | Turns on |
| --- | --- | --- |
| [0001](0001-compact-three-node-topology.md) | Compact three-node topology | Three machines is the minimum for etcd fault tolerance, and the maximum available |
| [0002](0002-separate-control-and-pod-networks.md) | Separate control and pod networks | etcd is latency-sensitive; pod traffic is bursty; sharing a wire couples them |
| [0003](0003-cilium-native-routing.md) | Cilium native routing instead of an overlay | The nodes already share L2 adjacency, so an overlay solves a problem this underlay does not have |
| [0004](0004-cilium-kube-proxy-replacement.md) | Cilium eBPF kube-proxy replacement | O(1) service lookup, and one networking system instead of two |
| [0005](0005-gateway-api.md) | Gateway API instead of Ingress | Ingress has no seam between platform-owned and tenant-owned concerns |
| [0006](0006-traefik-host-network.md) | Traefik as a host-network DaemonSet | The external load balancer already forwards the standard ports to every node |
| [0007](0007-longhorn-replication.md) | Longhorn replication and storage policy | The replica count should match the failure the rest of the system can survive |
| [0008](0008-private-administrative-access.md) | Private administrative access | Adding an internal service should not mean adding an access path |

## Reading order

The decisions build on each other. In dependency order:

```text
0001  three failure domains
  ↓
0002  three network roles, two node identities
  ↓
0003  native routing (possible because of 0002's L2 pod fabric)
  ↓
0004  kube-proxy replacement (same CNI as 0003)
  ↓
0005  Gateway API      0007  storage       0008  private access
  ↓                      ↑                   ↑
0006  Traefik on host    inherits 0001's     complements 0005 —
      network                quorum limit    what is deliberately not published
      and 0002's fabric
```

0001 and 0002 are the load-bearing ones. Change either and most of the rest
has to be reconsidered rather than adjusted.

## Format

```text
# Title
Status                — Proposed / Accepted / Superseded, and where implemented
Context               — the situation and constraints that forced a choice
Decision              — what was chosen, concretely
Alternatives considered — what else was viable, and why it lost
Consequences          — what was gained and what it costs
Operational implications — what an operator must know or do as a result
```

The last section is the one most often missing from ADRs and the one most
often needed. A decision that nobody knows how to operate is a decision that
gets quietly reversed.

## Adding a record

- Number sequentially; do not reuse numbers.
- Never edit an accepted record to reflect a change of mind. Write a new
  record that supersedes it, and mark the original `Superseded by ADR-NNNN`.
  The record of what was believed at the time is the point.
- If a decision has no real alternative, it is probably a constraint rather
  than a decision, and belongs in [architecture.md](../architecture.md).
