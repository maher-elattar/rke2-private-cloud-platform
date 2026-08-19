# Case study

An engineering account of building the platform this repository reconstructs:
what the constraints were, which decisions were load-bearing, what actually
broke, and what I would do differently.

Written from the perspective of the engineer who built it. All identifiers,
addresses and hostnames here are the synthetic public equivalents — see
[`config/examples/lab.yaml`](../config/examples/lab.yaml).

---

## Problem

An organisation running a small estate of dedicated physical servers needed
Kubernetes: somewhere to run internal services and customer-facing web
workloads, with persistent state, automatic TLS, and a real high-availability
story rather than a single node with a good backup.

The requirement that shaped everything was that this had to be **a platform,
not a cluster**. A cluster schedules pods. A platform gives an application a
stable public hostname with a valid certificate, storage that survives the pod
using it, and a boundary that lets one team operate inside it without holding
cluster-wide permissions. The gap between those two things is where most of
the engineering went.

It also had to be understandable. This was going to be operated by a small
team, which rules out designs whose failure modes require reading a vendor's
internals to explain.

---

## Constraints

| Constraint | Consequence |
| --- | --- |
| Three physical machines | Three is the minimum for etcd fault tolerance and the maximum available. The topology was determined before any software choice |
| No cloud provider integration | No cloud-controller-manager, so no automatic `LoadBalancer` Services and no cloud block storage. Both had to be solved explicitly |
| Private networking is VLAN-backed L2 between the hosts | Enabled a routing choice that would not be available across L3 boundaries |
| A managed L4 load balancer was available | Gave a stable API and registration endpoint, and became a bootstrap dependency in a way that was not obvious at design time |
| Small operating team | Favoured fewer moving parts and observable behaviour over sophistication |
| Existing hypervisor estate (Proxmox) | Nodes are VMs, so the failure domain is the physical host and not the VM |

---

## Requirements

1. Survive the loss of one physical machine without losing the cluster.
2. Prevent workload traffic from destabilising the control plane.
3. Give applications a public HTTPS endpoint with certificates that renew
   themselves.
4. Provide persistent storage that survives pod rescheduling and node loss.
5. Keep administrative interfaces off the public internet.
6. Let a tenant operate inside a namespace without cluster-wide rights.

---

## Architecture

```text
Internet
   ↓
External L4 load balancer  (:6443 :9345 :80 :443, TCP health checks)
   ↓
Control fabric — VLAN, MTU 1400
   ↓
Three Proxmox hosts, one RKE2 server VM each
   │   RKE2 server + embedded etcd
   │   Cilium — native routing, eBPF kube-proxy replacement, Hubble
   │   Traefik — DaemonSet, hostNetwork :80/:443, Gateway API only
   │   Longhorn — dedicated disk per node
   ↓
Pod fabric — VLAN, MTU 1400
   pod-to-pod traffic and storage replication
```

Full detail: [architecture.md](architecture.md).

---

## Failure domains

The single most consequential decision was also the simplest: **one RKE2 VM
per physical host, never two.**

etcd needs a majority. Three members means the majority is two, so one may be
lost. Two members on one machine means that machine's failure takes two of
three — no majority, no writes, cluster down. The three separate machines are
the entire mechanism; violating the rule turns a fault-tolerant cluster into a
more expensive single point of failure.

This is why the design starts at *physical placement* rather than at
Kubernetes. Everything above it inherits the failure domain boundary, and
several later decisions — how many storage replicas, where the load balancer
attaches, what a rebuild costs — are downstream of it.

---

## Network design

Three networks, three roles:

| Interface | Role | MTU |
| --- | --- | --- |
| `eth0` | NAT egress — image pulls, updates, outbound calls | 1500 |
| `eth1` | Control — API, supervisor, etcd, kubelet, ingress from the edge | 1400 |
| `eth2` | Pod fabric — pod-to-pod, storage replication | 1400 |

The control/pod split exists because the two traffic classes have opposite
characteristics. etcd is low-bandwidth and latency-sensitive; pod traffic is
bursty and high-volume. On a shared interface, a data migration can delay etcd
heartbeats, delayed heartbeats trigger leader elections, and leader election
storms present as general cluster instability. That is an expensive thing to
trace back to a batch job, and the separation removes the failure mode rather
than mitigating it later.

