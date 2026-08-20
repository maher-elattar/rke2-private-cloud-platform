# Runbook — upgrade

Moving RKE2 or a platform component to a new version on a running cluster.

**Assumes:** three healthy nodes, etcd quorum intact, a current etcd snapshot,
and the target versions chosen deliberately rather than by taking whatever
`latest` resolves to today.

**Changes:** the control plane, or one platform component. Never both in the
same maintenance window.

---

## The constraint that shapes everything here

There are three nodes and etcd needs two. During an upgrade one node is
deliberately unavailable, which means the cluster is running at exactly its
quorum minimum with no margin. A second node lost at that moment stops the
cluster.

Two consequences follow, and they are not optional:

- **One node at a time.** Wait for `Ready` before touching the next.
- **A current snapshot first.** Not because the upgrade is expected to fail,
  but because the window during which a second failure is unsurvivable is the
  window you are choosing to open.

---

## Before starting

```bash
kubectl get nodes -o wide
kubectl -n kube-system get pods
```

Take a snapshot and confirm it exists on disk:

```bash
# On a server node
rke2 etcd-snapshot save --name pre-upgrade
rke2 etcd-snapshot list
```

Snapshots are written to `/var/lib/rancher/rke2/server/db/snapshots/`. A
snapshot that exists only on the node you are about to upgrade is not a
backup — copy it somewhere else, or configure an off-cluster target.

---

## Upgrading RKE2

Server nodes are upgraded one at a time. Start with a node that is not the
etcd leader, so that leadership moves once rather than repeatedly.

```bash
# Identify the leader; upgrade the others first
kubectl -n kube-system exec ds/cilium -- true   # any pod, to confirm API health
```

For each node in turn:

```bash
# 1. Drain it. Longhorn needs its replicas handled, hence the flags.
kubectl drain <node> --ignore-daemonsets --delete-emptydir-data

# 2. On that node, re-run the installer pinned to the target version
curl -sfL https://get.rke2.io | \
  INSTALL_RKE2_TYPE=server INSTALL_RKE2_VERSION="vX.Y.Z+rke2rN" sh -

# 3. Restart the service
systemctl restart rke2-server

# 4. Wait for it to come back before doing anything else
kubectl wait node/<node> --for=condition=Ready --timeout=600s
kubectl get node <node> -o jsonpath='{.status.nodeInfo.kubeletVersion}'

# 5. Return it to service
kubectl uncordon <node>
```

Then verify the things that are specific to this architecture, because a
kubelet reporting `Ready` does not prove them:

```bash
kubectl -n kube-system get pods | grep -i kube-proxy   # still no output
ip route | grep 10.42                     # remote pod CIDRs still via eth2
ping -M do -s 1372 <peer-pod-fabric-address>           # MTU path still holds
```

Only then move to the next node.

Skipping minor versions is not supported. Check the RKE2 release notes for the
target version before choosing it, particularly for changes to the CIS profile
or to bundled component versions.

---

## Upgrading a platform component

One component per window, in the dependency order the components already have.

```bash
# See exactly what would change, before changing it
helmfile -e "$PLATFORM_ENV" -f helmfile/helmfile.yaml.gotmpl \
  --selector name=<release> diff

# Apply only that release
helmfile -e "$PLATFORM_ENV" -f helmfile/helmfile.yaml.gotmpl \
  --selector name=<release> apply
```

Then read the setting back from the cluster rather than from the values file.
A values file records what was requested; the cluster records what was
accepted:

```bash
kubectl -n longhorn-system get settings.longhorn.io default-replica-count
kubectl -n kube-system exec ds/cilium -- cilium status --verbose
```

### Component-specific cautions

| Component | What to watch |
| --- | --- |
| CNI | The whole pod network. Roll it and immediately re-check remote pod routes and MTU. A CNI upgrade that changes the routing mode silently is the worst case here |
| Edge controller | Host ports 80 and 443. Confirm with `ss -lntp` on a node, not with pod status, and confirm the capability chain survived the new image |
| Certificate manager | Existing certificates keep working; issuance is what breaks. Test with the staging issuer before trusting the production one |
| Storage | Never during a rebuild. Check no volume is degraded first, or the upgrade and the rebuild compete for the same disks |
| Gateway API CRDs | A CRD version change can invalidate existing objects. Read the upstream migration note before applying |

---

## Rolling back

RKE2 has no in-place downgrade. A failed upgrade is recovered by restoring the
snapshot taken beforehand — see [etcd-restore.md](etcd-restore.md).

A platform component rolls back as a Helm release, which is why the pinned
previous version matters:

```bash
helmfile -e "$PLATFORM_ENV" -f helmfile/helmfile.yaml.gotmpl \
  --selector name=<release> diff
helmfile -e "$PLATFORM_ENV" -f helmfile/helmfile.yaml.gotmpl \
  --selector name=<release> apply
```

with the version pinned back to its previous value in source. Rolling back by
editing the cluster directly leaves the declared state and the running state
disagreeing, which turns the next apply into a surprise.

---

## Status

The sequence, the one-node-at-a-time constraint and the per-component checks
follow from this architecture's quorum arithmetic and from the verification
commands used when it was built.

**Not exercised:** no RKE2 version upgrade was performed on the original
platform, which was built and validated at a single pinned version. The
procedure above follows the upstream manual upgrade path; the architecture's
own constraints around it are what this runbook adds. Treat the first upgrade
as an exercise to rehearse rather than a routine already proven here.
