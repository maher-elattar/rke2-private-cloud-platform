# ADR-0008 — Private administrative access

## Status

Accepted. Implemented in the source environment.

## Context

The Longhorn UI made a general problem concrete. It works perfectly as a
ClusterIP Service — `longhorn-frontend.longhorn-system.svc.cluster.local`
resolves and responds from inside the cluster. The question was how an
operator reaches it.

The immediate options were both unsatisfactory:

- `kubectl port-forward` — fine for one check. Not an access model. One
  session per service, per person, per occasion.
- Publish it through Traefik with a `Gateway` and `HTTPRoute` — turns an
  administrative interface into an internet-facing one, then requires
  authentication to be added and maintained for it.

And the list only grows: storage UI, flow observability, database consoles,
message-queue tooling, operator dashboards, internal APIs. A per-service
solution scales linearly in work and in exposed surface.

What was actually wanted:

```text
Authorised device
   ↓
private path
   ↓
10.42.0.0/16  pods
10.43.0.0/16  Services
```

Those networks reachable from authorised administrative devices and from
nowhere else.

## Decision

**Run one mesh peer as a pod inside the cluster, acting as a router that
advertises the entire pod and Service CIDRs to a private overlay network.**

```yaml
spec:
  securityContext:
    sysctls:
      - name: net.ipv4.ip_forward
        value: "1"
  containers:
    - name: netbird
      securityContext:
        capabilities:
          add: [NET_ADMIN]
```

with, on the mesh side:

```text
Routing peer:  the router pod
Advertises:    10.42.0.0/16, 10.43.0.0/16
Masquerade:    enabled
Policy:        source = administrator group
               destination = cluster networks
```

Internal services stay as ordinary ClusterIP Services. They get no `Gateway`,
no `HTTPRoute` and no public hostname.

Two pod settings do the real work:

- **`net.ipv4.ip_forward=1`.** The pod receives packets addressed to *other*
  destinations and must forward them. Without it the packet arrives at the
  router and stops.
- **`NET_ADMIN`.** The peer creates and manages its own interface and routes
  inside the pod network namespace.

**Masquerading is required for the return path.** Without it, a backend pod
receives a packet sourced from a mesh address and has no route to reply —
nothing in the cluster routing table knows the mesh address space. Rewriting
the source to the router pod means the destination replies to an address it
already knows how to reach. It is the same reason NAT is useful anywhere: it
removes the requirement for every destination to understand the network behind
the router.

## Alternatives considered

**`kubectl port-forward` per service.** Zero infrastructure. Rejected as a
model: it does not scale across services, people or time, and it requires
cluster credentials for what is often a read-only UI check.

**Publish administrative UIs through the public edge.** Uses existing
infrastructure. Rejected: it converts internal management surfaces into
internet-facing ones, and replaces "there is no route" with "there is a route,
protected by a configuration that could be wrong". Adding authentication to
each service individually is ongoing work that grows with the service list.

**A bastion host / jump box.** Conventional and well understood. Rejected: it
is another machine to build, patch, monitor and secure, it becomes a single
point of failure for all administrative access, and reaching cluster-internal
Service IPs from it still requires the same routing work.

**NodePort for administrative services.** Rejected: another exposed surface on
every node, still needing per-service firewall rules, with no identity model.

**A site-to-site VPN.** Would work. Rejected: heavier to operate for a small
number of devices, and typically network-based rather than identity-based
authorisation. The mesh model authorises devices by enrolment and group
membership.

**Advertising individual Service IPs instead of whole CIDRs.** Tighter
granularity. Rejected: Service IPs are allocated dynamically, so every new
service would need a route change, which reintroduces exactly the per-service
work this decision exists to remove.

## Consequences

**Gained**

- Internal services are unreachable from the internet by construction. The
  boundary is the **absence of a path**, not a rule that could be
  misconfigured.
- **Adding a new internal service requires no access-path work at all.** The
  route to the network it lives on already exists. This is the property that
  makes the model scale, and it is the main reason to prefer it.
- Identity-based authorisation: device enrolment and group membership, not
  source IP addresses.
- Operators reach Service IPs and pod IPs directly, so debugging works the way
  it does from inside the cluster.
- No additional machine to operate.

**Cost**

- **The router pod is privileged network infrastructure inside the workload
  plane.** It holds `NET_ADMIN` and forwards into two entire cluster CIDRs.
  It is a high-value target and should be treated as infrastructure, not as an
  application.
- **The source implementation also granted `SYS_RESOURCE` and `SYS_ADMIN`.**
  `SYS_ADMIN` in particular is close to root-equivalent. This is the kind of
  capability that gets added while making something work and is never removed.
  **Planned improvement:** reduce to the minimum set that actually works and
  document why anything beyond `NET_ADMIN` is required, if it turns out to be.
- **The services behind the mesh have no authentication of their own.**
  Reaching the network is reaching the service. A compromised authorised
  device has direct access to every internal UI.
- **All-or-nothing granularity.** The router advertises whole CIDRs, so mesh
  policy is the only place per-destination restriction can happen.
- **Single replica.** Losing the pod removes administrative access until it
  reschedules.
- A dependency on an external mesh control plane for peer enrolment and policy
  distribution.
- The enrolment key is a credential with real power. It must live in a secret
  store, never in version control, and a compromised key must be replaced
  rather than reused.

## Operational implications

- **Verify from inside the router's own network namespace first**, before
  testing from a laptop. Attaching an ephemeral debug container to the router
  pod puts the tooling in the same network environment as the process being
  diagnosed, rather than assuming an unrelated pod's path is equivalent:

  ```bash
  NBPOD=$(kubectl -n netbird get pod -l app=netbird-router \
    -o jsonpath='{.items[0].metadata.name}')

  kubectl -n netbird debug -it pod/$NBPOD \
    --image=curlimages/curl --target=netbird \
    -- curl -I http://<internal-service>.<namespace>.svc.cluster.local
  ```

- **From the operator's device, three different failures look identical.**
  All three present as a timeout, and only a capture at the router
  distinguishes them:

  | Capture at the router | Diagnosis |
  | --- | --- |
  | No packets arrive | Mesh route distribution or policy |
  | Packets arrive, none leave | IP forwarding or a missing capability |
  | Packets leave, no reply | Masquerade or return routing |

  ```bash
  kubectl -n netbird debug -it pod/$NBPOD \
    --image=nicolaka/netshoot --target=netbird -- bash
  # inside:
  cat /proc/sys/net/ipv4/ip_forward
  tcpdump -ni any 'host <target-service-ip>'
  ```

  This single technique saved more time than anything else in the original
  build, because it converted "the private network is broken" into a question
  with three distinguishable answers.

- **Never publish an administrative service through the public edge**, even
  temporarily. The value of this decision is that no path exists; one
  exception makes that statement untrue and hard to re-verify.

- **Pin the router image by digest.** The source implementation used a mutable
  `:latest` tag on a pod holding `NET_ADMIN` — what runs after a restart is
  not necessarily what was reviewed.

- **Add authentication to the services themselves** where the data justifies
  it. The mesh is a network boundary, not an application authorisation layer,
  and a single compromised device should not be sufficient for full
  administrative access.

- **Consider a second router replica.** Administrative access disappearing
  during an incident is precisely when it is most needed.
