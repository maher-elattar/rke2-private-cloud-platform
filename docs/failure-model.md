# Failure model

What happens when each part of the platform fails: what keeps working, what
stops, what is already in place, and what still has to be proven.

**Read this first:** nothing in the *Future validation* column has been
executed. The behaviours described are derived from the architecture and from
component documentation, not from observed failure tests. Distinguishing the
two is the point of this document — an untested failure model is a set of
predictions, and calling them predictions is what makes them useful.

---

## Summary

| # | Failure | Cluster serving? | Data at risk? | Manual action needed? |
| --- | --- | --- | --- | --- |
| 1 | One physical host lost | Yes | No | Eventually — restore capacity |
| 2 | One RKE2 node lost | Yes | No | Eventually — restore capacity |
| 3 | One etcd member lost | Yes | No | Eventually — restore the member |
| 4 | Two nodes lost | **No** | Yes, if the wrong two | Yes — quorum recovery |
| 5 | Pod fabric lost | Partially | Yes — rebuild risk | Yes |
| 6 | Control fabric lost | **No** | No | Yes |
| 7 | Load balancer lost | Internally yes, externally no | No | Yes |
| 8 | MTU mismatch | Appears to, then does not | No | Yes |
| 9 | Longhorn replica lost | Yes | Reduced redundancy | Usually no |
| 10 | Storage corruption | Yes | **Yes — no recovery path** | Yes |

---

## 1. One physical host is lost

*Power loss, hardware fault, hypervisor crash, or the host being taken down
for maintenance.*

**Expected effect.** One failure domain disappears: one hypervisor, one RKE2
VM, one etcd member, one Traefik instance, and every Longhorn replica on that
node's disk.

**What continues.**

- etcd retains quorum (2 of 3) and the API server accepts writes.
- The remaining two nodes schedule and run workloads.
- The load balancer's TCP health checks fail for the lost node and stop
  sending it traffic; the other two continue serving on :80 and :443.
- Volumes with a replica on a surviving node stay available.
- Cilium removes the lost node's routes; pod traffic between the survivors is
  unaffected.

**What fails.**

- Pods that were running on that node are gone until rescheduled.
- Cluster capacity drops by roughly a third, on all of CPU, memory and storage.
- Any volume whose *only* attached replica was on that node must fail over.
- The cluster is now in a state where a second host loss is fatal.

**Mitigation in place.** One node per failure domain; three etcd members;
Traefik as a DaemonSet so every load-balancer backend has a local proxy; two
Longhorn replicas on different nodes.

**Future validation.** Power off one host under load. Measure: time until the
load balancer stops sending it traffic; time until pods reschedule; time until
volumes reattach; whether any request is lost.

---

## 2. One RKE2 node is lost while its host survives

*The VM crashes, `rke2-server` fails to start, or the guest OS becomes
unresponsive.*

**Expected effect.** Functionally identical to case 1 from the cluster's point
of view. The difference is entirely in recovery: the hypervisor is available,
so the VM can be restarted, its console inspected, and its disks examined
without physical access.

**What continues / what fails.** As case 1.

**Mitigation in place.** Node identity, configuration and disk mounts are all
declarative, so a restarted node rejoins with the same identity. Registration
goes through the load balancer on port 9345, so re-registration does not
depend on any particular surviving node being healthy.

**Future validation.** Stop `rke2-server`, confirm the node goes `NotReady`
and workloads move; restart it and confirm it rejoins with the same
`InternalIP` and that its etcd member catches up.

---

## 3. One etcd member is lost

*The etcd member fails while the rest of the node keeps running — corrupt
member data, disk problem, or a failed upgrade.*

**Expected effect.** Two of three members remain. Raft retains a majority, so
writes continue.

**What continues.** Everything. The API server accepts reads and writes, the
scheduler and controllers operate normally, and running workloads are
unaffected. This is the failure mode the three-node topology was chosen for.

**What fails.**

- No further etcd fault tolerance until the member is restored.
- If the loss is silent, the cluster runs indefinitely one fault from a
  quorum loss — which is why this needs monitoring rather than being noticed
  when the *next* thing breaks.

**Mitigation in place.** Three members, one per failure domain, with peer
traffic on a dedicated control fabric so replication is not competing with
workload traffic.

**Gap.** No etcd health alerting and no automated snapshots. RKE2 can take
scheduled snapshots; this was not configured in the source implementation.

**Future validation.** Stop etcd on one node and confirm writes continue;
restore the member and confirm it resynchronises; take a snapshot and restore
it into a rebuilt cluster.

---

## 4. Two nodes are lost

*Two hosts fail, a rack or power domain fails, or a maintenance error takes
two nodes at once.*

**Expected effect.** One etcd member remains. There is no majority. This is
the design limit of a three-node cluster.

**What continues.**

