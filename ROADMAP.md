# Roadmap

Four phases, ordered so that each one is publishable and useful on its own.

The ordering is deliberate: architecture and the public/private boundary come
before automation. Publishing automation that encodes an undocumented design —
or a leaked identifier — is much harder to correct afterwards than publishing
the design first and building on it.

Nothing below is marked complete unless it exists in this repository today.

---

## v0.1 — Architecture and public project foundation

**Status: current.**

Completed in this phase:

- [x] Sanitization boundary established — a synthetic public topology, not a
      one-for-one substitution of the original environment
- [x] Portfolio README with an explicit source-vs-public status table
- [x] Five architecture diagrams as D2 source with committed SVG renders
- [x] Architecture documentation — topology, failure domains, platform layers,
      component responsibilities, platform boundaries
- [x] Network design — segmentation, MTU, node identity, CIDRs, native
      routing, kube-proxy replacement, firewall model
- [x] Traffic flows — four packet paths documented hop by hop
- [x] Storage design — disks, replica placement, `Retain`, and the distinction
      between persistence and backup
- [x] Failure model — ten scenarios, each labelled as prediction rather than
      observation
- [x] Security model — trust boundaries and a consolidated limitations table
- [x] Engineering case study, including the failures that pointed at the wrong
      layer
- [x] Eight architecture decision records with rejected alternatives
- [x] Configuration contract — a fully commented synthetic example
- [x] Repository skeleton with a scoped README per planned directory
- [x] Publication safety script with a local, uncommitted identifier list
- [x] Gitleaks configuration
- [x] CI — documentation validation and secret scanning, requiring no
      infrastructure credentials
- [x] Repository policies — security, contributing, PR template, editor and
      Git configuration

**Not in this phase:** any deployment automation, any Kubernetes manifests,
any bootstrap logic, any evidence.

---

## v0.2 — Declarative infrastructure

**Status: planned.**

Turn the documented architecture into something that can be built by a
command rather than by following a procedure carefully.

### Terraform — `terraform/`

- [ ] Hypervisor bridges, VLAN sub-interfaces and MTU
- [ ] NAT bridge and masquerade rule for egress
- [ ] One RKE2 VM per failure domain, with the placement constraint enforced
      in code rather than in a comment
- [ ] Three interfaces per VM, each on the correct bridge
- [ ] OS disk plus a dedicated storage disk per node
- [ ] Load-balancer TCP services with TCP health checks, where the provider
      exposes an API
- [ ] Outputs consumed by Ansible

### Ansible — `ansible/`

- [ ] Guest network configuration, including the static route to the
      load-balancer network
- [ ] OS prerequisites — packages, iSCSI, swap, sysctls, kernel modules
- [ ] Kernel version assertion before a node joins
- [ ] Storage disk preparation, mounted by UUID with `noatime`
- [ ] RKE2 installation at a pinned, checksum-verified version
- [ ] RKE2 server configuration — node identity, CIDRs, `cni: none`,
      `disable-kube-proxy: true`, TLS SANs
- [ ] Cluster bootstrap: first server, then joins through the registration
      endpoint
- [ ] API endpoint reachability verified **before** the CNI is installed
- [ ] Storage node labelling
- [ ] Idempotence proven by a second run reporting no changes

### Helmfile — `helmfile/`

- [ ] Cilium — native routing, kube-proxy replacement, Hubble, MTU and the
      pod-fabric direct-routing device
- [ ] Gateway API CRDs, applied server-side
- [ ] Traefik — DaemonSet, hostNetwork, Gateway API provider only, tolerations
- [ ] cert-manager with Gateway API support
- [ ] Longhorn, with tolerations on every sub-component
- [ ] Mesh router
- [ ] All chart versions and image digests pinned
- [ ] Values templated from `config/`, not duplicated

### Kubernetes manifests — `kubernetes/`

- [ ] `GatewayClass`
- [ ] Staging and production `ClusterIssuer`
- [ ] Platform `StorageClass`
- [ ] Supplementary RBAC
- [ ] Tenant namespace template

### Security improvements over the source implementation

- [ ] Default-deny `NetworkPolicy` per tenant namespace
- [ ] `ResourceQuota` and `LimitRange` per tenant namespace
- [ ] Kubernetes encryption at rest for Secrets
- [ ] Secrets encrypted in Git (SOPS with age), never plaintext
- [ ] Source-range restriction on the API and supervisor ports
- [ ] Minimum capability set for the mesh router pod
- [ ] `write-kubeconfig-mode` defaulting to `0600`
- [ ] Images pinned by digest

