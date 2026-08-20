# Traffic flows

Four packet paths through the platform, hop by hop. Together they cover
everything that moves: public traffic in, workload traffic across, service
resolution, and operator traffic in through a private path.

All addresses are synthetic; see [`config/examples/lab.yaml`](../config/examples/lab.yaml).

---

## Flow 1 — External HTTPS request

A client on the internet requests `https://app.example.com/`.

<!-- diagram:gateway-request-path -->

```mermaid
flowchart LR
  c1["Client<br/>SNI app.example.com"]
  c2["External L4 load balancer<br/>:443 to node :443"]
  c3["Traefik · hostNetwork<br/>binds the node's<br/>own :80 and :443"]
  c4["ClusterIP Service<br/>resolved through<br/>EndpointSlices"]
  c5["Backend pod<br/>on any node, reached by<br/>Cilium native routing"]

  c1 --> c2 --> c3 --> c4 --> c5

  g1["GatewayClass traefik<br/>cluster operator<br/>which controller<br/>implements Gateways"]
  g2["Gateway platform-gateway<br/>platform operator<br/>listeners · hostname · TLS<br/>allowedRoutes from Same"]
  g3["HTTPRoute<br/>application tenant<br/>paths · headers<br/>backendRefs"]

  g1 -.->|"implemented by"| c3
  g2 -.->|"listener and TLS"| c3
  g3 -.->|"selects the backend"| c4

  classDef extStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef workStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  classDef apiStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  classDef tenantStyle fill:#f1ecfa,stroke:#5f4a9b,stroke-width:2px,color:#1d1533
  class c1,c2 extStyle
  class c3,c4,c5 workStyle
  class g1,g2 apiStyle
  class g3 tenantStyle
```

<!-- /diagram:gateway-request-path -->

```text
Client
  ↓  DNS: app.example.com → 203.0.113.10
External load balancer :443
  ↓  TCP forward to a healthy backend
Node control address :443  (10.10.1.11 / .12 / .13)
  ↓  host network socket
Traefik (DaemonSet, hostNetwork)
  ↓  SNI + Host → Gateway listener
Gateway  platform-gateway  (https listener)
  ↓  TLS terminated using the referenced Secret
HTTPRoute
  ↓  path / hostname match → backendRef
ClusterIP Service  app-svc
  ↓  Cilium eBPF service map → backend pod IP
Pod  (possibly on a different node → Flow 2 carries it)
```

### Hop by hop

**1. DNS → load balancer.** The application hostname resolves to the load
balancer's public address. Nothing about the cluster is in DNS.

**2. Load balancer → node :443.** Pure TCP forwarding to one of the three
control-fabric addresses. The load balancer does not terminate TLS, does not
parse HTTP, and does not know about hostnames — so its health check must be
TCP. An HTTP probe here produces false negatives against a healthy proxy,
because Traefik answers by hostname and the probe has no meaningful one.

**3. Node :443 → Traefik.** Traefik runs as a DaemonSet with `hostNetwork:
true` and binds the node's real ports 80 and 443. There is no Kubernetes
Service in front of it and no NodePort layer: the load balancer already
forwards the standard ports, so an extra indirection would add a hop without
adding anything.

This is also why RKE2's bundled ingress controller is disabled — two
host-network controllers cannot both bind port 443 on the same node.

Binding a privileged port as a non-root user needs `CAP_NET_BIND_SERVICE`
attached to the binary itself: an init container copies the Traefik binary
into a writable volume, `setcap` applies the capability, and the main
container runs unprivileged. `allowPrivilegeEscalation: true` is required —
not to gain privilege, but because `no_new_privs` would otherwise prevent the
file capability from taking effect at exec.

**4. Traefik → Gateway.** Traefik matches the TLS SNI and `Host` header
against the hostnames declared on `Gateway` listeners. The `Gateway` owns the
listener, the hostname, the TLS configuration and which namespaces may attach
routes.

**5. TLS termination.** The `https` listener references a Kubernetes Secret
containing the certificate and key. cert-manager writes and renews that
Secret; see Flow 1b.

**6. Gateway → HTTPRoute.** The `HTTPRoute` supplies the application's own
routing rules — path prefixes, header matches, backend services. Only routes
from namespaces the Gateway permits may attach. In the source implementation
this was `allowedRoutes.namespaces.from: Same`, so a route in one namespace
cannot silently insert itself into another namespace's entry point.

**7. HTTPRoute → Service.** Traefik resolves the backend through
EndpointSlices to a set of live pod addresses. Traefik's ServiceAccount needs
explicit `get/list/watch` on `discovery.k8s.io/endpointslices` for the Gateway
provider — a permission gap found during the original build.

**8. Service → Pod.** If the selected pod is on another node, Flow 2 carries
it across the pod fabric. The request that arrived on `rke2-cp-01` can be
served by a pod on `rke2-cp-03` without anything special happening.