Making the separation real required splitting node identity:

```yaml
node-ip: 10.10.2.11             # pod fabric — Kubernetes InternalIP
advertise-address: 10.10.1.11   # control fabric — API server address
```

Point both at the same interface and the second fabric exists but carries
nothing. `kubectl get nodes -o wide` showing pod-fabric addresses in the
`INTERNAL-IP` column is the check that the design is actually in effect.

One more thing about ordering that turned out to matter more than expected:
**the network roles were built before Kubernetes existed.** Neither RKE2 nor
Cilium created these segments. Kubernetes inherited a topology that already
had a distinct control path and data path, which made the CNI configuration a
description of reality rather than an attempt to impose structure on a flat
network.

Detail: [network-design.md](network-design.md).

---

## The native-routing decision

Cilium was configured without any tunnel:

```yaml
routingMode: native
autoDirectNodeRoutes: true
ipv4NativeRoutingCIDR: "10.42.0.0/16"
nodePort:
  directRoutingDevice: eth2
```

The reasoning is short: the three nodes already share an L2 segment. VXLAN
exists to carry pod traffic across a network that cannot route pod IPs. This
network already delivers frames between the nodes directly. Adding an overlay
would cost roughly 50 bytes on every cross-node packet, encapsulation and
decapsulation CPU, and tunnel state — to solve a problem that does not exist
here.

Each node becomes a router for its own pod CIDR, and `autoDirectNodeRoutes`
installs the corresponding ordinary Linux routes:

```text
10.42.0.0/22    (direct)      cilium_host
10.42.4.0/22    10.10.2.12    eth2
10.42.8.0/22    10.10.2.13    eth2
```

The operational benefit turned out to be as valuable as the performance one.
`tcpdump -ni eth2 net 10.42.0.0/16` shows real pod source and destination
addresses. Debugging pod connectivity means reading a routing table and a
packet capture, both of which say what they mean.

**The tradeoff, stated honestly:** this makes the pod datapath depend on the
L2 fabric. Lose the segment and there is no overlay to fall back on. That is
accepted, and it is why the pod fabric belongs in the failure model as a
first-class scenario — see [failure-model.md](failure-model.md).

This is not an argument that overlays are wrong. It is an argument that an
overlay solves a problem this underlay does not have. Change the underlay and
the answer changes.

---

## eBPF service routing

kube-proxy was disabled at the distribution level and Cilium given
`kubeProxyReplacement: true`.

The performance argument is well known — an eBPF hash-map lookup is O(1) where
iptables chain traversal is O(n), and update cost is one map entry rather than
a chain rewrite. Two secondary benefits mattered as much in practice: there is
one networking system to reason about rather than two with overlapping
responsibilities, and the system that forwards traffic also reports on it
through Hubble.

The interesting part was the bootstrap dependency, which was not obvious until
it was in the way:

```text
kube-proxy is disabled
   ↓
Cilium will provide Service forwarding
   ↓
Cilium is not running yet
   ↓
there is no Service forwarding to reach the API with
```

Cilium cannot reach the Kubernetes API through the `kubernetes` Service,
because Service forwarding is what Cilium is about to provide. It needs an
endpoint that exists independently of cluster networking — which is the load
balancer's private address:

```yaml
k8sServiceHost: "10.10.0.10"
k8sServicePort: "6443"
```

That endpoint must be proven reachable **before** installing Cilium. Otherwise
every subsequent symptom looks like a CNI problem and the investigation starts
in the wrong place.

A consequence worth noticing: this makes the load balancer a dependency of the
*data plane*, not only of the edge. A Cilium agent restarting while the load
balancer is unavailable cannot bootstrap.

---

## Public application edge

Traefik runs as a DaemonSet with `hostNetwork: true`, binding the node's real
ports 80 and 443 — because that is exactly where the load balancer already
sends traffic. No Service in front, no NodePort layer.

```text
LB → node:443 → Traefik
```

rather than

```text
LB → node:32xxx → Service → Traefik
```

