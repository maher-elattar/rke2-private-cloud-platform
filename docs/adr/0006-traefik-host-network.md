# ADR-0006 — Traefik as a host-network DaemonSet

## Status

Accepted. Implemented in the source environment.

## Context

An external L4 load balancer already existed and already forwarded ports 80
and 443 to each node's control-fabric address:

```text
LB :443 → 10.10.1.11:443
        → 10.10.1.12:443
        → 10.10.1.13:443
```

So whatever terminates HTTP inside Kubernetes had to be listening on the
nodes' **real** ports 80 and 443.

There is no cloud-controller integration in this environment, so a Kubernetes
`Service` of type `LoadBalancer` does not provision anything — it would sit
`Pending` forever. The usual alternative is a NodePort in the 30000–32767
range, which the load balancer would target instead.

Traefik was chosen as the Gateway API implementation
([ADR-0005](0005-gateway-api.md)). The remaining question was how to deploy it.

A complication: all three nodes are control-plane nodes
([ADR-0001](0001-compact-three-node-topology.md)) and carry the
`node-role.kubernetes.io/control-plane:NoSchedule` taint — which are exactly
the nodes the load balancer targets.

## Decision

**Run Traefik as a DaemonSet with `hostNetwork: true`, binding node ports 80
and 443 directly, with no Kubernetes Service in front of it.**

```yaml
deployment:
  kind: DaemonSet
  dnsPolicy: ClusterFirstWithHostNet
hostNetwork: true
service:
  enabled: false
updateStrategy:
  rollingUpdate:
    maxUnavailable: 1
    maxSurge: 0
tolerations:
  - key: "node-role.kubernetes.io/control-plane"
    operator: "Exists"
    effect: "NoSchedule"
```

A DaemonSet means every load-balancer backend has a local proxy. `hostNetwork`
means the load balancer's existing configuration works unchanged.

RKE2's bundled ingress controller is disabled, because two host-network
controllers cannot both bind port 443 on the same node:

```yaml
disable:
  - rke2-ingress-nginx
```

**Binding privileged ports without running as root.** Ports below 1024 require
`CAP_NET_BIND_SERVICE`, and the capability must be attached to the binary
itself, not only granted to the container. The image filesystem is read-only,
so:

```text
init container 1 (traefik image)   copy the binary into an emptyDir
init container 2 (as root)         setcap cap_net_bind_service=+ep on the copy
main container (UID 65532)         run the copied binary, bind :80 and :443
```

with `allowPrivilegeEscalation: true` on the main container — required because
`no_new_privs` would otherwise prevent the file capability taking effect at
exec. All other capabilities are dropped and `seccompProfile: RuntimeDefault`
is applied.

Traefik's ServiceAccount also needs explicit `get`/`list`/`watch` on
`discovery.k8s.io/endpointslices`; the chart's default permissions were not
sufficient for the Gateway provider.

## Alternatives considered

**NodePort Service.** `LB → node:32xxx → Service → Traefik`. Works, and keeps
Traefik off the host network. Rejected: the load balancer already forwards the
standard ports directly, so the NodePort adds a hop and a layer of indirection
that solves nothing. The port range also has to be kept in sync between the
load balancer configuration and Kubernetes.

**Service of type `LoadBalancer`.** The cloud-native answer. Not available —
no cloud-controller-manager, so the Service would never be provisioned.

**Deployment with replicas instead of a DaemonSet.** Fewer pods. Rejected:
with `hostNetwork`, a replica count smaller than the node count leaves some
load-balancer backends with nothing listening, and the health check removes
them. A DaemonSet makes the "one proxy per backend" invariant structural.

**MetalLB or a similar bare-metal LB implementation.** Provides real
`LoadBalancer` Services with VIPs. Rejected: an external load balancer already
existed and already solved the problem. Adding MetalLB would mean two load
balancing layers with overlapping responsibilities.

**Running Traefik as root.** Would remove the entire capability dance.
Rejected: an internet-facing proxy is the last process that should run as
root. The init-container sequence is a small amount of complexity for a
meaningful reduction in blast radius.

## Consequences

**Gained**

- The shortest possible path: `LB → node:443 → Traefik`.
- Every load-balancer backend has a local proxy, so a node's health-check
  state directly reflects whether that node can serve.
- No NodePort range to keep synchronised between two systems.
- The proxy runs as a non-root user with a single narrowly-scoped capability.
- `maxUnavailable: 1, maxSurge: 0` means upgrades roll one node at a time,
  and the load balancer removes each node while its proxy restarts.

**Cost**

- **Ports 80 and 443 belong to Traefik on every node, cluster-wide.** Only one
  process can bind a host port, which is why the bundled ingress controller had
  to be disabled — and is a constraint anyone adding another host-network
  component must know.
- `hostNetwork` means the pod shares the node's network namespace. It sees all
  node interfaces and is not isolated by the pod network.
- **The capability chain is a silent-failure surface.** Copy the binary, apply
  `setcap`, mount the shared volume at the right path, grant
  `NET_BIND_SERVICE`, allow privilege escalation — and every link must hold.
  In the source implementation this produced a pod that was `Running` while
  nothing listened on port 80.
- `allowPrivilegeEscalation: true` looks like a weakening and reads badly in a
  policy audit. It is what allows one file capability to take effect rather
  than running the whole proxy as root, and it needs that explanation attached
  wherever it is reviewed.
- No Kubernetes Service means no in-cluster DNS name for Traefik. Anything
  needing to reach it internally must use a node address.

## Operational implications

- **`Running` does not mean serving.** The verification is on the host:

  ```bash
  ss -lntp | egrep ':80|:443'
  ```

  If nothing is bound, inspect the init containers and the capability chain
  before looking anywhere else.

- **Health checks must be TCP.** Traefik routes by hostname, so an HTTP probe
  for `/` with whatever `Host` header the load balancer chose can correctly
  return `404` from a completely healthy proxy — and the load balancer will
  read that as a dead backend and remove it. This was a real failure in the
  source implementation. The question a health check should answer here is
  "is something accepting connections on this port", and TCP answers exactly
  that.

- **Verify the EndpointSlice permission explicitly:**

  ```bash
  kubectl auth can-i get endpointslices.discovery.k8s.io \
    --as system:serviceaccount:traefik-system:traefik      # expect: yes
  ```

- **A `Gateway` that never becomes ready is usually a missing TLS Secret.**
  The HTTPS listener cannot initialise without it, and the Secret does not
  exist until ACME validation succeeds — which needs a route attached to that
  same Gateway. Break the loop with
  `cert-manager.io/issue-temporary-certificate: "true"`. Check the
  `Certificate` before the `Gateway`.

- **Do not add a second host-network controller.** Anything else wanting node
  ports 80 or 443 will fail to start, and the failure will look like the new
  component being broken rather than a port conflict.

- **Revisit if worker nodes are added.** A DaemonSet places Traefik on every
  eligible node. Whether ingress should run on workers is a separate decision
  from whether workloads should, and it should be made explicitly with a node
  selector rather than inherited by default.