### Flow 1b — Certificate issuance (ACME HTTP-01)

This runs once per hostname, then again before each renewal.

```text
Certificate created
  ↓
cert-manager creates an ACME Order and Challenge
  ↓
cert-manager creates a temporary HTTPRoute
  ↓  attaches to the http listener of platform-gateway
Challenge token becomes reachable at
    http://app.example.com/.well-known/acme-challenge/<token>
  ↓  through the same public edge as Flow 1, on port 80
ACME certificate authority validates
  ↓
Certificate issued → written to a TLS Secret
  ↓
Temporary HTTPRoute removed
```

Two details make this work:

**The naming contract.** A shared `ClusterIssuer` attaches its solver route to
a `Gateway` in the requesting namespace, which means it must know that
Gateway's name and its HTTP listener name in advance. Every tenant Gateway is
therefore named `platform-gateway` with a listener named `http`. This is a
platform convention, and the right long-term owner of it is whatever creates
tenant namespaces — not a human remembering it.

**The bootstrap loop.** The `https` listener cannot initialise without the
TLS Secret; the Secret does not exist until validation succeeds; validation
needs a route attached to a Gateway that has not initialised. The loop is
broken with `cert-manager.io/issue-temporary-certificate: "true"`, which
creates a placeholder Secret immediately so the listener can come up, the
challenge route can attach, and the real certificate can replace the
placeholder.

Staging is used before production. Production ACME endpoints enforce rate
limits, and a routing mistake against production turns one problem into two.

---

## Flow 2 — Cross-node pod to pod

Pod A on `rke2-cp-01` (`10.42.0.25`) sends to Pod B on `rke2-cp-02`
(`10.42.4.30`).

<!-- diagram:network-routing -->

```mermaid
flowchart TB
  subgraph crossNode["Cross-node pod to pod · native routing"]
    direction TB
    a1["Pod A on rke2-cp-01<br/>10.42.0.25"]
    a2["Cilium eBPF datapath<br/>policy and identity<br/>no encapsulation"]
    a3["Linux routing table<br/>10.42.4.0/22 via 10.10.2.12 dev eth2<br/>installed by autoDirectNodeRoutes"]
    a4["eth2 · pod fabric · MTU 1400<br/>the original IP packet, unchanged"]
    a5["Cilium eBPF on rke2-cp-02<br/>destination is a local endpoint"]
    a6["Pod B on rke2-cp-02<br/>10.42.4.30"]
    a1 --> a2 --> a3 --> a4 --> a5 --> a6
    na["Absent by design<br/>no VXLAN or Geneve header<br/>no tunnel endpoint state<br/>no encapsulation MTU tax"]
  end

  subgraph clusterIP["ClusterIP to backend · eBPF service forwarding"]
    direction TB
    b1["Client pod<br/>connect() to 10.43.5.20:80"]
    b2["eBPF socket hook<br/>intercepts before the<br/>packet is built"]
    b3["eBPF service map · O(1) lookup<br/>key 10.43.5.20 TCP 80<br/>value 10.42.0.50 · 10.42.4.30"]
    b4["Backend selected<br/>destination rewritten in place"]
    b5["Local delivery, or the<br/>path on the left if remote"]
    b6["Backend pod<br/>10.42.4.30:8080"]
    b1 --> b2 --> b3 --> b4 --> b5 --> b6
    nb["Absent by design<br/>no KUBE-SERVICES, KUBE-SVC<br/>or KUBE-SEP chains<br/>no linear traversal per connection"]
  end

  classDef podStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef kernStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  classDef wireStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  classDef negStyle fill:#fbeceb,stroke:#a4443c,stroke-width:2px,color:#3d1512
  class a1,a6,b1,b6 podStyle
  class a2,a5,b2,b3,b4 kernStyle
  class a3,a4,b5 wireStyle
  class na,nb negStyle

  style crossNode fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
  style clusterIP fill:#fbfbfc,stroke:#c2cad4,stroke-width:1px,color:#12212f
```

<!-- /diagram:network-routing -->

```text
Pod A  10.42.0.25
  ↓  packet leaves the pod's veth
Cilium eBPF datapath on rke2-cp-01
  ↓  policy and identity applied; no encapsulation
Linux routing table
  ↓  10.42.4.0/22 via 10.10.2.12 dev eth2
eth2  (pod fabric, MTU 1400)
  ↓  Ethernet frame, src MAC cp-01, dst MAC cp-02
Pod fabric L2 segment  10.10.2.0/24
  ↓  frame delivered; the inner IP packet is never inspected
eth2 on rke2-cp-02  (10.10.2.12)
  ↓
Cilium eBPF datapath on rke2-cp-02
  ↓  destination is a local endpoint
Pod B  10.42.4.30
```