The tradeoff is that 80 and 443 now belong to Traefik on every node, which is
why RKE2's bundled ingress controller was disabled. Two host-network
controllers cannot both bind the same port.

**Gateway API instead of Ingress**, and Gateway API *only* — Traefik's own CRD
provider and the Ingress provider are both switched off. The reason is
ownership, not novelty. A traditional `Ingress` object mixes the hostname, the
TLS certificate, the accepted paths and the backend service into one resource,
which is fine when one team owns both the cluster and the application. It
stops being fine when the cluster is a platform:

```text
Cluster operator  →  GatewayClass   which controller implements Gateways
Platform          →  Gateway        listeners, hostnames, TLS, who may attach
Tenant            →  HTTPRoute      paths and backends, inside that boundary
```

A tenant can change where their own traffic goes without being able to
redefine the public listener or the TLS configuration.

Certificates come from cert-manager with an ACME HTTP-01 solver that uses
Gateway API. Two details are worth recording.

**The naming contract.** A shared `ClusterIssuer` attaches its temporary
challenge route to a Gateway *in the requesting namespace*, so it has to know
that Gateway's name and listener name in advance. Every tenant Gateway is
therefore named `platform-gateway` with a listener named `http`. This is a
deliberate platform convention — and the right owner of it is whatever creates
tenant namespaces, not a human remembering it.

**The bootstrap loop.** The HTTPS listener needs the TLS Secret. The Secret
needs a validated ACME challenge. The challenge needs a route attached to a
Gateway that cannot initialise without the Secret. Broken with:

```yaml
metadata:
  annotations:
    cert-manager.io/issue-temporary-certificate: "true"
```

which creates a placeholder immediately so the listener comes up, the
challenge route attaches, and the real certificate replaces the placeholder.

Staging before production, always. Production ACME rate limits mean a routing
mistake against production turns one problem into two.

---

## Persistent storage

Longhorn, on a dedicated disk per node mounted at `/var/lib/longhorn`.

The dedicated disk is not an optimisation. If a workload fills its volume and
that volume is on the root filesystem, the kubelet's working directories fill,
the container runtime cannot write, and a node that is also an etcd member and
API server starts failing. One application's storage problem becomes a
control-plane outage. A separate device makes a full disk a storage error,
which is what it is.

Mounted by filesystem UUID rather than `/dev/sdb`, because kernel device names
depend on discovery order, and with `noatime`, because a device that only ever
holds replica data has no use for access timestamps.

**Two replicas, not three.** This is the decision most often questioned, so
the reasoning in full: with three nodes, losing two means etcd has already lost
quorum. Nothing can be scheduled, nothing can be attached, the platform is not
serving. Data surviving that event does not make the platform available. So
the third replica costs 50% more capacity and a third of every write to buy
durability in a state where the system is down anyway.

The transferable principle:

> The correct replica count is not the largest available. It is the number
> that matches the failure the rest of the system can still survive.

On a five-node cluster the arithmetic is different and three is right.

**`reclaimPolicy: Retain`**, because the two failure modes are not symmetric.
With `Delete`, an accidental `kubectl delete pvc` destroys data irreversibly.
With `Retain`, the cost is that released volumes accumulate and reclaiming
capacity is a deliberate action — one PV at a time, reading each name
carefully. I would rather clean up retained storage than explain why an API
call permanently removed customer data.

A pleasing detail: Longhorn replicates using the Kubernetes node addresses,
which are on the pod fabric. So a networking decision made at the substrate
layer keeps storage rebuild traffic — which can saturate a link for a long
time — away from etcd. That was not designed for storage; the storage layer
inherited it.

---

## Private operations access

The Longhorn UI made the general problem concrete. It works perfectly as a
ClusterIP Service. Reaching it means either `kubectl port-forward` — fine
once, not an access model — or publishing it through Traefik, which turns an
administrative surface into an internet-facing one.

Neither scales. The list of internal services only grows: storage UI, flow
observability, database consoles, operator dashboards, internal APIs.

The answer was a single mesh peer running as a pod inside the cluster,
advertising the whole pod and Service CIDRs to a private mesh. Authorised
devices get a route to `10.42.0.0/16` and `10.43.0.0/16`, and internal
services stay internal.

