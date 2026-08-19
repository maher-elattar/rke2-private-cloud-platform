# RKE2 Private Cloud Platform

A production-inspired reference architecture for a highly available three-node
RKE2 private-cloud Kubernetes platform across independent Proxmox failure
domains, using Cilium eBPF native routing, Gateway API, automated TLS,
Longhorn distributed storage, and private administrative access.

![Phase](https://img.shields.io/badge/phase-v0.1%20architecture-2f6fb0)
![Kubernetes](https://img.shields.io/badge/kubernetes-RKE2-0d5aa7)
![CNI](https://img.shields.io/badge/CNI-Cilium%20eBPF%20native%20routing-2e7d5b)
![Edge](https://img.shields.io/badge/edge-Gateway%20API%20%2B%20Traefik-2f6fb0)
![Storage](https://img.shields.io/badge/storage-Longhorn-2e7d5b)
![Diagrams](https://img.shields.io/badge/diagrams-D2%20as%20code-6b4fa0)
![Docs](https://img.shields.io/badge/docs-architecture%20%2B%20ADRs-5b7387)
![License](https://img.shields.io/badge/license-MIT-2e7d5b)

![Architecture overview](docs/diagrams/architecture-overview.svg)

> **Three independent physical failure domains · three RKE2 server nodes with
> embedded etcd · Cilium native routing with no overlay · eBPF kube-proxy
> replacement · Gateway API through Traefik · automated TLS via cert-manager ·
> Longhorn replicated storage on dedicated disks · private administrative
> access off the public edge.**

---

## Why this project exists

Managed Kubernetes hides the questions that determine whether a cluster
survives a bad day. Where do the control-plane members physically live? What
happens to etcd when a workload saturates a link? Does pod traffic pay a
tunnel tax it does not need to? Where is the boundary between "the platform"
and "the application"?

This repository is the sanitized public reconstruction of a Kubernetes
platform built on owned hardware, where every one of those questions had to be
answered explicitly — and where getting one wrong had visible consequences.
It is a **reference architecture and engineering case study**, deliberately
honest about what was validated, what was merely built, and what is missing.

This is the **infrastructure foundation**. A distributed control-plane system
may be built on top of it later, as separate work; keeping that boundary
explicit is intentional.

---

## What this repository demonstrates

- **Failure-domain-driven design** — the topology follows from etcd's quorum
  arithmetic and the physical hardware, before any software choice.
- **Network design that precedes Kubernetes** — three traffic classes on three
  paths, with node identity deliberately split across two of them.
- **An overlay-free pod datapath** — native routing, chosen because the
  underlay already provides L2 adjacency, with the resulting dependency stated
  rather than hidden.
- **eBPF service forwarding** — kube-proxy disabled entirely, including the
  bootstrap ordering problem that creates.
- **A platform edge with real ownership boundaries** — Gateway API as the only
  routing model, with cluster, platform and tenant owning different resources.
- **Storage sized to the failure model** — two replicas, for a reason that is
  arithmetic rather than preference.
- **Access design by absence of a path** — administrative interfaces are
  unreachable from the internet because no route exists.
- **Documented gaps** — no backups, no monitoring, no admission control on
  hostname ownership, no NetworkPolicy; stated where they matter, not only in
  a roadmap.

---

## Architecture at a glance

| Layer | Choice |
| --- | --- |
| Hardware | 3 physical machines, 3 independent failure domains |
| Hypervisor | Proxmox, one RKE2 VM per host |
| Kubernetes | RKE2, 3 servers, embedded etcd, quorum of 2 |
| CNI | Cilium — native routing, no encapsulation, Hubble |
| Service datapath | Cilium eBPF, kube-proxy disabled |
| Edge | Traefik as a host-network DaemonSet on :80 / :443 |
| Routing API | Gateway API only — Ingress and controller CRDs disabled |
| TLS | cert-manager, ACME HTTP-01 solved through Gateway API |
| Storage | Longhorn on dedicated per-node disks, 2 replicas, `Retain` |
| Private access | Mesh router pod advertising the pod and Service CIDRs |

---

## Design highlights

**One node per failure domain, never two.** etcd needs a majority. Two members
on one machine means that machine's failure removes two of three — no quorum,
no cluster. The three separate machines *are* the fault tolerance.

**Control and pod traffic never share a wire.** etcd is low-bandwidth and
latency-sensitive; pod traffic is bursty and high-volume. On one interface, a
data migration delays heartbeats, delayed heartbeats trigger leader elections,
and the result presents as general cluster instability. The separation removes
the failure mode instead of mitigating it.

**No overlay, because the underlay does not need one.** VXLAN carries pod
traffic across networks that cannot route pod IPs. These nodes share an L2
segment. An overlay would cost ~50 bytes per packet and encapsulation CPU to
solve a problem that does not exist here — so each node routes its own pod
CIDR and `tcpdump` shows real pod addresses.

**Two storage replicas, not three.** On three nodes, losing two costs etcd
quorum. A third copy buys durability in a state where the platform is not
serving. The correct replica count is not the largest available — it is the
one that matches the failure the rest of the system can survive.

---

## Network model

| Interface | Network | MTU | Carries |
| --- | --- | --- | --- |
| `eth0` | `192.168.100.0/24` | 1500 | NAT egress — image pulls, updates |
| `eth1` | `10.10.1.0/24` VLAN 101 | 1400 | API, supervisor, etcd, kubelet, ingress from the edge |
| `eth2` | `10.10.2.0/24` VLAN 102 | 1400 | Pod-to-pod traffic, storage replication |

Node identity is split so the separation is real:

```yaml
node-ip: 10.10.2.11            # pod fabric — Kubernetes InternalIP
advertise-address: 10.10.1.11  # control fabric — API server address
```

Pod CIDR `10.42.0.0/16` (a `/22` per node), Service CIDR `10.43.0.0/16`.
MTU 1400 is inherited from the fabric, applied identically at the hypervisor
VLAN interface, the bridge, the guest interface and Cilium — one inconsistent
hop silently drops large packets and presents as an application fault.

All values are synthetic. See
[`config/examples/lab.yaml`](config/examples/lab.yaml) and
[docs/network-design.md](docs/network-design.md).

---

## Request path

```text
Client → external L4 load balancer :443 → node :443 → Traefik (hostNetwork)
  → Gateway (listener, hostname, TLS) → HTTPRoute (paths, backends)
  → ClusterIP Service → Cilium eBPF service map → Pod (any node)
```

Traefik gets a request **into** Kubernetes; Cilium moves it **inside**.

Certificates are issued through the same edge: cert-manager creates a
temporary `HTTPRoute` on the Gateway's HTTP listener, ACME validates over
port 80, and the resulting Secret backs the HTTPS listener. A placeholder
certificate breaks the bootstrap loop between listener and Secret.

See [docs/traffic-flows.md](docs/traffic-flows.md).

---

## Storage and failure domains

Each node has a dedicated disk mounted at `/var/lib/longhorn`, mounted by
filesystem UUID with `noatime`. Keeping replica data off the OS disk means a
workload that fills its volume causes a storage problem, not a kubelet
failure on a node that is also an etcd member.

Volumes get two replicas on different nodes, and therefore different failure
domains. `reclaimPolicy: Retain` means deleting a PVC releases the volume
without erasing the data. Replication traffic uses the node addresses, which
sit on the pod fabric — so a rebuild never competes with etcd.

> **Two replicas is not a backup.** Both copies share one cluster, one site
> and one operator error surface. This survives hardware failure and nothing
> else. **No backup target is configured** — the platform's most significant
> gap. See [docs/storage-design.md](docs/storage-design.md).

---

## Private administrative access

Storage UIs, observability dashboards and database consoles stay as ordinary
ClusterIP Services with no `Gateway`, no `HTTPRoute` and no public hostname.
A single mesh router pod advertises the pod and Service CIDRs to a private
overlay, so authorised devices get a route to the networks those services
already live on.

The property that makes it scale: **adding an internal service requires no
access-path work.** The route already exists.

The property that makes it safe: from the internet there is no route at all.
The boundary is the absence of a path, not a rule that could be
misconfigured.

See [docs/adr/0008-private-administrative-access.md](docs/adr/0008-private-administrative-access.md).

---

## What was validated in the original implementation

Specific commands were run and their output checked. Full list in
[docs/case-study.md](docs/case-study.md#validation-performed). Highlights:

- Node `InternalIP` on the pod fabric — the design is actually in effect
- No kube-proxy pod exists; remote pod CIDRs present as ordinary Linux routes
- `tcpdump` on the pod fabric shows **real pod IPs, no VXLAN outer header**
- The 1400-byte path holds with fragmentation disabled
- ClusterIP + cluster DNS returns `200` — CoreDNS, eBPF forwarding and
  cross-node routing in one call
- Host ports 80 and 443 genuinely bound (`ss -lntp`), not merely a `Running` pod
- ACME challenge served through the public path, then HTTPS end to end
- **Data written by one pod readable by its replacement after deletion**

Two habits behind that list: test the property rather than its proxy, and read
state back from the cluster rather than from the file that requested it.

---

## Public reference implementation status

This repository does not deploy anything yet. The table separates what the
**source environment** ran from what **this repository** currently provides.

| Capability | Source implementation | This public repository |
| --- | --- | --- |
| Three-node RKE2 HA across failure domains | Implemented | Architecture documented |
| Separate control and pod fabrics | Implemented | Architecture documented |
| Cilium native routing | Implemented and validated | Automation planned — v0.2 |
| eBPF kube-proxy replacement | Implemented and validated | Automation planned — v0.2 |
| Hubble flow visibility | Deployed (not separately validated) | Automation planned — v0.2 |
| Gateway API + Traefik edge | Implemented and validated | Automation planned — v0.2 |
| Automated TLS (ACME HTTP-01) | Implemented and validated | Automation planned — v0.2 |
| Longhorn storage | Implemented; persistence across pod replacement validated | Automation planned — v0.2 |
| Private administrative access | Implemented and validated | Automation planned — v0.2 |
| Namespace-scoped tenant RBAC | Implemented | Manifests planned — v0.2 |
| Terraform | Not part of the original implementation | Planned — v0.2 |
| Ansible | Not part of the original implementation | Planned — v0.2 |
| Helmfile | Not part of the original implementation | Planned — v0.2 |
| NetworkPolicy | Not implemented | Planned — v0.2 |
| Resource quotas / limit ranges | Not implemented | Planned — v0.2 |
| Hostname-ownership admission control | Not implemented (identified as required) | Planned — no target phase |
| Backups (volumes and etcd) | Not implemented | Planned — v0.3 |
| Monitoring and alerting | Not implemented | Planned — v0.3 |
| Automated failure / DR tests | Not proven | Planned — v0.3 |
| Docs + secret-scanning CI | Not applicable | **Implemented — v0.1** |

Terms used consistently throughout: **implemented** means deployed and
running; **validated** means a command was run and its output checked;
**predicted** means reasoned from the design and not observed — all of
[docs/failure-model.md](docs/failure-model.md) is in that category.

---

## Repository structure

```text
├── config/          platform configuration contract (synthetic example)
├── docs/            architecture, network, flows, failure, storage, security
│   ├── adr/         eight architecture decision records
│   ├── diagrams/    five diagrams — D2 source + rendered SVG
│   └── runbooks/    planned — v0.3
├── terraform/       planned — v0.2, hypervisor networks and VMs
├── ansible/         planned — v0.2, host prep and RKE2 bootstrap
├── helmfile/        planned — v0.2, platform component releases
├── kubernetes/      planned — v0.2, cluster-level manifests
├── tests/           planned — v0.3, acceptance and failure tests
├── evidence/        planned — v0.3, recorded output from real runs
└── scripts/         publication safety tooling
```

Each planned directory has a README stating its future responsibility, what
belongs there, what does not, and which phase populates it. None contains
placeholder implementation files.

---

## Deployment model

**Current:** none. This phase publishes the architecture, the decisions and
the configuration contract.

**Planned:** [`config/examples/lab.yaml`](config/examples/lab.yaml) becomes the
single source of environment truth, consumed in order —

```text
config/  →  terraform/   hypervisor networks, VMs, disks, load balancer
         →  ansible/     host prep, storage disks, RKE2 servers
         →  helmfile/    Cilium, Traefik, cert-manager, Longhorn
         →  kubernetes/  GatewayClass, ClusterIssuers, StorageClass, RBAC
         →  tests/       assert the properties, not the proxies
```

The ordering matters: several failures in the original build were ordering
problems, not configuration problems. See [ROADMAP.md](ROADMAP.md).

---

## Security model

Trust boundaries, what each enforces, and what it does not:
[docs/security-model.md](docs/security-model.md).

The gaps, stated plainly: no backups, no NetworkPolicy, no encryption at rest,
API and supervisor ports reachable from the internet, no resource quotas, and
no admission control on hostname ownership — RBAC authorises verbs on resource
kinds and structurally cannot express "this tenant may only claim hostnames it
owns".

For this repository specifically: it contains no credentials, no real
identifiers and no connection to any running system.
[`scripts/check-public-safety.sh`](scripts/check-public-safety.sh) and Gitleaks
enforce that on every push. See [SECURITY.md](SECURITY.md).

---

## Failure model

Ten scenarios — host loss, node loss, etcd member loss, two-node loss, pod
fabric loss, control fabric loss, load balancer failure, MTU mismatch, replica
loss and storage corruption — each with expected effect, what continues, what
fails, mitigations in place and the validation still owed:
[docs/failure-model.md](docs/failure-model.md).

**None of it has been tested.** The document says so on its first line. An
untested failure model is a set of predictions, and labelling them as such is
what makes them useful.

---

## Validation strategy

| Phase | What is asserted |
| --- | --- |
| v0.1 (now) | Markdown style, internal links, diagram sources render, repository structure, secret and identifier scanning |
| v0.2 | Terraform plans cleanly and is idempotent; Ansible is idempotent; manifests validate; a full lab deployment succeeds |
| v0.3 | Acceptance tests assert every documented property; failure scenarios executed with measured recovery times; backup and restore rehearsed |
| v1.0 | One evidence bundle per release: clean end-to-end deployment, passing suite, executed failure tests, compatibility matrix |

The guiding rule, taken from the original build: assert the property, not its
proxy. A `Running` pod does not prove a port is bound; a `Bound` PVC does not
prove data persists.

---

## Roadmap

- **v0.1 — current.** Architecture and public project foundation.
- **v0.2 — planned.** Declarative infrastructure: Terraform, Ansible,
  Helmfile, cluster manifests.
- **v0.3 — planned.** Validation and recovery: CI, acceptance and failure
  tests, backups, evidence.
- **v1.0 — planned.** Reproducible reference platform: evidence bundle,
  compatibility matrix, validated recovery.

Full detail: [ROADMAP.md](ROADMAP.md).

---

## Engineering decisions

Eight ADRs, each with the alternatives that were rejected and why:

| # | Decision |
| --- | --- |
| [0001](docs/adr/0001-compact-three-node-topology.md) | Compact three-node topology |
| [0002](docs/adr/0002-separate-control-and-pod-networks.md) | Separate control and pod networks |
| [0003](docs/adr/0003-cilium-native-routing.md) | Cilium native routing instead of an overlay |
| [0004](docs/adr/0004-cilium-kube-proxy-replacement.md) | Cilium eBPF kube-proxy replacement |
| [0005](docs/adr/0005-gateway-api.md) | Gateway API instead of Ingress |
| [0006](docs/adr/0006-traefik-host-network.md) | Traefik as a host-network DaemonSet |
| [0007](docs/adr/0007-longhorn-replication.md) | Longhorn replication and storage policy |
| [0008](docs/adr/0008-private-administrative-access.md) | Private administrative access |

The engineering narrative — including the six failures where the symptom
pointed at the wrong layer — is in
[docs/case-study.md](docs/case-study.md).

---

## Related writing

This architecture was originally written up in a two-part series:

- **Part 1 — Installing RKE2, Cilium, eBPF native routing**
  <https://medium.com/@ahmedmaherbf/building-a-distributed-system-for-private-cloud-part-1-installing-rke2-cilium-ebpf-native-routing-a71a82a71f99>
- **Part 2 — Gateway API, distributed storage, and automated TLS**
  <https://medium.com/@ahmedmaherbf/building-a-distributed-system-for-private-cloud-part-2-gateway-api-distributed-storage-and-d231c5e6d831>

The articles are the narrative account, in build order. This repository is the
reference reconstruction, organised by concern, with the failure and security
analysis a narrative does not naturally carry. See
[docs/articles.md](docs/articles.md).

---

## Disclaimer

This is a **clean-room, sanitized public reconstruction**. The architecture it
describes was designed and implemented in a private environment; no file,
manifest, configuration value or Git history was carried across.

Every identifier here is synthetic — `example.com`, `host-01`–`host-03`,
`rke2-cp-01`–`rke2-cp-03`, addresses from RFC 1918 and the RFC 5737
documentation ranges — forming a deliberately different topology rather than a
substitution of the original. The repository contains no company or customer
names, no real domains or addresses, no production VLAN IDs, no credentials,
and no connection to any running system.

Nothing here should be deployed to production without adapting it to your own
environment, failure model and security requirements — starting with the gaps
listed above.

---

## License

[MIT](LICENSE) © 2026 Ahmed Maher.

The license covers this repository's documentation, diagrams and tooling. It
is not a warranty that the architecture described here is correct or safe for
your environment — see the Disclaimer above and the gaps listed in
[docs/security-model.md](docs/security-model.md).
