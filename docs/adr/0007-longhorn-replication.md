# ADR-0007 — Longhorn replication and storage policy

## Status

Accepted. Implemented and validated in the source environment.

## Context

Stateful workloads needed persistent storage that survives pod rescheduling
and node loss. There is no cloud provider here, so there is no managed block
storage service and no cloud CSI driver — the platform had to build the
equivalent from the disks it owns.

Each node has a dedicated second disk available for storage.

Three sub-decisions had to be made together, because they interact: where
replica data lives, how many replicas exist, and what happens when a claim is
deleted.

## Decision

**Longhorn on a dedicated disk per node, two replicas across failure domains,
`Retain` as the reclaim policy, expansion enabled.**

```yaml
# Longhorn defaults
defaultSettings:
  createDefaultDiskLabeledNodes: true
  defaultDataPath: /var/lib/longhorn
  defaultReplicaCount: 2
  defaultDataLocality: best-effort
  replicaAutoBalance: best-effort
persistence:
  defaultClass: false          # the platform defines its own StorageClass
  reclaimPolicy: Retain
```

```yaml
# Platform StorageClass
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

Storage nodes are selected explicitly by label
(`node.longhorn.io/create-default-disk=true`) rather than inferred from cluster
membership. The disk is mounted by filesystem UUID with `noatime`.

### Why two replicas and not three

| | 2 replicas | 3 replicas |
| --- | --- | --- |
| Raw capacity per logical GB | 2× | 3× |
| Write amplification | 2 copies | 3 copies |
| Survives one node loss | Yes | Yes |
| Survives two node losses | No | Storage might — but etcd quorum is gone |

On a three-node cluster, losing two nodes means the control plane has lost
quorum. Nothing schedules, nothing attaches, the platform is not serving. Data
surviving that event does not make the platform available; it makes the data
recoverable by manual intervention — which a backup would also do, more
cheaply and against failure modes replication does not cover at all.

The third replica therefore costs 50% more capacity and a third of every write
to buy durability in a state where the system is down. The general principle:

> The correct replica count is not the largest available. It is the number
> that matches the failure the rest of the system can still survive.

On a five-node cluster, where two losses still leave etcd quorum, three
replicas is the right default. This decision is a property of *this* topology,
not a universal recommendation.

## Alternatives considered

**Three replicas.** As above — rejected because the extra durability lands in
a window where the platform is already unavailable.

**One replica.** Cheapest, best write performance. Rejected: it provides no
node-loss survival at all, which is the entire reason for having distributed
storage on a three-node cluster.

**`hostPath` or local volumes.** No replication overhead, simplest possible
implementation, best performance. Rejected: a volume is pinned to one node, so
node loss means data loss and pod rescheduling is impossible. Appropriate for
caches, not for state.

**NFS or an external storage appliance.** Removes replication from the cluster
entirely. Rejected: no such appliance existed, and adding one introduces a new
single point of failure outside the cluster's failure model.

**Ceph / Rook.** More capable, better suited to large clusters, richer
features. Rejected: substantially more operational complexity than three nodes
justify, and a steeper learning curve for a small team. Longhorn is
purpose-built for exactly this scale.

**`reclaimPolicy: Delete`.** The Kubernetes default, and it keeps capacity
tidy automatically. Rejected: it means an accidental `kubectl delete pvc` — or
a Helm uninstall, or a namespace deletion — destroys data irreversibly and
immediately. The two failure modes are not symmetric: cleaning up retained
storage is annoying, and explaining permanently deleted customer data is not.

**Longhorn's chart-managed default StorageClass.** Fewer objects. Rejected:
defining the class explicitly makes the platform's storage defaults reviewable
and version-controlled rather than a chart value.

## Consequences

**Gained**

- Volumes survive pod deletion, rescheduling and node loss — validated for
  pod replacement in the source implementation.
- A clean platform boundary: a workload requests `storage: 10Gi` and does not
  need to know what implements it. Same contract as managed cloud Kubernetes,
  on owned hardware.
- Capacity efficiency matched to the actual failure model.
- `Retain` makes accidental deletion recoverable.
- `allowVolumeExpansion` means growth does not require rebuilding the volume —
  a setting that is costless to include and annoying to retrofit.
- **A dedicated disk contains the blast radius.** If a workload fills its
  volume and that volume lives on `/`, kubelet working directories fill, the
  container runtime cannot write, and a node that is also an etcd member and
  API server starts failing. One application's storage problem becomes a
  control-plane outage. A separate device makes a full disk a storage error,
  which is what it is.
- **Replication traffic rides the pod fabric for free.** Longhorn replicates
  using Kubernetes node addresses, which
  [ADR-0002](0002-separate-control-and-pod-networks.md) placed on `eth2`. A
  rebuild can saturate a link for a long time, and it does so without touching
  the control fabric.

**Cost**

- 2× raw capacity for every logical gigabyte.
- Every write goes to two replicas.
- No redundancy margin during a rebuild window. A second failure in that
  window loses the data.
- `Retain` means released volumes accumulate and reclaiming capacity is a
  manual, deliberate action — one PV at a time, reading each name carefully.
  That step is the safety property being paid for, not a defect.
- **Two replicas is not a backup**, and this is the most important consequence
  on the page. Both copies are in the same cluster, on the same site, sharing
  one control plane and one operator error surface. Replication protects
  against hardware failure and against nothing else — not corruption, not
  ransomware, not accidental mass deletion, not site loss. **No backup target
  is configured.** See [storage-design.md](../storage-design.md).

## Operational implications

- **Read settings back from the cluster**, not from the values file. The
  values file records what was requested; these record what was accepted:

  ```bash
  kubectl -n longhorn-system get settings.longhorn.io default-data-path
  kubectl -n longhorn-system get settings.longhorn.io default-replica-count
  kubectl -n longhorn-system get settings.longhorn.io create-default-disk-labeled-nodes
  kubectl -n longhorn-system get nodes.longhorn.io
  ```

- **A `Bound` PVC does not prove persistence.** Write from a pod, delete the
  pod, and read the same bytes from its replacement. That is the property
  storage exists to provide, and it is the test that proves it.

- **Every Longhorn sub-component needs a control-plane toleration.** The chart
  deploys a manager, driver, UI, conversion webhook, admission webhook and
  recovery backend. Missing one leaves that component `Pending` while the rest
  looks healthy. Check with `kubectl -n longhorn-system get pods`.

- **Mount by UUID, never by device node.** `/dev/sdb` depends on discovery
  order; a controller change or different enumeration on reboot can move it.

- **Monitor capacity.** `Retain` plus 2× replication plus no capacity alerting
  means the first signal of exhaustion is provisioning failures — or a failed
  rebuild during a node outage, which is the worst possible moment.

- **Configure a backup target before this holds data that matters.** This is
  the platform's most significant gap. See [ROADMAP.md](../../ROADMAP.md) v0.3.

- **Workloads can override the default.** Two replicas is the platform
  default, not a cap. A workload whose durability requirements justify the
  cost can use its own StorageClass.

- **Revisit this ADR when the cluster grows past three nodes.** The replica
  count is derived from the etcd quorum arithmetic, and that arithmetic
  changes at five.
