# ADR-0001 — Compact three-node topology

## Status

Accepted. Implemented in the source environment.

## Context

Three physical machines were available. Kubernetes needed to survive the loss
of any one of them.

etcd uses Raft, which requires a majority of members to acknowledge every
write. That fixes the arithmetic:

| Members | Quorum | Tolerated losses |
| --- | --- | --- |
| 1 | 1 | 0 |
| 2 | 2 | 0 |
| 3 | 2 | **1** |
| 5 | 3 | 2 |

Three members is the smallest configuration that tolerates any failure at all.
Two is strictly worse than one for availability: it doubles the failure surface
without adding fault tolerance.

The remaining question was how to allocate three machines between control
plane and workers. A conventional split — three dedicated control-plane nodes
plus separate workers — requires at least five machines before anything runs.
Only three existed.

## Decision

**Run one RKE2 server VM per physical host. All three nodes are control plane,
etcd member and workload host simultaneously. No dedicated worker nodes.**

The placement rule is a hard constraint, not a preference:

> Never place two RKE2 server VMs on the same physical host.

Two members on one machine means that machine's failure removes two of three,
which is a majority — no quorum, no writes, cluster down. The three separate
machines are the entire fault-tolerance mechanism; co-locating two nodes turns
a fault-tolerant cluster into a more expensive single point of failure.

## Alternatives considered

**Three control-plane nodes plus separate workers.** The conventional
production layout: isolates the control plane from workload resource pressure
and lets the two scale independently. Rejected because it needs at least five
machines and only three existed. This is the right shape once the cluster
grows.

**Two nodes.** Rejected outright. Quorum of two means both must be up, so it
tolerates zero failures while doubling the hardware that can fail.

**Five nodes.** Tolerates two simultaneous losses. Rejected — the hardware was
not available, and at this workload scale the second tolerated failure is not
worth 67% more machines.

**External etcd cluster.** Separates etcd lifecycle from Kubernetes and allows
independent scaling and tuning. Rejected: it needs its own machines,
certificates, upgrade path and monitoring, in exchange for flexibility that a
three-node platform does not use.

**Single node with strong backups.** Simplest by a wide margin. Rejected —
the requirement was surviving a machine failure, and this design converts a
hardware failure into an outage plus a restore.

## Consequences

**Gained**

- Survives any one physical machine failing, which was the primary requirement.
- No idle hardware. All three machines run workloads.
- One cluster to operate: one upgrade path, one certificate rotation, one
  monitoring target.
- Embedded etcd means no separate etcd cluster to install, certificate or
  upgrade.

**Cost**

- Every node carries the `node-role.kubernetes.io/control-plane:NoSchedule`
  taint. Any platform component that must run on these nodes has to tolerate
  it — and every sub-component of a multi-workload chart must tolerate it
  independently. This produced a real failure in the source implementation:
  Longhorn ships a manager, driver, UI, conversion webhook, admission webhook
  and recovery backend, and a missing toleration on one left that component
  `Pending` while the rest looked healthy.
- No resource isolation between workloads and the control plane. A tenant
  workload competes with the API server and etcd for CPU, memory and disk I/O
  on the same machine.
- Zero margin. The cluster tolerates one failure and no more, so a failed node
  must be restored before the next fault rather than at leisure.
- This topology also determines the storage replica count. Losing two nodes
  costs etcd quorum, which is why a third Longhorn replica buys durability in
  a state where the platform is not serving. See
  [ADR-0007](0007-longhorn-replication.md).

## Operational implications

- **Never co-locate.** Any VM migration, maintenance plan or capacity change
  must preserve one node per host. This is the constraint that most needs to
  survive a handover to someone who was not there for the design.
- **Every platform chart needs control-plane tolerations**, checked
  per-sub-component. `kubectl get pods -A --field-selector status.phase=Pending`
  is the first thing to run after installing anything.
- **A failed node is urgent, not routine.** The cluster is running without
  fault tolerance until it returns.
- **Missing:** resource quotas and limit ranges. Without them, nothing
  prevents a workload from starving the control plane sharing its node. See
  [security-model.md](../security-model.md).
- **Growth path.** Adding worker nodes later means deciding which workloads
  move and re-checking assumptions that were safe when every node was
  identical — the Longhorn storage-node label exists precisely so a new node
  does not silently become a storage node. See
  [storage-design.md](../storage-design.md).
