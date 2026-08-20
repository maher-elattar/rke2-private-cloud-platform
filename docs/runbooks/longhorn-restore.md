# Runbook — restore volume data

Recovering the contents of a persistent volume.

**Assumes:** a configured backup target holding the backup you need. Read the
prerequisite section below before anything else, because on this platform that
assumption is the whole difficulty.

**Changes:** creates a new volume. Longhorn cannot restore a backup over an
existing volume in place.

---

## Prerequisite, stated plainly

Two replicas across two failure domains is a high-availability property. It
protects against a machine failing, and against nothing else.

It does not protect against corruption, accidental deletion, a bad migration,
ransomware, or loss of the site. A corrupt write is replicated faithfully to
both copies, promptly and correctly.

**The original platform ran with `backupTarget` unset.** That is recorded as a
gap in [../storage-design.md](../storage-design.md) rather than glossed over,
and it means the procedure below could not have been used there. Configure a
target before this platform holds data you cannot afford to lose. A restore
runbook with no backups behind it is a document, not a capability.

| What you have | What it recovers |
| --- | --- |
| Two replicas | One node or one disk failing |
| A snapshot, in cluster | A bad write, if the cluster is healthy |
| A backup, off cluster | Corruption, deletion, cluster loss, site loss |

---

## Configure the target first

```yaml
# kubernetes/platform/storage/backup-target.yaml
apiVersion: longhorn.io/v1beta2
kind: BackupTarget
metadata:
  name: default
  namespace: longhorn-system
spec:
  backupTargetURL: s3://<bucket>@<region>/<prefix>
  credentialSecret: longhorn-backup-credentials
  pollInterval: 5m
```

Credentials come from a Secret created by the secret manager, never from a file
in this repository.

```bash
kubectl -n longhorn-system get backuptarget default \
  -o jsonpath='{.status.conditions}'
```

An `Unavailable` condition here means bad credentials, a wrong URL, or no
network path. Fix it now: a target that is unreachable produces no backups and
reports nothing to the workloads relying on it.

Then set a recurring job so backups actually happen, and verify one exists
before believing in it.

---

## Find the backup

If the cluster is new, or the target was only just attached, the backups exist
on the target but not yet as objects in the cluster. Trigger a sync:

```bash
kubectl -n longhorn-system patch backuptarget default --type=merge \
  -p "{\"spec\":{\"syncRequestedAt\":\"$(date -u +%Y-%m-%dT%H:%M:%SZ)\"}}"
```

Then list what is available:

```bash
kubectl -n longhorn-system get backupvolumes.longhorn.io
kubectl -n longhorn-system get backups.longhorn.io
```

Read the details you will need from the backup's status:

```bash
kubectl -n longhorn-system get backups.longhorn.io <backup> \
  -o jsonpath='{.status.url}{"\n"}{.status.volumeSize}{"\n"}'
```

Choose a backup from before the damage. If corruption preceded the most recent
backup, the most recent backup contains it.

---

## Restore — the Kubernetes-native path

Provision a new claim directly from the backup using a `StorageClass` that
carries `fromBackup`. This is the cleanest option because Kubernetes ends up
owning the result, with no manual object binding:

```yaml
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: platform-block-restore
provisioner: driver.longhorn.io
allowVolumeExpansion: true
reclaimPolicy: Retain
parameters:
  numberOfReplicas: "2"
  dataLocality: best-effort
  fsType: ext4
  fromBackup: "<backup-url-from-status>"
---
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: restored-data
  namespace: <tenant-namespace>
spec:
  accessModes: [ReadWriteOnce]
  storageClassName: platform-block-restore
  resources:
    requests:
      storage: 10Gi
```

```bash
kubectl apply -f restore.yaml
kubectl -n <tenant-namespace> get pvc restored-data -w
```

Point the workload at `restored-data`, confirm the contents, and only then
retire the damaged claim. Because the storage class uses `Retain`, the old
volume survives that deletion and remains available if the restore turns out to
be from the wrong point in time.

---

## Restore — the Longhorn-native path

Use this when the volume has no Kubernetes claim, or when restoring into a
different cluster.

Via the UI, reachable over the private administrative path and not published:
open the Backup view, select the backup, choose Restore Latest Backup, and give
the new volume a name. Note that a restore creates a volume of the *same* name
by default and will refuse to proceed if that name is already taken.

Via custom resources:

```yaml
apiVersion: longhorn.io/v1beta2
kind: Volume
metadata:
  name: restored-volume
  namespace: longhorn-system
spec:
  fromBackup: "<backup-url-from-status>"
  numberOfReplicas: 2
  dataLocality: best-effort
  frontend: blockdev
  # Exact byte count from .status.volumeSize, quoted.
  # A Kubernetes quantity such as 10Gi is rejected by the admission webhook.
  size: "10737418240"
```

Wait for the restore to finish before attaching anything:

```bash
kubectl -n longhorn-system get volumes.longhorn.io restored-volume \
  -o jsonpath='{.status.state}{"  restoreRequired="}{.status.restoreRequired}{"\n"}'
```

Proceed only at `detached` with `restoreRequired=false`. Attaching mid-restore
gives a workload a partially written filesystem.

Then bind it, with `volumeHandle` matching the Volume's name exactly:

```yaml
apiVersion: v1
kind: PersistentVolume
metadata:
  name: restored-pv
spec:
  capacity:
    storage: 10Gi
  volumeMode: Filesystem
  accessModes: [ReadWriteOnce]
  persistentVolumeReclaimPolicy: Retain
  storageClassName: platform-block
  csi:
    driver: driver.longhorn.io
    fsType: ext4
    volumeHandle: restored-volume
```

---

## Verify

Restoring is not the same as recovering. Check the data, not the object:

```bash
kubectl -n <ns> exec <pod> -- ls -la /data
kubectl -n <ns> exec <pod> -- tail -20 /data/<known-file>
```

Then confirm redundancy was re-established, since a restored volume starts with
one replica and builds the second:

```bash
kubectl -n longhorn-system get volumes.longhorn.io restored-volume \
  -o jsonpath='{.status.robustness}{"\n"}'
```

Expect `healthy`. `degraded` means the second replica is still building.

---

## Status

The procedures follow current upstream Longhorn guidance for restoring from a
backup target, by `fromBackup` provisioning and by custom resource.

**Not exercised.** No backup target was configured on the original platform, so
no restore was ever performed there. What *was* verified is persistence across
pod replacement — writing from a pod, deleting it, and reading the same bytes
from its replacement — which proves the volume outlives the pod and proves
nothing at all about surviving corruption.

The honest summary: this platform demonstrated high availability for storage
and never demonstrated recoverability. Configuring a target and rehearsing one
restore is the highest-value piece of work outstanding on the storage layer.