The property that makes it the right shape: adding a new internal service
requires **no access-path work at all**. The route to the network it lives on
already exists.

Two pod settings do the actual work, and both are worth understanding rather
than copying:

- `net.ipv4.ip_forward=1` — the pod receives packets addressed to *other*
  destinations and must forward them. Without it, the packet arrives and stops.
- `NET_ADMIN` — the peer creates and manages its interface and routes inside
  the pod network namespace.

Masquerading is required for the return path. Without it, a backend pod
receives a packet from a mesh address and has no route to reply — nothing in
the cluster routing table knows the mesh address space. Rewriting the source
to the router pod means the destination replies to an address it already
knows.

---

## Validation performed

What was actually run and checked, rather than assumed. This list is the basis
for every "validated" claim in this repository.

**Network substrate**

- `ip -br addr`, `ip route` on every node
- Reachability on all three networks between all three nodes
- Outbound internet through the NAT interface
- `ping -M do -s 1372 <peer>` — 1400-byte path with fragmentation disabled

**Cluster and API**

- `curl -k https://<lb-private>:6443/readyz` and the public address → `ok`,
  before installing Cilium
- All three nodes `Ready`
- `kubectl get nodes -o wide` — `INTERNAL-IP` on the pod fabric for all three

**Cilium datapath**

- `kubectl -n kube-system get pods | grep -i kube-proxy` → no output
- `cilium status --verbose`
- `ip route | grep 10.42` → remote pod CIDRs via peer pod-fabric addresses on
  the pod interface
- `tcpdump -ni eth2 net 10.42.0.0/16` during a cross-node pod ping → real pod
  IPs, no VXLAN outer header
- Two pods pinned to different nodes, pinged across
- ClusterIP + cluster DNS request → `HTTP/1.1 200 OK`, exercising CoreDNS,
  Service allocation, eBPF forwarding and cross-node routing in one call

**Edge and TLS**

- Gateway API CRDs present via `kubectl get crd | grep gateway.networking.k8s.io`
- `ss -lntp | egrep ':80|:443'` on a node — proving the host port is bound,
  which "pod is Running" does not
- `kubectl auth can-i get endpointslices.discovery.k8s.io --as <traefik SA>`
  → `yes`
- ACME challenge served: `curl --resolve <host>:80:<lb-ip>
  http://<host>/.well-known/acme-challenge/<token>` → `200`
- HTTPS through the full path after the certificate went `Ready`
- Staging → production issuer promotion, with the intermediate ACME objects
  cleared to force reissuance

**Storage**

- Longhorn's own node and disk view via `kubectl -n longhorn-system get
  nodes.longhorn.io`
- Settings read *back from the cluster* rather than trusted from the values
  file — the values file records what was requested, the settings record what
  was accepted
- Platform StorageClass is default, with `Retain`
- PVC `Bound`, pod writes, pod deleted, replacement pod reads the same file
  and sees both pods' entries

**Private access**

- `netbird status -d` from inside the router pod
- An ephemeral debug container attached to the router pod's namespace,
  reaching an internal ClusterIP service → `200`
- From an authorised device: `ip route get <service-ip>` and a successful
  request to a ClusterIP that is not published anywhere

Two habits in that list are worth extracting. **Testing at the layer that
proves the property**, not the layer that suggests it: a `Running` pod does not
prove a host port is bound; a `Bound` PVC does not prove data persists. And
**reading state back from the system** rather than from the file that
requested it.

---

## Difficult engineering and debugging discoveries

The failures worth keeping, because in each one the symptom pointed at the
wrong layer.

### The load balancer reported port 80 unhealthy while Traefik was fine

An HTTP health check sends a real HTTP request. Traefik routes by hostname. A
`GET /` with whatever `Host` header the load balancer chose can correctly
return `404` from a completely healthy proxy — and the load balancer reads the
status code as a dead backend.

The fix was to use TCP health checks for 80 and 443. The question a health
check should answer here is "is something accepting connections on this port",
and TCP answers exactly that. An HTTP probe is asking a question whose correct
answer is ambiguous.

### Traefik was Running but nothing was listening on port 80

`ss -lntp` showed no listener. The cause was the capability chain, which has
several links and fails silently at any of them:

```text
binary copied to a writable volume
   ↓
