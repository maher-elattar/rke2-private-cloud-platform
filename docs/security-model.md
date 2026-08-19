# Security model

Trust boundaries, what is enforced at each one, and — at least as important —
what is not.

Two things this document deliberately does. It separates **what the source
implementation actually enforced** from **what is planned for this public
reconstruction**. And it names gaps in plain language rather than describing
them as future enhancements. A platform's security posture is what it enforces
today, not what its roadmap says.

---

## 1. Trust boundaries

```text
┌─ INTERNET ─────────────────────────────────────────────────────────┐
│  Untrusted. Anything can connect to the public edge.               │
└────────────────────────────────┬───────────────────────────────────┘
                                 │  TCP :80 :443 only
┌─ PUBLIC EDGE ──────────────────▼───────────────────────────────────┐
│  L4 load balancer → Traefik → Gateway → HTTPRoute                  │
│  Enforced: hostname routing, TLS termination, namespace attachment │
└────────────────────────────────┬───────────────────────────────────┘
                                 │
┌─ CLUSTER NETWORK ──────────────▼───────────────────────────────────┐
│  Pod CIDR 10.42.0.0/16 · Service CIDR 10.43.0.0/16                 │
│  Enforced: nothing. Any pod can reach any pod or Service.          │
└────────────────────────────────┬───────────────────────────────────┘
                                 │
┌─ NAMESPACE ────────────────────▼───────────────────────────────────┐
│  Enforced: RBAC on API verbs and resource kinds                    │
│  Not enforced: field-level ownership (e.g. which hostname)         │
└────────────────────────────────────────────────────────────────────┘

┌─ ADMINISTRATIVE PATH ──────────────────────────────────────────────┐
│  Private mesh → router pod → cluster CIDRs                         │
│  Enforced: mesh peer identity and group policy                     │
│  Not enforced: authentication on the individual services reached   │
└────────────────────────────────────────────────────────────────────┘

┌─ CONTROL FABRIC ───────────────────────────────────────────────────┐
│  API :6443 · supervisor :9345 · etcd :2379-2380 · kubelet :10250   │
│  Reachable from: the three nodes and the load balancer             │
└────────────────────────────────────────────────────────────────────┘

┌─ POD FABRIC ───────────────────────────────────────────────────────┐
│  Node-to-node only. All IP traffic between the three node          │
│  addresses; everything else denied.                                │
└────────────────────────────────────────────────────────────────────┘
```

---

## 2. The public edge

**Exposed:** exactly four TCP ports on the load balancer — 6443, 9345, 80 and
443. Nothing else from the internet reaches the cluster.

**What is enforced:**

| Control | Effect |
| --- | --- |
| Hostname routing | A request only reaches a backend if its `Host`/SNI matches a declared `Gateway` listener hostname. Requests for unknown hostnames get a 404, not a default backend |
| TLS termination at the Gateway | Certificates are per-hostname, referenced by Secret, issued and renewed automatically |
| `allowedRoutes.namespaces.from: Same` | An `HTTPRoute` in one namespace cannot attach itself to another namespace's `Gateway` |
| Gateway API only | Traefik's own CRD provider and the Ingress provider are both disabled, so there is exactly one way to publish a route and one place to audit |
| Traefik runs unprivileged | UID 65532, all capabilities dropped except `NET_BIND_SERVICE`, `seccompProfile: RuntimeDefault` |

**Ports 6443 and 9345 are exposed to the internet.** This is worth stating
plainly rather than leaving implicit.

- `:6443` — the Kubernetes API. Protected by TLS and Kubernetes
  authentication, and RKE2's defaults target CIS hardening. It is nonetheless
  an authentication surface reachable from anywhere. The stronger posture is
  to restrict it to known source ranges, or to move API access entirely onto
  the private mesh path and stop publishing it. This was not done.
- `:9345` — the RKE2 supervisor and node registration endpoint. It requires
  the cluster token, so exposure is not immediately exploitable, but there is
  no reason for it to be reachable from the internet: only nodes on the
  private network need it.

**Improvement planned for this reconstruction:** source-range restriction on
both ports, expressed in the configuration contract rather than clicked into a
console.

---

## 3. Control-plane exposure

| Surface | Reachable from | Assessment |
| --- | --- | --- |
| API `:6443` | Internet, via the load balancer | Authenticated, but broadly exposed. Should be restricted |
| Supervisor `:9345` | Internet, via the load balancer | Token-protected. Should not be public at all |
| etcd `:2379-2380` | Control fabric only | Correct |
| kubelet `:10250` | Control fabric only | Correct |
| Traefik dashboard `:9000` | Node-local | Not published externally |

**The cluster token** is the credential that matters most here. It authorises
a node to join as a *server* — control plane and etcd member. Compromise is
equivalent to cluster compromise. It must live in a secret store, never in
version control, and rotating it re-keys the cluster.

