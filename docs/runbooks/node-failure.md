# Runbook — node or machine failure

Losing one node is the failure this architecture was designed to survive. This
runbook covers confirming that, and returning to full redundancy.

**Assumes:** one node or one hypervisor lost. Two remaining nodes healthy.

**Changes:** nothing during diagnosis. Recovery replaces or rejoins a node.

---

## What should be true, and what to confirm

With one of three nodes gone:

| | Expected |
| --- | --- |
| etcd | Two of three members, quorum held, writes accepted |
| API server | Serving through the load balancer's other two backends |
| Workloads | Rescheduled onto the surviving two nodes |
| Public traffic | Served; the load balancer drops the dead backend |
| Volumes | Degraded, not lost. Replicas were placed on two different nodes |

Confirm rather than assume:

```bash
kubectl get nodes -o wide
kubectl -n kube-system exec ds/cilium -- cilium status --brief
kubectl get pods -A -o wide | grep -v Running
kubectl -n longhorn-system get volumes.longhorn.io
```

If the API is not answering with two nodes up, the problem is not the node
loss. Check the load balancer's backend health, and check whether the
*control fabric* rather than a machine is what failed — that failure looks
similar from a client and is not survivable in the same way.

---

## The failure that looks like this but is not

Two failure modes present as "the cluster is unhealthy" while `kubectl get
nodes` looks reasonable:

**Pod fabric lost.** Nodes stay `Ready`, the control plane is fine, same-node
traffic works, and cross-node service traffic fails intermittently depending on
which endpoint eBPF selects. This is the cost of native routing: there is no
overlay to fall back on.

```bash
ping -M do -s 1372 <peer-pod-fabric-address>
ip route | grep 10.42
tcpdump -ni eth2 net 10.42.0.0/16
```

**MTU mismatch after a rebuild.** A replaced node whose interface came up at
1500 will pass every quick check and fail large transfers. Test it explicitly
before returning the node to service.

Both are in [troubleshooting.md](troubleshooting.md) in more detail.

---

## Recovery — the machine is coming back

If the hypervisor and its disks are intact, start the VM and let it rejoin.

```bash
systemctl start rke2-server
kubectl wait node/<node> --for=condition=Ready --timeout=600s
```

etcd resynchronises from the surviving members. Then verify the
architecture-specific properties, because a rejoining node inherits its
identity and its MTU from configuration that may have been changed while it was
away:

```bash
kubectl get node <node> -o wide          # InternalIP on the pod fabric
ip route | grep 10.42                    # remote pod CIDRs present
ping -M do -s 1372 <peer-pod-fabric-address>
ss -lntp | egrep ':80|:443'              # edge re-bound on this host
```

Longhorn rebuilds the missing replica automatically. Watch it, because a
rebuild saturates the pod fabric:

```bash
kubectl -n longhorn-system get volumes.longhorn.io -w
```

The rebuild traffic uses the node addresses, which sit on the pod fabric, so it
does not compete with etcd. That is a networking decision from the substrate
layer still paying off several layers up — but the workloads sharing that
fabric will notice.

---

## Recovery — the machine is not coming back

The old etcd member has to be removed before a replacement can take its place,
otherwise the cluster expects a member that will never return.

### 1. Remove the dead node from Kubernetes

```bash
kubectl delete node <dead-node>
```

For RKE2 with embedded etcd, deleting the node object removes the etcd member
as well. Confirm the remaining members before continuing:

```bash
kubectl -n kube-system get pods | grep etcd
```

### 2. Rebuild the machine in its failure domain

The replacement belongs on the *same* failure domain — a different physical
host from the other two. Rebuilding onto a host that already runs a node
recreates the exact condition the topology exists to prevent, and converts a
fault-tolerant cluster into a more expensive single point of failure.

```bash
terraform -chdir=terraform/environments/example apply

ansible-playbook -i ansible/inventories/example \
  ansible/playbooks/prepare-nodes.yml --limit <new-node>

ansible-playbook -i ansible/inventories/example \
  ansible/playbooks/prepare-longhorn-disks.yml --limit <new-node> \
  -e confirm_destructive=true
```

### 3. Gate — MTU before joining

```bash
ping -M do -s 1372 <peer-pod-fabric-address>
```

Do this before the node joins, not after. A node that joins with the wrong MTU
will schedule workloads that then fail in ways that look like application bugs.

### 4. Join it

```bash
ansible-playbook -i ansible/inventories/example \
  ansible/playbooks/bootstrap-rke2.yml --limit <new-node>

kubectl wait node/<new-node> --for=condition=Ready --timeout=600s
```

### 5. Return it to storage service

```bash
kubectl label node <new-node> \
  node.longhorn.io/create-default-disk=true --overwrite

kubectl -n longhorn-system get nodes.longhorn.io
```

Replicas rebuild onto it, restoring two-copy redundancy across two failure
domains.

---

## While running degraded

Two nodes is quorum with no margin. Until the third is back:

- Do not upgrade anything. See [upgrade.md](upgrade.md) for why.
- Do not reboot a node for unrelated reasons.
- Take an etcd snapshot now, and copy it off the cluster.

```bash
rke2 etcd-snapshot save --name degraded-$(date +%Y%m%d-%H%M)
```

The window during which a second failure stops the cluster is open for as long
as recovery takes, which is the real argument for making recovery quick.

---

## Status

The expected behaviour, the quorum arithmetic and the diagnostic commands come
from this architecture's failure model — see
[../failure-model.md](../failure-model.md) for all ten scenarios.

**Partly exercised:** single-node loss and its effect on scheduling and
volumes were reasoned through and match the documented model, and pod-fabric
loss was observed during the original build. A full node replacement, including
etcd member removal and replica rebuild onto a new machine, was not performed.
Treat the replacement path as a plan to rehearse rather than a proven one.