setcap cap_net_bind_service=+ep succeeds
   ↓
shared volume mounted at the right path
   ↓
NET_BIND_SERVICE present in the container
   ↓
allowPrivilegeEscalation: true so no_new_privs does not block the
file capability at exec
   ↓
Traefik binds :80
```

The `allowPrivilegeEscalation: true` link is the counter-intuitive one. It
looks like weakening security; it is what allows *one narrowly scoped file
capability* to take effect instead of running the whole proxy as root.

The general lesson: a `Running` pod proves the scheduler and the runtime were
satisfied. It proves nothing about whether the process is doing its job.

### The Gateway never became ready

The HTTPS listener depends on a TLS Secret that does not exist until ACME
validation succeeds, and validation needs a route attached to that Gateway.
A circular dependency, resolved with
`cert-manager.io/issue-temporary-certificate: "true"`.

Worth noting because it is a *design* problem rather than a misconfiguration —
no amount of checking the manifests reveals it, only understanding the
initialisation order does.

### Longhorn components stayed Pending

Every node in this cluster is a control-plane node and carries the
control-plane taint. Longhorn is not one workload — it is a manager, a driver,
a UI, a conversion webhook, an admission webhook, and a recovery backend. Each
one needs its own toleration.

Miss one and that component sits `Pending` while everything around it looks
healthy. The scheduler events say `node had untolerated taint`, which is
unambiguous once you look — the difficulty is that partial health does not
present as a failure.

### Cilium could not reach the Kubernetes API

Covered above under bootstrap. The rule that came out of it: verify
`https://<api-endpoint>:6443/readyz` before installing the CNI. There is no
value troubleshooting Cilium until the endpoint it depends on is proven
reachable.

### A mesh route existed but the destination did not answer

From the operator's machine, three completely different failures present
identically as a timeout. Only a packet capture at the router distinguishes
them:

| Capture at the router | Diagnosis |
| --- | --- |
| No packets arrive | Mesh route distribution or policy |
| Packets arrive, none leave | IP forwarding or a missing capability |
| Packets leave, no reply | Masquerade or return routing |

Attaching a debug container to the router pod's own network namespace — rather
than launching an unrelated pod and assuming the paths are equivalent — is
what makes this diagnosable:

```bash
kubectl -n netbird debug -it pod/$NBPOD \
  --image=nicolaka/netshoot --target=netbird -- bash
```

This one saved the most time of anything on the list, because it converted
"the VPN is broken" into a question with three distinguishable answers.

### The pattern across all six

Every one of these was a lower-level problem wearing a Kubernetes costume. A
proxy failing to bind was a Linux capability problem. An unhealthy backend was
an HTTP routing semantics problem. A mesh timeout was forwarding, policy, or
NAT. The Kubernetes objects were one layer of a stack, and the manifests
describe what the system *should* do.

The commands that earned their place were the ones that report what the system
*actually did*: `ss -lntp`, `ip route`, `tcpdump`, `findmnt`, `kubectl auth
can-i`, `kubectl describe`, and reading settings back out of the cluster.

---

## Tradeoffs

| Decision | Bought | Paid |
| --- | --- | --- |
| Three nodes, all servers | Fault tolerance on the hardware available; no idle capacity | Every node carries the control-plane taint; workloads compete with the control plane |
| Native routing | Full MTU, no encap CPU, readable captures, less state | Hard dependency on L2 adjacency; no fallback if the fabric fails |
| kube-proxy replacement | O(1) service lookup; one networking system; flow visibility | Kernel version requirement; explicit bootstrap dependency on an external endpoint |
| Traefik on hostNetwork | Shortest possible path from load balancer to proxy | Ports 80/443 belong to Traefik cluster-wide; the bundled ingress controller had to be disabled |
| Gateway API only | One routing model; clean ownership split | Newer API, smaller body of community examples than Ingress |
| Two storage replicas | Capacity and write efficiency matched to the failure model | No margin during a rebuild window |
| `Retain` | Accidental deletion is recoverable | Manual capacity reclamation, forever |
| Mesh router pod | Internal services stay internal; new ones need no access work | A `NET_ADMIN` pod that is network infrastructure and a high-value target |
| Separate control and pod fabrics | Control-plane stability under load | Three interfaces, two VLANs, three bridges per node to keep consistent |