### Exit criteria

A documented lab topology deploys end to end from bare hypervisors, a second
run is a no-op, and no secret or real identifier appears anywhere in the tree.

---

## v0.3 — Validation and recovery

**Status: planned.**

Turn claims into evidence. This is the phase that changes what the repository
is allowed to say about itself.

### CI

- [ ] Terraform validate and plan against a fixture
- [ ] Ansible lint and syntax checks
- [ ] Helmfile template and diff
- [ ] Manifest schema validation against the target Kubernetes version
- [ ] Idempotence checks

### Acceptance tests — `tests/acceptance/`

- [ ] Substrate — interfaces, MTU path, routes, storage mounts, kernel version
- [ ] Cluster — three nodes `Ready`, correct `InternalIP`, three healthy etcd
      members
- [ ] Datapath — kube-proxy absent, native routes present, cross-node pod
      traffic, no encapsulation in a capture, ClusterIP and DNS
- [ ] Edge — host ports bound, EndpointSlice permission, Gateway and HTTPRoute
      ready, ACME challenge served, HTTPS end to end, cross-namespace route
      attachment rejected
- [ ] Storage — default StorageClass, settings read back from the cluster,
      persistence across pod replacement, expansion, replica placement
- [ ] Private access — internal service reachable through the mesh and **not**
      through the public edge

### Failure tests — `tests/failure/`

Every scenario in [docs/failure-model.md](docs/failure-model.md), executed and
timed:

- [ ] One host lost under load
- [ ] One RKE2 node stopped and restarted
- [ ] One etcd member stopped and restored
- [ ] Two-node loss and quorum recovery
- [ ] Pod-fabric interface taken down
- [ ] Control-fabric loss
- [ ] Load balancer removed from the path, including Cilium agent restart
      behaviour
- [ ] MTU mismatch introduced deliberately
- [ ] Storage disk failed with a volume attached, and replica rebuild measured

### Backup and recovery

- [ ] Longhorn backup target configured
- [ ] Scheduled volume backups
- [ ] Scheduled etcd snapshots
- [ ] **Restore rehearsed for both**, with measured duration
- [ ] Runbooks written from what actually happened, in `docs/runbooks/`

### Monitoring

- [ ] Metrics and alerting for the properties this design depends on: etcd
      health and quorum margin, pod-fabric inter-node reachability, MTU path
      validity, Longhorn volume health and capacity, certificate expiry, load
      balancer backend state

### Evidence — `evidence/`

- [ ] Deployment transcripts, acceptance results, failure records and restore
      records, sanitized, dated and version-stamped

### Exit criteria

Every claim in the documentation has a corresponding assertion that has been
executed, and [docs/failure-model.md](docs/failure-model.md) can drop its
"these are predictions" caveat.

---

## v1.0 — Reproducible reference platform

**Status: planned.**

### Scope

- [ ] Clean end-to-end deployment from bare hypervisors to a working platform,
      in one documented sequence
- [ ] Compatibility matrix — validated combinations of RKE2, Cilium, Traefik,
      cert-manager, Longhorn and Gateway API versions
- [ ] Validated recovery for every failure scenario, with measured times
- [ ] An evidence bundle attached to the release
- [ ] Upgrade path documented and rehearsed for each component
- [ ] Stable, tagged release

### Exit criteria

Someone with three machines and this repository can reproduce the platform,
and the [README status table](README.md#public-reference-implementation-status)
can move rows from *Automation planned* to *Reproduced and validated* — each
cell linking to the artefact that justifies it.

---

## Explicitly out of scope

Not planned for any phase of this repository:

| Not in scope | Why |
| --- | --- |
| The distributed control-plane system | Separate work with a different failure model. This repository is the infrastructure foundation |
| Application workloads | This is the platform, not what runs on it |
| Multi-cluster or federation | The architecture is deliberately compact and single-site |
| A cloud-provider variant | The design premise is owned hardware and private L2 |
| Comparative benchmarks | Numbers without a rigorous method are worse than no numbers |

---

## How phases are numbered

Roughly [Semantic Versioning](https://semver.org): `v0.x` while the public
interface — the configuration schema in `config/` — may still change without
notice. `v1.0` is the commitment that it will not.