**`write-kubeconfig-mode: "0644"`** was set in the source implementation.
That makes the admin kubeconfig world-readable on the node filesystem, which
is convenient during a build and wrong afterwards: any local user or any
container that mounts that path reads cluster-admin credentials. This
reconstruction defaults to `0600` and treats the wider mode as a bootstrap-only
convenience.

---

## 4. Administrative access

The design goal: administrative interfaces are reachable by authorised
operators and by nobody else.

**How it works.** A single mesh peer inside the cluster advertises the pod and
Service CIDRs to the private mesh. Authorised devices get a route to
`10.42.0.0/16` and `10.43.0.0/16`. Internal services stay as ordinary
ClusterIP Services with no `Gateway`, no `HTTPRoute` and no public hostname.

**Why this is a stronger boundary than the alternatives.** Publishing an
administrative UI through the public edge and adding authentication in front
of it means the service is internet-reachable and its protection is a
configuration that can be wrong. Here there is no path at all from the
internet — the boundary is the absence of a route, not a rule.

**What is enforced:** mesh peer enrolment, device identity, and a policy
whose source is an administrator group and whose destination is the cluster
networks.

**What is not enforced, and matters:**

| Gap | Consequence |
| --- | --- |
| The services behind the mesh have no authentication of their own | Reaching the network is reaching the service. A compromised authorised device has direct access to every internal UI |
| The router pod holds `NET_ADMIN` | It is network infrastructure inside the workload plane, and a high-value target |
| The router advertises entire CIDRs | Access is all-or-nothing; there is no per-service granularity |
| Single replica | Losing the pod removes administrative access until it reschedules |

The source implementation also granted `SYS_RESOURCE` and `SYS_ADMIN` to that
container. `SYS_ADMIN` in particular is close to root-equivalent, and it is
the kind of capability that gets added while making something work and never
removed afterwards. **Improvement planned for this reconstruction:** run the
router with the minimum capability set that actually works — `NET_ADMIN` plus
the required sysctl — and document why anything beyond that is needed if it
turns out to be.

---

## 5. Secrets

**Handled correctly in the source implementation:**

- The RKE2 token, the mesh enrolment key and the ACME account details were
  kept in a secret vault, not in the repository.
- Manifests used placeholders (`<RKE2_TOKEN_FROM_VAULT>`,
  `<NEW_NETBIRD_SETUP_KEY>`), so the committed files were templates.
- A compromised mesh key was replaced rather than reused — a documented
  instruction not to reuse an exposed key.

**Weaknesses:**

| Issue | Consequence |
| --- | --- |
| Kubernetes Secrets are base64, not encrypted at rest by default | Anyone with etcd access or sufficient RBAC reads them in plaintext |
| Tenant Role grants full CRUD on `secrets` in the namespace | A tenant can read every Secret in their namespace, including TLS private keys |
| No encryption-at-rest configuration | Node disk access is Secret access |
| Substitution was manual | A manual step before `kubectl apply` is a step that eventually gets skipped or done wrong |

**Improvements planned for this reconstruction:**

- Encrypted secrets at rest in Git (SOPS with age) so that what is committed
  is ciphertext and the plaintext never exists in the repository.
- Kubernetes encryption-at-rest enabled for Secret resources.
- Secret material resolved by the deployment pipeline, not by an operator
  editing a file.
- `scripts/check-public-safety.sh` and Gitleaks in CI, so that a mistake here
  is caught before it becomes a published mistake.

---

## 6. Namespace boundaries

Tenants get a namespace-scoped `Role` — deliberately not a `ClusterRole`:

| Resources | Verbs |
| --- | --- |
| `services`, `secrets`, `configmaps`, `pods`, `persistentvolumeclaims` | full CRUD |
| `deployments`, `replicasets` | full CRUD |
| `gateways`, `httproutes` | full CRUD |
| `certificates`, `certificaterequests` | full CRUD |
| `orders`, `challenges` (ACME) | **read-only** |

Making ACME `Order` and `Challenge` read-only is a good detail: cert-manager
owns their lifecycle, and a tenant only needs enough visibility to understand
why issuance failed. Granting write access there would let a tenant interfere
with a controller-owned workflow.

**What namespace isolation does not give you here:**

- **No network isolation.** Kubernetes NetworkPolicy is not applied. A pod in
  one tenant namespace can open a connection to any pod or Service in any
  other namespace. Cilium enforces policy well and this is a configuration
  gap, not a capability gap.
- **No resource isolation.** No `ResourceQuota` and no `LimitRange`. A tenant
  workload can consume enough CPU, memory or disk I/O to degrade the API
  server and etcd running on the same node — which, given every node is a
  control-plane node, is every node.
- **No admission control.** See below.

---

## 7. Hostname ownership — the structural gap

This is the most interesting limitation in the design, because it is a real
boundary that RBAC is architecturally incapable of enforcing.

