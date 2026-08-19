# ADR-0004 — Cilium eBPF kube-proxy replacement

## Status

Accepted. Implemented and validated in the source environment.

## Context

Kubernetes Services need an implementation: something that turns a virtual
Service IP into a real backend pod address.

The default is kube-proxy, which programs iptables rules that DNAT the Service
IP to one of its endpoints. With `N` Services and `M` endpoints each, that is a
large set of netfilter chains, packets traverse them linearly, and any endpoint
change rewrites chains.

Cilium was already the CNI ([ADR-0003](0003-cilium-native-routing.md)) and can
replace kube-proxy entirely, implementing Service forwarding with eBPF programs
and maps in the kernel. RKE2 supports disabling kube-proxy natively, so both
options were available cleanly.

## Decision

**Disable kube-proxy at the distribution level and let Cilium implement
Service forwarding with eBPF.**

```yaml
# RKE2 server configuration
disable-kube-proxy: true

# Cilium values
kubeProxyReplacement: true
k8sServiceHost: "10.10.0.10"      # load balancer private address
k8sServicePort: "6443"
```

An eBPF program attached at the socket layer intercepts `connect()` before
the packet is constructed, looks the Service up in an eBPF hash map, selects a
backend, and writes the real backend address in place.

## Alternatives considered

**kube-proxy in iptables mode.** The default, universally understood, works on
any kernel. Rejected: linear rule traversal, chain rewrites on every endpoint
change, opaque `iptables -L` output, and — with Cilium already present — a
second networking system with overlapping responsibilities.

**kube-proxy in IPVS mode.** Better scaling than iptables through hash-based
lookup. Rejected: it still means two networking systems, still relies on
kernel conntrack shared with everything else, and offers no observability
integration with the CNI.

**Partial kube-proxy replacement.** Cilium can handle a subset while
kube-proxy handles the rest. Rejected: it is the worst of both — two systems
to reason about, with an unclear boundary between them, and a more complicated
answer to "which one handled this packet".

| | kube-proxy (iptables) | Cilium eBPF |
| --- | --- | --- |
| Lookup | Linear chain traversal, O(n) | Hash map, O(1) |
| Update cost | Rewrite chain on change | Update one map entry |
| Datapath | Multiple netfilter chains | One eBPF program |
| Connection tracking | Shared kernel conntrack | eBPF-native, Cilium-managed |
| Inspectability | `iptables -L` | eBPF maps and Hubble flow records |
| Kernel requirement | Any modern kernel | 5.8+ for full functionality |

## Consequences

**Gained**

- Constant-time Service lookup, independent of Service count.
- Endpoint changes update a map entry rather than rewriting rule chains.
- **One networking system.** The CNI, the Service datapath, network policy
  enforcement and flow visibility are all Cilium. At operational scale this
  matters more than the performance figures — there is one thing to
  understand, one thing to upgrade, one place to look.
- Hubble provides flow visibility over the same datapath that forwards the
  traffic, with no sidecars.

**Cost**

- **A kernel version requirement.** Full kube-proxy replacement needs Linux
  5.8 or newer. Current Debian and Ubuntu LTS images are well past this, but
  it is a precondition to verify rather than assume, because the failure
  appears at cluster bootstrap.

- **A bootstrap ordering problem**, which is the most important consequence
  and was not obvious until it was in the way:

  ```text
  kube-proxy is disabled
     ↓
  Cilium will provide Service forwarding
     ↓
  Cilium is not running yet
     ↓
  there is no Service forwarding to reach the API with
  ```

  Cilium needs the Kubernetes API before it starts, but the normal in-cluster
  route to the API is the `kubernetes` Service — and Service forwarding is
  precisely what Cilium is about to provide. The dependency is circular.

  It is broken by pointing Cilium at an endpoint that exists independently of
  Kubernetes networking: the load balancer's private address.

- **This makes the load balancer a data-plane dependency**, not only an edge
  device. A Cilium agent restarting while the load balancer is unavailable
  cannot bootstrap. That coupling is a genuine architectural cost and is worth
  revisiting — pointing Cilium at a locally-reachable API endpoint would
  remove it.

- Fewer engineers have debugged an eBPF datapath than have debugged iptables.
  The tooling is good (`cilium status`, `cilium monitor`, Hubble), but it is
  different tooling.

## Operational implications

- **Verify the API endpoint before installing Cilium:**

  ```bash
  curl -k https://10.10.0.10:6443/readyz     # expect: ok
  ```

  There is no value troubleshooting Cilium until the endpoint it depends on is
  proven reachable. Skipping this check makes every subsequent symptom look
  like a CNI problem and starts the investigation in the wrong place.

- **Confirm kube-proxy is genuinely absent:**

  ```bash
  kubectl -n kube-system get pods | grep -i kube-proxy    # expect: no output
  ```

- **Verify kernel version on every node before it joins.** This belongs in
  automated host preparation, not in a person's memory.

- **A single request validates the whole Service datapath:**

  ```bash
  kubectl run curl-test --rm -it --image=curlimages/curl --restart=Never -- \
    curl -I http://<service>.<namespace>.svc.cluster.local
  ```

  A `200` exercises CoreDNS resolution, Service IP allocation, eBPF
  forwarding, endpoint selection and — if the selected backend is remote —
  cross-node native routing.

- **Debugging uses different commands.** `iptables-save | grep KUBE` returns
  nothing here, and that is correct. Use `cilium status --verbose`,
  `cilium service list` and Hubble instead.

- **Reconsider the API endpoint coupling.** The load-balancer dependency in
  the CNI bootstrap path is a known weakness. See
  [failure-model.md](../failure-model.md) scenario 7 and
  [case-study.md](../case-study.md).