- Containers already running on the surviving node keep running — the kubelet
  does not stop pods because the API server is unreachable.
- Traefik on the surviving node still serves traffic for backends that are
  local to it.
- Data on the surviving node's disk is intact.

**What fails.**

- etcd is read-only at best. No writes, no scheduling, no rescheduling, no
  new deployments, no scaling, no volume attach or detach.
- Any volume with no replica on the survivor is unavailable.
- `kubectl` is effectively unusable for anything that changes state.

**Mitigation in place.** Physical separation makes a correlated double failure
less likely. That is the extent of it — this scenario is accepted as beyond
the design point, not defended against.

**Recovery.** Restoring one of the failed members is the fast path. Failing
that, recovery requires forcing a new single-member cluster from surviving
etcd data and rejoining the others — a documented but destructive procedure
that has not been rehearsed here.

**This is also the reason for two Longhorn replicas rather than three.** In
the state where the third replica would matter, the platform is not serving
anyway. See [storage-design.md](storage-design.md).

**Future validation.** Rehearse quorum recovery from a snapshot in a
throwaway lab and record the actual runbook and the actual duration.

---

## 5. The pod fabric is lost

*The L2 segment carrying `10.10.2.0/24` fails, or the VLAN is
misconfigured, or the interface goes down on one node.*

This is the failure mode created by choosing native routing, and it deserves
the most attention.

**Expected effect.** Cross-node pod traffic stops. There is no overlay to fall
back to, because there is no tunnel — the routes point at next hops that are
no longer reachable.

**What continues.**

- The control plane. etcd, the API server and kubelets are on the control
  fabric and are unaffected.
- Pod-to-pod traffic *within* a node.
- Traefik still accepts connections on :80 and :443 — but can only reach
  backends on its own node.
- The cluster looks healthy in `kubectl get nodes`, which is what makes this
  confusing.

**What fails.**

- Cross-node pod traffic, and therefore any Service whose selected backend is
  remote. Requests succeed or fail depending on which endpoint eBPF picks,
  producing intermittent failures rather than a clean outage.
- Longhorn replication between nodes. Volumes may degrade; a rebuild triggered
  in this state will not complete.
- Cilium health checks between nodes.

**Mitigation in place.** The fabric is a single, simple L2 segment with no
routing to go wrong. Same-node traffic continues to work. That is all — this
dependency is accepted, not eliminated.

**Gap.** Nothing detects this. There is no probe on inter-node pod-fabric
reachability, so the first signal is intermittent application errors.

**Future validation.** Take the pod-fabric interface down on one node and
observe: how long until Cilium marks the peer unreachable, what Hubble shows,
how Longhorn responds, and what an end user experiences. Then build the
monitoring that makes this detectable in under a minute.

---

## 6. The control fabric is lost

*The L2 segment carrying `10.10.1.0/24` fails.*

**Expected effect.** The nodes cannot reach each other's API or etcd
endpoints, and the load balancer cannot reach any node.

**What continues.**

- Running containers keep running.
- Pod-to-pod traffic on the pod fabric is unaffected.
- Egress through `eth0` still works.

**What fails.**

- etcd peer replication → quorum loss → the control plane stops accepting
  writes.
- All external access: the API through :6443 and all application traffic
  through :80/:443, because the load balancer's backends are control-fabric
  addresses.
- Node registration and re-registration.

**Assessment.** This is more severe than losing the pod fabric. It is a total
external outage plus a control-plane outage, where pod-fabric loss is a
partial data-plane outage.

**Mitigation in place.** None specific. Both fabrics are single L2 segments
with no redundant path.

**Future validation.** Establish how quickly quorum is lost and how the
cluster behaves on recovery — in particular whether etcd resynchronises
cleanly or requires intervention.

---

## 7. The load balancer fails

**Expected effect.** The cluster's single external entry point disappears.

**What continues.** Everything inside the cluster. Nodes keep running,
workloads keep running, pods keep talking, storage keeps replicating, and etcd
keeps its quorum. This is purely an ingress and access failure.

**What fails.**

- All public application traffic.
- API access via the load-balanced endpoint, and therefore most `kubectl`,
  CI and automation.
- Node registration on :9345 — an existing node restarting cannot rejoin.
- **Cilium's API endpoint.** Cilium is configured to reach the API through the
  load balancer's private address. A Cilium agent restarting while the load
  balancer is down cannot bootstrap. This makes the load balancer a
  dependency of the *data plane*, not only of the edge.

**Mitigation in place.** Managed load balancers are typically internally
redundant, and direct node access remains possible for an operator with
another path in. That is the extent of it.

**Gap.** Single point of failure for external access, with a non-obvious
coupling into CNI bootstrap. Documented alternatives — a second endpoint, DNS
failover, or pointing Cilium at a locally-reachable API endpoint — were not
implemented.

