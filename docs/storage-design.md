# Storage design

Replicated block storage on dedicated per-node disks, with replica placement
that matches the cluster's actual failure model — and an honest account of
what that does not cover.

All names and addresses are synthetic; see
[`config/examples/lab.yaml`](../config/examples/lab.yaml).

<!-- diagram:storage-failure-domains -->

```mermaid
flowchart TB
  pvc["PersistentVolumeClaim<br/>storageClassName platform-block<br/>accessModes ReadWriteOnce"]
  sc["StorageClass platform-block · default<br/>provisioner driver.longhorn.io<br/>numberOfReplicas 2<br/>reclaimPolicy Retain"]
  vol["Longhorn volume<br/>two replicas, each on a<br/>different failure domain"]

  subgraph fdA["Failure domain A · host-01"]
    da["Dedicated disk<br/>ext4 at /var/lib/longhorn<br/>mounted by UUID"]
    ra["Replica 1"]
    da --> ra
  end

  subgraph fdB["Failure domain B · host-02"]
    db["Dedicated disk<br/>ext4 at /var/lib/longhorn<br/>mounted by UUID"]
    rb["Replica 2"]
    db --> rb
  end

  subgraph fdC["Failure domain C · host-03"]
    dc["Dedicated disk<br/>ext4 at /var/lib/longhorn<br/>mounted by UUID"]
    rc["Spare capacity<br/>rebuild target if a<br/>replica is lost"]
    dc --> rc
  end

  pvc --> sc --> vol
  vol -->|"replica 1"| ra
  vol -->|"replica 2"| rb
  vol -.->|"eligible, unused"| rc

  classDef volStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef diskStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  classDef repStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  class pvc,sc,vol volStyle
  class da,db,dc,rc diskStyle
  class ra,rb repStyle

  style fdA fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
  style fdB fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
  style fdC fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
```

<!-- /diagram:storage-failure-domains -->

---

## 1. A dedicated disk per node

Every node has a second disk used only for storage replicas:

```text
OS disk           Debian + RKE2 + container runtime
Storage disk      ext4 → /var/lib/longhorn → replica data
```

**Why not just a directory on the root filesystem.** If a workload fills its
volume and that volume lives on `/`, the consequences escalate far beyond the
workload: the kubelet's own working directories fill, the container runtime
cannot write, logs stop, and a node that is also an etcd member and API server
starts failing. One application's storage problem becomes a control-plane
outage.

A separate device contains the blast radius. A full storage disk produces a
storage error, which is what it actually is.

**Mount details that matter:**

```bash
UUID=$(blkid -s UUID -o value /dev/sdb)
echo "UUID=$UUID /var/lib/longhorn ext4 defaults,noatime 0 2" >> /etc/fstab
```

- **Mount by filesystem UUID, not by device node.** `/dev/sdb` depends on
  device discovery order. Adding a controller, changing a virtual disk bus, or
  a different enumeration on reboot can move it. The UUID identifies the
  filesystem itself.
- **`noatime`.** Linux normally records a last-access timestamp on every read.
  For a device whose only content is volume replica data, those metadata
  writes buy nothing.

---

## 2. Explicit storage node selection

Storage nodes are chosen by label rather than inferred from cluster
membership:

```bash
kubectl label node rke2-cp-01 node.longhorn.io/create-default-disk=true --overwrite
```

with `createDefaultDiskLabeledNodes: true` in the Longhorn configuration.

Today all three nodes are storage nodes, so the label appears to change
nothing. Its purpose is what happens *later*: a future node joining the
cluster — a worker added for capacity, a node with no second disk, a node in a
different failure domain — does not silently become a storage node as a side
effect of joining Kubernetes. Storage node membership stays a decision
somebody made.

---

## 3. Replica placement

Longhorn keeps each volume's data on multiple nodes. The platform default is
**two replicas**, with placement across different nodes and therefore
different failure domains.

```text
Volume
├── Replica 1 → rke2-cp-01 → failure domain A
└── Replica 2 → rke2-cp-02 → failure domain B

host-01 fails
  ↓
Replica 2 is intact
  ↓
volume data survives; Longhorn can rebuild a second replica on rke2-cp-03
```