---

## Known risks

Stated as risks rather than as roadmap items, because that is what they are
until they are closed.

1. **No backups.** Not of volumes, not of etcd. Corruption, ransomware,
   accidental mass deletion and site loss all have no recovery path.
   Replication protects against hardware failure and nothing else.
2. **No monitoring or alerting.** Every failure mode in
   [failure-model.md](failure-model.md) is currently detected by a person
   noticing something.
3. **The pod fabric is a single point of failure for cross-node traffic**, and
   nothing probes it. The first signal is intermittent application errors.
4. **No admission control on hostname ownership.** RBAC cannot express field
   ownership. Today namespaces are operator-created, so this is contained; the
   moment an API creates tenant resources, it is not.
5. **No NetworkPolicy.** Any pod can reach any pod or Service.
6. **No resource quotas.** A tenant workload can degrade the control plane
   sharing its node — which, since every node is a control-plane node, is
   every node.
7. **The load balancer is a single point of failure**, with a non-obvious
   coupling into CNI bootstrap.
8. **Failure scenarios are unrehearsed.** The failure model is a set of
   predictions.
9. **Mutable image tags** on a privileged pod.

---

## What I would improve

In the order I would actually do it.

**1. Backups, before anything else.** Longhorn backups to an off-site target
and scheduled etcd snapshots. Then restore both, and record how long it takes.
An untested backup is a belief.

**2. Monitoring.** Prometheus and Alertmanager, with alerts on the things this
design specifically depends on: etcd member health and quorum margin, pod
fabric inter-node reachability, MTU path validity, Longhorn volume health and
capacity, certificate expiry, and load balancer backend state.

**3. Declarative infrastructure.** The source implementation was built by hand
from a documented procedure. A procedure is a description of a system that
might exist. Terraform for hypervisor networks and VMs, Ansible for host
preparation and RKE2 configuration, Helmfile for platform components — so that
a rebuild is a command rather than a careful afternoon.

**4. Close the security gaps.** NetworkPolicy with default-deny per namespace.
Resource quotas. Encryption at rest for Secrets. Source-range restrictions on
the API and supervisor ports. Reduce the mesh router's capability set to the
minimum that works. Pin images by digest.

**5. Admission control on hostname ownership**, before any control plane
creates tenant resources programmatically.

**6. Rehearse failure.** Power off a host under load. Break the pod fabric.
Fail a disk. Restore etcd from a snapshot. Measure each one and write the
runbook from what actually happened.

**7. Reconsider the edge.** The load balancer being a data-plane dependency
via Cilium's API endpoint deserves a second look — pointing Cilium at a
locally-reachable API endpoint would remove that coupling.

The ordering is deliberate. Backups and monitoring come first because they
change the consequences of everything else being wrong.

---

## Public reconstruction roadmap

This repository is the clean-room public reconstruction. It contains no
company identifiers, no real addresses, no credentials, and no connection to
any running system.

| Phase | Contents | Status |
| --- | --- | --- |
| **v0.1** | Architecture documentation, diagrams as code, ADRs, failure and security models, this case study, configuration contract, publication-safety tooling | **Current** |
| **v0.2** | Terraform, Ansible, RKE2 bootstrap, Helmfile, platform manifests | Planned |
| **v0.3** | CI validation, idempotence checks, lab acceptance tests, failure testing, backup/restore rehearsal, evidence collection | Planned |
| **v1.0** | Clean end-to-end deployment, compatibility matrix, validated recovery, evidence bundle, stable release | Planned |

The deliberate ordering: architecture and the public/private boundary first,
automation second. Publishing automation that encodes an undocumented design —
or a leaked identifier — is harder to correct than publishing the design
first and building on it.

See [ROADMAP.md](../ROADMAP.md).