RBAC authorises **verbs on resource kinds**:

> this subject may `create` `gateways` in namespace `tenant-a`

It cannot express:

> this subject may only create Gateways whose `hostname` is a name they own

The hostname is a *field inside the object*. Kubernetes authorisation operates
on the API call, not on field values. So a tenant with permission to create a
`Gateway` in their own namespace can declare a hostname belonging to another
tenant.

**Why the platform is not currently broken by this.** Namespaces and
hostnames are created by a platform operator, so the trust model is
operational rather than technical. The `ClusterIssuer` naming contract adds
friction — a tenant Gateway must be named `platform-gateway` with a listener
named `http` for shared-issuer certificate solving to work — but friction is
not a control.

**Why it stops being acceptable.** The moment a control plane creates tenant
resources from an API, the operator is no longer in the path, and the only
thing standing between tenants is a convention.

**The required control:**

```text
Tenant submits Gateway
        ↓
Admission policy (validating webhook or policy engine)
        ↓
Does this tenant own this hostname?
   yes ↓            ↓ no
  admit           reject
```

backed by authoritative tenant-to-domain records.

**Status: not implemented, in either the source implementation or this
reconstruction.** It is named here rather than buried because a platform that
looks multi-tenant but enforces tenancy by operator discipline should say so.

---

## 8. Storage security

| Property | Status |
| --- | --- |
| Volume data at rest | **Not encrypted.** Node disk access is volume data access |
| Volume access | Enforced by Kubernetes PVC binding and namespace scope |
| Accidental deletion | Mitigated by `reclaimPolicy: Retain` |
| Corruption, ransomware, mass deletion | **No protection.** Replication copies the damage; there are no backups |
| Storage UI | ClusterIP only, reachable through the private mesh, with no authentication of its own |
| Capacity exhaustion | Not monitored. A workload can fill a node's storage disk |

Replication protects against hardware failure. It is not a security control
and not a backup. See [storage-design.md](storage-design.md).

---

## 9. Supply chain and CI

**Source implementation risks:**

| Risk | Detail |
| --- | --- |
| `image: netbirdio/netbird:latest` | A mutable tag on a pod with `NET_ADMIN`. What runs after a restart is not what was reviewed |
| `curl \| sh` installers | RKE2 and Helm were installed by piping a remote script to a shell, without checksum verification |
| No image digest pinning | Tags are mutable; digests are not |
| No signature verification | Nothing verifies chart or image provenance |
| No SBOM or vulnerability scanning | Unknown exposure to published CVEs |

**Reconstruction risks (this repository, today):**

| Risk | Control |
| --- | --- |
| A committed secret | Gitleaks + `scripts/check-public-safety.sh` on every push |
| Leaked identifiers from the source environment | The publication safety script, with a local, uncommitted list of original identifiers |
| Untrusted GitHub Actions | Workflows use pinned actions, `permissions: contents: read`, and require no infrastructure credentials |
| Malicious pull request | Workflows run no deployment steps and hold no secrets |

**Improvements planned for v0.2:**

- Pin container images by digest, never `latest`.
- Verify installer checksums instead of piping to a shell.
- Pin Helm chart versions in Helmfile, which the source implementation already
  did for most components.
- Add SBOM generation and image scanning to CI.

---

## 10. Known limitations, consolidated

Ordered by how much they would matter if this platform held production data.

| # | Limitation | Impact | Status |
| --- | --- | --- | --- |
| 1 | No backups of volumes or etcd | Total data loss from corruption, ransomware or site failure | Planned v0.3 |
| 2 | No admission control on hostname ownership | Tenant boundary depends on operator discipline | Not planned before multi-tenant self-service |
| 3 | No NetworkPolicy | A compromised pod reaches everything | Planned v0.2 |
| 4 | No encryption at rest — Secrets or volumes | Node disk access is credential and data access | Planned v0.2 |
| 5 | API and supervisor ports exposed to the internet | Broad authentication surface | Planned v0.2 — source-range restriction |
| 6 | Router pod holds `SYS_ADMIN` in the source implementation | Near root-equivalent capability in the workload plane | Planned v0.2 — reduce to minimum |
| 7 | No resource quotas | Tenant workload can degrade the control plane on the same node | Planned v0.2 |
| 8 | Mutable image tags | Unreviewed code after a restart | Planned v0.2 |
| 9 | `write-kubeconfig-mode: 0644` | World-readable admin credentials on the node | Planned v0.2 — default to `0600` |
| 10 | No monitoring, alerting or audit-log review | Compromise and failure both go unnoticed | Planned v0.3 |

---

## 11. Reporting a problem

Security issues in **this repository** — a leaked identifier, a secret in
history, an unsafe example — should be reported per [SECURITY.md](../SECURITY.md).

This repository contains no live infrastructure, no credentials and no
connection to any running system. It is documentation and, in later phases,
automation source.