### Why two replicas and not three

This is the decision most likely to be questioned, so the reasoning is worth
stating fully.

| | 2 replicas | 3 replicas |
| --- | --- | --- |
| Raw capacity per logical GB | 2× | 3× |
| Write amplification | 2 copies | 3 copies |
| Survives one node loss | Yes | Yes |
| Survives two node losses | No | Storage might — but etcd quorum is already gone |

On a three-node cluster, losing two nodes means the Kubernetes control plane
has lost quorum. The API server will not accept writes, no pod can be
rescheduled, and no volume can be attached anywhere. Data surviving that event
does not make the platform available — it makes the data recoverable by
manual intervention, which a backup would also do, more cheaply and with
protection against failure modes replication does not cover at all.

So the third replica costs 50% more capacity and a third of every write, to
buy durability in a state where the platform is not serving. On a five-node
cluster, where two node losses still leave etcd quorum, the arithmetic is
completely different and three replicas is the right default.

The general principle, which is the transferable part:

> The correct replica count is not the largest available. It is the number
> that matches the failure the rest of the system can still survive.

Workloads whose durability requirements justify the cost can request a
different replica count with their own StorageClass. Two is the platform
default, not a cap.

See [ADR-0007](adr/0007-longhorn-replication.md).

### Data locality

```yaml
dataLocality: best-effort
```

Where possible, Longhorn keeps one replica on the same node as the pod using
the volume, giving reads a local path instead of a network round trip.

`best-effort` is a preference, not a constraint. If a local replica cannot be
maintained — the node is out of space, or the pod moved — the volume keeps
working against a remote replica. Making locality a hard requirement would
turn a performance optimisation into a scheduling failure.

### Replication traffic uses the pod fabric

Longhorn replicates between nodes using their Kubernetes node addresses. Those
addresses were deliberately placed on the pod fabric (`node-ip` on `eth2`), so
storage rebuild traffic — which can saturate a link for a long time — never
competes with etcd replication and API traffic on the control fabric.

This is a networking decision from the substrate layer still doing useful work
several layers up. It was not designed for storage, but the storage layer
inherits the benefit for free.

---

## 4. The StorageClass

The platform defines its own default StorageClass rather than using the
chart-managed one, so the defaults are explicit and version-controlled:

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
volumeBindingMode: Immediate
parameters:
  numberOfReplicas: "2"
  dataLocality: "best-effort"
  replicaAutoBalance: "best-effort"
  staleReplicaTimeout: "30"
  fsType: "ext4"
```

The point of it being the default is the platform boundary it creates. A
workload asks for storage:

```yaml
resources:
  requests:
    storage: 10Gi
```

and does not need to know what implements it. The platform decides. That is
the same contract a managed cloud Kubernetes offers, delivered on hardware the
operator owns.

### `reclaimPolicy: Retain`

Deleting a PVC releases the PersistentVolume but does not delete the data.

```text
accidental PVC deletion
  ↓
PersistentVolume remains, in Released state
  ↓