### What is notable about this path

**The IP packet is never modified.** Source `10.42.0.25` and destination
`10.42.4.30` are the same at every hop. `ipv4NativeRoutingCIDR` suppresses
masquerading for pod-to-pod traffic, so Pod B sees Pod A's real address.

**The route is an ordinary Linux route.** It was installed by Cilium's
`autoDirectNodeRoutes`, but there is nothing special about it — `ip route`
shows it, and it resolves because `10.10.2.12` is directly reachable on the
shared L2 segment.

**Zero added headers.** No outer Ethernet, IP, UDP or VXLAN header. The full
1400-byte MTU is available to the workload rather than ~1350.

**The fabric is deliberately unintelligent.** It forwards frames between node
MAC addresses. It has no knowledge of `10.42.0.0/16` and needs none. All the
routing, policy and load balancing intelligence lives in Cilium and the kernel
on each node.

**Verification:**

```bash
tcpdump -ni eth2 net 10.42.0.0/16
```

Real pod addresses in the capture mean the datapath is native. An outer UDP
header would mean an overlay is in use.

---

## Flow 3 — ClusterIP to backend pod

A pod connects to a Service IP: `10.43.5.20:80`.

```text
Client pod calls connect(10.43.5.20:80)
  ↓
Cilium eBPF socket hook intercepts the syscall
  ↓  before the packet is constructed
eBPF service map lookup — O(1)
     key    {10.43.5.20, TCP, 80}
     value  10.42.0.50:8080
            10.42.4.30:8080
            10.42.8.10:8080
  ↓
Backend selected; destination rewritten in place
  ↓  dst becomes 10.42.4.30:8080
If local  → delivered directly on this node
If remote → Flow 2 carries it across the pod fabric
  ↓
Backend pod  10.42.4.30:8080
```

### What is notable about this path

**Translation happens at the socket, not the wire.** The eBPF program runs on
the `connect()` syscall, so the packet is built with the real backend address
from the start. There is no DNAT step later in the netfilter path.

**No iptables involvement whatsoever.** There are no `KUBE-SERVICES`,
`KUBE-SVC-*` or `KUBE-SEP-*` chains, because kube-proxy is not running. The
lookup is a hash-map read, not a linear chain traversal, and its cost does not
grow with the number of Services.

**DNS resolution is the same mechanism.** `app-svc.default.svc.cluster.local`
resolves via CoreDNS at `10.43.0.10` — itself a Service IP, reached through
this same eBPF path.

**Verification.** A single request exercises the whole chain:

```bash
kubectl run curl-test --rm -it --image=curlimages/curl --restart=Never -- \
  curl -I http://app-svc.default.svc.cluster.local
```

A `200` proves CoreDNS resolution, Service IP allocation, eBPF service
forwarding, endpoint selection, and — if the chosen backend is remote —
cross-node native routing, all at once.

---

## Flow 4 — Operator to a private Kubernetes service

An administrator on an authorised device reaches an internal service — a
storage UI, a flow-observability UI, a database console — that has no public
hostname.

<!-- diagram:private-access -->

```mermaid
flowchart LR
  subgraph publicPath["Public edge · tenant application traffic"]
    direction TB
    u1["Any internet client"]
    u2["External load balancer<br/>:80 and :443"]
    u3["Traefik and Gateway API<br/>hostname-routed, TLS terminated"]
    u4["Tenant application services<br/>published deliberately"]
    u1 --> u2 --> u3 --> u4
  end

  subgraph privatePath["Private administrative path"]
    direction TB
    d1["Authorised device<br/>enrolled mesh peer<br/>in the admin group"]
    d2["Private mesh overlay<br/>identity-based policy"]
    d3["Mesh router pod<br/>ip_forward = 1 · NET_ADMIN<br/>advertises 10.42.0.0/16<br/>and 10.43.0.0/16"]
    d4["Cluster-internal networks<br/>Pod CIDR 10.42.0.0/16<br/>Service CIDR 10.43.0.0/16"]
    s1["Storage UI<br/>ClusterIP only"]
    s2["Flow observability<br/>ClusterIP only"]
    s3["Internal APIs<br/>ClusterIP only"]
    d1 --> d2 --> d3 -->|"forwards and SNATs"| d4
    d4 --> s1
    d4 --> s2
    d4 --> s3
  end

  blocked["Internet client reaching for<br/>an administrative service"]
  blocked -.->|"no route exists to follow"| d4

  classDef pubStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
  classDef privStyle fill:#f1ecfa,stroke:#5f4a9b,stroke-width:2px,color:#1d1533
  classDef innerStyle fill:#e9f5ee,stroke:#2e7d5b,stroke-width:2px,color:#12212f
  classDef adminStyle fill:#ffffff,stroke:#41546b,stroke-width:2px,color:#12212f
  classDef warnStyle fill:#fbeceb,stroke:#a4443c,stroke-width:2px,color:#3d1512
  class u1,u2,u3,u4 pubStyle
  class d1,d2,d3 privStyle
  class d4 innerStyle
  class s1,s2,s3 adminStyle
  class blocked warnStyle

  style publicPath fill:#f7fafd,stroke:#b8cee2,stroke-width:1px,color:#12212f
  style privatePath fill:#fdfbff,stroke:#cdc0e4,stroke-width:1px,color:#1d1533
```

