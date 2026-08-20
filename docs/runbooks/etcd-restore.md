# Runbook — restore etcd from a snapshot

Recovering cluster state after it has been lost or corrupted.

**Assumes:** a snapshot you trust, and the cluster token that was in use when
that snapshot was taken.

**Changes:** the entire cluster state. This is destructive and involves
downtime. Every object created after the snapshot is gone.

---

## Decide whether this is the right procedure

Restoring etcd is not the answer to a node failure. Read
[node-failure.md](node-failure.md) first if a machine has been lost — a
three-node cluster tolerates that without a restore, and restoring instead
would discard everything that happened since the snapshot for no reason.

This procedure is for:

- Quorum permanently lost, meaning two or more etcd members are unrecoverable.
- Cluster state corrupted.
- A destructive change that has to be undone wholesale.

| Situation | Procedure |
| --- | --- |
| One node lost | [node-failure.md](node-failure.md) |
| Two nodes lost, disks intact | Try [node-failure.md](node-failure.md) first |
| Two nodes lost, disks gone | This runbook |
| API server serving wrong or corrupt data | This runbook |
| Volume data lost, cluster fine | [longhorn-restore.md](longhorn-restore.md) |

---

## What you are about to lose

Everything written after the snapshot: objects created, configuration changed,
certificates issued, PVCs bound. Longhorn *volume data* survives on disk
because it is not in etcd, but the Kubernetes objects that reference it may
not, which can leave volumes present and unclaimed.

Before starting, if the API is still reachable at all, capture what exists:

```bash
kubectl get pv,pvc -A -o yaml > /tmp/pre-restore-volumes.yaml
kubectl get volumes.longhorn.io -A -o yaml > /tmp/pre-restore-lh.yaml
```

This is the difference between reconciling afterwards and guessing.

---

## Locate the snapshot

```bash
rke2 etcd-snapshot list
ls -la /var/lib/rancher/rke2/server/db/snapshots/
```

Choose the newest snapshot from *before* the damage. Restoring the newest
snapshot available is a reflex worth resisting: if corruption preceded it, it
is corrupt too.

---

## Restore

### 1. Stop RKE2 on every server node

All three. Not just the one being restored.

```bash
systemctl stop rke2-server
```

A member left running will try to replicate its state into the cluster you are
rebuilding.

### 2. Reset and restore on one node

Pick one node as the recovery node. On that node only:

```bash
rke2 server \
  --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/rke2/server/db/snapshots/<snapshot>
```

If the configuration file defines an S3 snapshot target but you are restoring a
local file, add `--etcd-s3=false`, otherwise RKE2 will look in the bucket:

```bash
rke2 server \
  --cluster-reset \
  --cluster-reset-restore-path=/var/lib/rancher/rke2/server/db/snapshots/<snapshot> \
  --etcd-s3=false
```

To restore from S3, pass only the filename and supply the S3 flags:

```bash
rke2 server \
  --cluster-reset \
  --cluster-reset-restore-path=<snapshot-filename> \
  --etcd-s3 --etcd-s3-bucket=<bucket> --etcd-s3-folder=<folder>
```

Wait for this message and do not interrupt before it appears:

```text
Managed etcd cluster membership has been reset, restart without
--cluster-reset flag now.
```

The old data directory is moved aside to
`/var/lib/rancher/rke2/server/db/etcd-old-<date>/` rather than deleted, so a
mistake here is recoverable. RKE2 also writes
`/var/lib/rancher/rke2/server/db/reset-flag` to stop a second reset running by
accident; it is removed when RKE2 next starts normally.

### 3. Start the recovery node

```bash
systemctl start rke2-server
kubectl get nodes
```

At this point the cluster has one etcd member and no quorum margin at all.

### 4. Rejoin the other two nodes, one at a time

On each remaining server node:

```bash
rm -rf /var/lib/rancher/rke2/server/db
systemctl start rke2-server
```

Removing the database directory is required. Without it the node tries to
rejoin as a member of the cluster that no longer exists, and fails.

Wait for each to reach `Ready` before starting the next:

```bash
kubectl wait node/<node> --for=condition=Ready --timeout=600s
```

---

## Verify

Cluster state first:

```bash
kubectl get nodes -o wide
kubectl -n kube-system get pods
```

Then the properties specific to this architecture, none of which the restore
guarantees:

```bash
kubectl -n kube-system get pods | grep -i kube-proxy    # expect no output
ip route | grep 10.42                                   # remote pod CIDRs
ss -lntp | egrep ':80|:443'                             # edge bound on the host
kubectl get gatewayclass && kubectl get clusterissuer
kubectl get storageclass -o wide
```

Then reconcile storage against what you captured earlier:

```bash
kubectl get volumes.longhorn.io -A
kubectl get pv,pvc -A
```

Volumes whose claims no longer exist will be present and unattached. Because
the storage class uses `Retain`, their data is intact — reattaching them is a
deliberate act, which is the point of that setting.

Certificates issued after the snapshot are gone from etcd. They will be
re-requested automatically; watch for rate limiting if several tenants renew
at once, and use the staging issuer if you need to test the path first.

---

## Restoring onto new hosts

If the original machines are gone, the token matters: the restore has to be
given the same cluster token the snapshot was taken with.

```bash
rke2 server \
  --cluster-reset \
  --cluster-reset-restore-path=<path-to-snapshot> \
  --token=<the-token-in-use-when-the-snapshot-was-taken>
```

A snapshot without its token is not a recoverable backup. That is a reason to
store the token in the secret manager alongside the snapshot retention policy,
and to check that it is actually there before you need it.

---

## Status

The procedure follows the upstream RKE2 snapshot restore path, and the
verification steps are the architecture-specific checks used when the platform
was built.

**Not exercised:** no etcd restore was performed on the original platform.
Snapshot scheduling and an off-cluster snapshot target were identified as gaps
rather than configured — see the storage design and security model documents.
Until a restore has been rehearsed on a disposable cluster, this is a
documented plan and not a proven recovery capability, and the honest thing to
do is rehearse it before it is needed.