data is still recoverable
```

The alternative, `Delete`, means an accidental `kubectl delete pvc` — or a
Helm uninstall, or a namespace deletion — destroys the data immediately and
irreversibly.

The cost is real: released volumes accumulate and reclaiming capacity is a
deliberate operator action, one PV at a time, reading each name carefully.
That manual step is not a defect in the policy. It is the safety property
being paid for.

### `allowVolumeExpansion: true`

Storage requirements move in one direction. A database that starts at 20Gi
will want 50Gi. Enabling expansion at StorageClass creation means that growth
does not require replacing the StorageClass or rebuilding the volume — a
one-line setting that is annoying to retrofit and costless to include.

---

## 5. Persistence is not backup

This distinction is the most important thing on this page.

**What the design gives you:**

| Property | Covered |
| --- | --- |
| Data survives pod deletion and rescheduling | Yes — verified in the source implementation |
| Data survives node reboot | Yes |
| Data survives one node being permanently lost | Yes — the surviving replica is rebuilt onto the third node |
| Volumes can grow | Yes |
| Deleting a PVC does not destroy data | Yes — `Retain` |

**What it does not give you:**

| Threat | Why replication does not help |
| --- | --- |
| Site loss | Both replicas are in the same building, on the same fabrics |
| Logical corruption | A corrupt write is replicated faithfully to both copies |
| Ransomware / malicious deletion | Encrypts or deletes both copies equally |
| Accidental mass deletion | Deleting the volume deletes its replicas |
| Bad application migration | The wrong data is now durable on two nodes |
| Point-in-time recovery | There are no points in time — only current state |

Replication protects against **hardware failure**. Backups protect against
**everything else**, and the two are not substitutes.

> Two replicas across two failure domains is a high-availability property.
> It is not a backup, and treating it as one is the mistake this section
> exists to prevent.

**Current status: no backup target is configured.** Longhorn supports backing
volumes up to S3-compatible or NFS targets, and RKE2 can take scheduled etcd
snapshots. Neither is implemented. This is the platform's most significant
operational gap.

---

## 6. Disaster-recovery limitations

Beyond the missing backup target, three limitations are worth naming.

**Nothing is rehearsed.** Even the recovery paths that theoretically exist —
rebuilding a replica after node loss, restoring etcd from a snapshot,
reattaching a retained PV to a new PVC — have not been executed and timed.
An untested recovery procedure is a hypothesis. Documented recovery drills are

**Capacity is finite and unmonitored.** Two replicas of everything on a fixed
per-node disk means usable capacity is roughly half the raw total, less
Longhorn's own reserve. `Retain` means released volumes keep consuming that
space until somebody removes them. Without capacity alerting, the first signal
is provisioning failures.

**A rebuild is a load event.** When a node is lost, Longhorn rebuilds the
missing replicas onto the remaining nodes. That is sustained I/O on the
surviving disks and sustained traffic on the pod fabric, while the cluster is
already running with reduced capacity. The pod fabric separation means this
does not endanger etcd — which is precisely why that separation was worth
having.

---

## 7. Verification

What the source implementation actually checked, and what a proper test suite
would add.

**Verified in the source implementation:**

```bash
# Longhorn's own view of the nodes and their disks
kubectl -n longhorn-system get nodes.longhorn.io

# Read settings back from the cluster rather than trusting the values file.
# The values file says what was requested; these say what was accepted.
kubectl -n longhorn-system get settings.longhorn.io default-data-path
kubectl -n longhorn-system get settings.longhorn.io default-replica-count
kubectl -n longhorn-system get settings.longhorn.io create-default-disk-labeled-nodes

# The default StorageClass is the platform's, with Retain
kubectl get storageclass -o wide

# Persistence across pod replacement:
#   write from a pod, delete the pod, read from its replacement
kubectl -n longhorn-test exec "$POD" -- tail -20 /data/test.txt
kubectl -n longhorn-test delete pod "$POD"
kubectl -n longhorn-test exec "$NEW_POD" -- tail -20 /data/test.txt
```

The persistence test is the one that matters. A PVC reaching `Bound` proves
provisioning worked; it says nothing about durability. Writing from one pod
and reading the same bytes from a different pod, after the first was
destroyed, proves the property the storage layer exists to provide.

**Not verified, and required before this is production storage:**

| Test | What it would prove |
| --- | --- |
| Node loss with a volume attached | Failover time; whether the workload recovers unaided |
| Replica rebuild after node loss | Rebuild duration; impact on the pod fabric and disk I/O |
| Volume expansion on a live volume | That `allowVolumeExpansion` works end to end, including filesystem growth |
| Backup and restore | The entire recovery path — currently untestable, as no target exists |
| Capacity exhaustion | Behaviour at the storage limit, and whether it degrades safely |
| Reattaching a retained PV | That `Retain` is actually a recovery mechanism and not just deferred cleanup |

Until those are executed, the honest statement about this storage layer is
that it has been proven to persist data
across pod replacement and is designed to survive one node loss — not that
node-loss survival has been demonstrated.
