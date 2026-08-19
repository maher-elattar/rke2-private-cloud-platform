# Tests

**Status: Planned — v0.3**

Acceptance tests that assert the platform actually has the properties the
architecture claims for it.

## Why this is empty

This is [v0.3](../ROADMAP.md) work, and it depends on [v0.2](../ROADMAP.md)
producing something to test against.

The source implementation validated its own build manually, with a specific
list of commands — that list is in
[case-study.md](../docs/case-study.md#validation-performed) and is the
starting point for what goes here. The task is turning a checklist someone
followed once into assertions that run on every change.

## The principle these tests exist to encode

Two habits from the original build, generalised:

**Test the property, not its proxy.**

| Weak assertion | What it actually proves | Strong assertion |
| --- | --- | --- |
| Traefik pod is `Running` | The scheduler was satisfied | `ss -lntp` shows the host bound on :80 and :443 |
| PVC is `Bound` | Provisioning worked | Write from a pod, delete it, read the same bytes from its replacement |
| Helm release is `deployed` | The chart applied | Read the setting back from the cluster |
| Node is `Ready` | The kubelet is talking to the API | `INTERNAL-IP` is on the pod fabric |
| Cilium DaemonSet is rolled out | The pods started | `ip route` shows remote pod CIDRs via the pod interface |

**Read state back from the system, not from the file that requested it.** A
values file records what was asked for. `kubectl -n longhorn-system get
settings.longhorn.io` records what was accepted. Those are different
statements, and only the second one is evidence.

## Planned test suites

### Substrate

- All three interfaces addressed, with correct MTU
- Default route only on the egress interface; static route to the
  load-balancer network present
- The 1400-byte path holds: `ping -M do -s 1372 <peer>`
- The storage disk is mounted at `/var/lib/longhorn`, by UUID
- Kernel version supports eBPF kube-proxy replacement

### Cluster

- Three nodes `Ready`, one per failure domain
- `INTERNAL-IP` on the pod fabric for every node
- Three etcd members, all healthy
- The API is reachable through the load balancer, publicly and privately

### Network datapath

- No kube-proxy pod exists
- Remote pod CIDRs appear as routes via peer pod-fabric addresses on the pod
  interface
- Cross-node pod-to-pod connectivity succeeds
- A packet capture on the pod interface shows real pod IPs and no encapsulation
- ClusterIP resolution and cluster DNS both work
- `cilium status --verbose` reports a healthy datapath

### Edge and TLS

- Gateway API CRDs present
- Host ports 80 and 443 bound on every node
- Traefik's ServiceAccount can read EndpointSlices
- A test Gateway and HTTPRoute become ready
- An ACME challenge is served over HTTP through the public path
- HTTPS terminates with a valid certificate
- A route in another namespace **cannot** attach to the Gateway

### Storage

- The platform StorageClass is default, with `Retain`
- Longhorn settings read back from the cluster match what was requested
- A PVC binds and a volume attaches
- **Data survives pod deletion** — the assertion that matters
- Volume expansion works on a live volume
- Replicas are placed on different nodes

### Private access

- The mesh router pod is healthy and enrolled
- An internal ClusterIP service is reachable from inside the router's namespace
- An internal service is **not** reachable through the public edge

### Failure tests

Every scenario in [failure-model.md](../docs/failure-model.md) is currently a
prediction. These convert them into observations, and each one should record a
measured duration rather than a description:

- One host lost, under load
- One RKE2 node stopped and restarted
- One etcd member stopped and restored
- Pod-fabric interface taken down
- A storage disk failed with a volume attached
- Load balancer removed from the path
- etcd restored from a snapshot
- A Longhorn volume restored from backup

The last two are blocked until backups exist at all.

## What does not belong here

- Tests against a real production environment. These run against a disposable
  lab.
- Anything requiring infrastructure credentials in CI.
- Real hostnames, addresses or credentials in fixtures.
- Tests that assert on implementation details a component is free to change.

## Planned layout

```text
tests/
├── README.md
├── acceptance/          # properties of a deployed platform
├── failure/             # deliberate failure injection, with timings
├── lint/                # manifest and configuration validation (runs in CI)
└── fixtures/            # synthetic test workloads
```

`lint/` is the only suite that can run in CI without infrastructure. The rest
require a lab and run on demand.

## Definition of done for v0.3

- Every claim in the architecture documentation has a corresponding assertion.
- Every failure scenario has been executed at least once, with the observed
  behaviour and duration recorded in [`../evidence/`](../evidence/).
- The suite runs unattended against a fresh lab deployment.
- A failing assertion names the property that broke, not the command that
  exited non-zero.