**Future validation.** Remove the load balancer from the path and confirm
exactly which internal operations degrade, especially Cilium agent restart
behaviour.

---

## 8. MTU mismatch

*One hop in the path — hypervisor VLAN interface, bridge, guest interface, or
the Cilium setting — is configured differently from the rest.*

**Expected effect.** Silent packet loss for large frames only.

**What continues.** Almost everything you would use to check. `ping` succeeds.
DNS resolves. TCP handshakes complete. Small HTTP requests return `200`.
Health checks pass. Nodes report `Ready`.

**What fails.** Anything moving a large payload: a `POST` with a big body,
container image layer pulls, database replication, Longhorn rebuilds. These
hang or time out rather than erroring cleanly.

**Why this is worse than it sounds.** The symptom presents at the application
layer, on some requests and not others, with a healthy-looking cluster
underneath. Debugging effort goes to the application first, then the service
mesh or ingress, and reaches the network last.

**Mitigation in place.** A single MTU value applied consistently at all four
layers, and a direct test:

```bash
ping -M do -s 1372 10.10.2.12
```

**Gap.** The test is manual and run once. It is not a monitored property and
not asserted after any change.

**Future validation.** Assert the MTU path in CI after every deployment, and
deliberately break one hop in a lab to characterise exactly what the failure
looks like from a user's perspective.

---

## 9. A Longhorn replica is lost

*A storage disk fails, or a node holding one of two replicas is lost.*

**Expected effect.** The volume continues from its surviving replica. Longhorn
schedules a rebuild onto another eligible node.

**What continues.** The workload. Reads and writes proceed against the
remaining replica; there is no interruption visible to the application if the
surviving replica is the one it was already using.

**What fails.**

- Redundancy for that volume, until the rebuild completes. During this window
  a second failure loses the data.
- Performance may degrade if `dataLocality` had kept a local replica and the
  survivor is now remote.
- The rebuild itself is sustained I/O on the surviving disks and sustained
  traffic on the pod fabric — during a period when the cluster is already at
  reduced capacity.

**Mitigation in place.** Two replicas on different failure domains;
`replicaAutoBalance: best-effort` so replicas redistribute as capacity
allows; a third node available as a rebuild target.

**Gap.** Nothing alerts on a degraded volume. Capacity is unmonitored, so a
rebuild can fail for lack of space with no advance warning.

**Future validation.** Fail a disk with a volume attached and measure rebuild
duration, application-visible impact, and pod-fabric utilisation during the
rebuild.

---

## 10. Storage corruption

*Filesystem corruption, a bad application migration, ransomware, or an
accidental mass deletion.*

**Expected effect.** The corruption is replicated. Both copies are faithful
copies of the wrong data.

**What continues.** Everything, mechanically. The cluster is healthy, the
volume is attached, the replicas are consistent with each other. Nothing
alerts, because nothing is broken from the storage layer's point of view.

**What fails.** The data. Completely, and with no recovery path.

**Mitigation in place.** `reclaimPolicy: Retain` protects against exactly one
variant of this — an accidental `kubectl delete pvc` leaves the
PersistentVolume and its data behind. It does nothing about corruption written
*into* a live volume.

**Gap — this is the platform's most serious one.** There is no backup target,
no volume snapshots, no etcd snapshots, and therefore no point-in-time
recovery of any kind. Replication is not backup: it protects against hardware
failure and against nothing else. See
[storage-design.md](storage-design.md).

**Future validation.** Not "validation" so much as required work: configure a
backup target, schedule volume backups and etcd snapshots, then rehearse a
restore and record how long it takes.

---

## Cross-cutting gaps

Independent of any single failure:

| Gap | Effect | Phase |
| --- | --- | --- |
| No monitoring or alerting | Every failure above is detected by a person noticing, not by a system reporting | v0.3 |
| No backups (volumes or etcd) | Several scenarios have no recovery path at all | v0.3 |
| No rehearsed recovery procedures | Recovery times are unknown; the procedures are untested | v0.3 |
| No chaos or failure testing | This entire document is prediction rather than observation | v0.3 |
| No resource quotas | A tenant workload can starve a control plane sharing its node | v0.2 |
| No NetworkPolicy | A compromised pod can reach every other pod and Service | v0.2 |

The first and last rows compound the rest. Undetected failures persist until
something else breaks, and the second failure is the one that gets
investigated.

---

## What "validated" means in this repository

Throughout this documentation:

- **Implemented** — deployed and running in the source environment.
- **Validated** — a specific command was run and its output checked. The
  commands are listed in [case-study.md](case-study.md).
- **Predicted** — derived from the architecture and component documentation.
  Everything in the *Future validation* sections above is in this category.

No failure scenario in this document has been tested. Building that test
suite is [v0.3](../ROADMAP.md) work, and it is the difference between a
design that should survive a node loss and a platform known to.