<!-- /diagram:private-access -->

```text
Authorised administrative device
  ↓  enrolled mesh peer, member of the admin group
Private mesh overlay
  ↓  identity-based policy: admin group → cluster networks
Mesh router pod  (namespace netbird)
  ↓  advertises 10.42.0.0/16 and 10.43.0.0/16
  ↓  net.ipv4.ip_forward = 1, capability NET_ADMIN
  ↓  source address translated to the router pod
Cluster-internal network
  ↓  Service CIDR 10.43.0.0/16 → Flow 3 → backend pod
Internal service (ClusterIP only)
```

### Hop by hop

**1. Device → mesh.** The device is an enrolled peer. Authorisation is by
identity and group membership in the mesh's own policy, not by source IP.

**2. Mesh → router pod.** One pod inside the cluster acts as the routing peer
and advertises the pod and Service CIDRs, so a route to `10.43.0.0/16` appears
on the operator's machine. This is what makes the model scale: adding an
internal service requires no access-path work at all, because the route to the
network it lives on already exists.

**3. Forwarding.** The router pod receives packets addressed to *other*
destinations and forwards them, which requires `net.ipv4.ip_forward=1` in the
pod's sysctls. Without it the packet arrives and stops. Managing the peer's
interface and routes inside the pod network namespace requires `NET_ADMIN`.

**4. Source translation.** Forwarded traffic is masqueraded to the router
pod's own address. Without it, a backend pod would receive a packet from a
mesh address and have no route to reply — nothing in the cluster routing table
knows the mesh address space. Rewriting the source means the destination
replies to an address it already knows how to reach.

**5. Into the cluster.** From the router onward this is Flow 3: an ordinary
ClusterIP resolution through the eBPF service map.

### Why this instead of the alternatives

| Alternative | Why not |
| --- | --- |
| `kubectl port-forward` per service | Fine for one check. Not an access model — one session per service, per person, per time |
| Publish admin UIs through Traefik | Turns internal management surfaces into internet-facing ones, then requires authentication to be added and maintained for each |
| NodePort or a bastion host | Another exposed surface to secure, and the routes still have to be built |

The distinguishing property is stated on the diagram:

> **Not exposed through the public edge.**

These services have no `Gateway`, no `HTTPRoute` and no public hostname. From
the internet there is no route to them at all — the boundary is the absence of
a path, not a rule that could be misconfigured.

### What this path costs

The router pod holds `NET_ADMIN` and forwards into two entire cluster CIDRs.
It is network infrastructure rather than an application, and it is a
correspondingly high-value target. Its enrolment key is a credential that must
never enter version control. See [security-model.md](security-model.md).

---

## Diagnosing these paths

Each flow fails in ways that look alike from the outside. The commands that
distinguish them:

| Symptom | First check | What it distinguishes |
| --- | --- | --- |
| Load balancer reports a backend unhealthy | `ss -lntp \| egrep ':80\|:443'` on the node | Nothing bound (capability chain) vs bound but probe misconfigured (HTTP probe against hostname routing) |
| Gateway never becomes ready | `kubectl describe gateway` / `describe certificate` | Missing TLS Secret vs listener misconfiguration |
| Large requests hang, small ones succeed | `ping -M do -s 1372 <peer>` | MTU mismatch vs application fault |
| Cross-node pod traffic fails | `ip route \| grep 10.42`, then `tcpdump -ni eth2` | Missing routes vs L2 fabric problem |
| Service IP unreachable | `cilium status --verbose` | eBPF program state vs endpoint selection |
| Mesh route exists but connection times out | `tcpdump -ni any 'host <target>'` inside the router's namespace | No packets → mesh policy; packets in, none out → forwarding or capability; packets out, no reply → masquerade or return route |

The last row is the most useful entry in this table. From the operator's
machine all three of those failures present identically as a timeout, and only
a capture at the router distinguishes them.

Attaching a debug container to the router pod's namespace — rather than
launching an unrelated pod — matters, because it puts the tooling in the same
network environment as the process being diagnosed:

```bash
NBPOD=$(kubectl -n netbird get pod -l app=netbird-router \
  -o jsonpath='{.items[0].metadata.name}')

kubectl -n netbird debug -it pod/$NBPOD \
  --image=nicolaka/netshoot --target=netbird -- bash
```
