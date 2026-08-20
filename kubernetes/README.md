# Kubernetes manifests — platform resources

Resources that are not Helm releases: the routing contract, the certificate
issuers, the storage class, tenant boundaries, and the private access path.

These are separated from [`helmfile/`](../helmfile) because they have a
different change profile. A chart is upgraded; these objects are authored, and
they are the ones a reviewer should read line by line before they reach a
cluster.

## Layout

```text
platform/
  gateway-api/          GatewayClass binding Gateways to the edge controller
  cert-issuers/         staging and production ACME ClusterIssuers
  storage/              the default StorageClass
  tenant-rbac/          namespace Role, RoleBinding and ServiceAccount
  network-policies/     default-deny, plus DNS and ingress allowances
  admission-policies/   hostname ownership enforcement
access/
  netbird/              the in-cluster mesh router
examples/
  echo-tls/             a hostname with an automatically issued certificate
  persistence/          a volume that outlives its pod
  tenant/               a complete tenant namespace
```

## The contracts these objects establish

**Gateway naming.** A shared `ClusterIssuer` solves an ACME challenge by
attaching a temporary `HTTPRoute` to a Gateway in the *requesting* namespace,
so it has to know that Gateway's name and listener name ahead of time. Every
tenant Gateway is therefore named `platform-gateway` with an HTTP listener
named `http`. This is a naming contract, not a preference: break it and
certificate issuance fails for that tenant alone, which is an unpleasant thing
to debug.

**One routing model.** Gateway API only. The edge controller's own custom
resources and the Ingress provider are both disabled, so there is exactly one
way to publish a route and one place to audit what is published.

**Route attachment is scoped.** `allowedRoutes.namespaces.from: Same` means an
`HTTPRoute` in one namespace cannot attach itself to another namespace's
listener.

**Storage defaults are safe, not convenient.** `reclaimPolicy: Retain` means
deleting a claim releases the volume without erasing the data. The cost is that
reclaiming capacity becomes a deliberate act, and that manual step is the
safety property being bought.

## The boundary RBAC cannot express

RBAC authorises verbs on resource kinds. It can say *this subject may create
Gateways in this namespace*. It cannot say *this subject may only create
Gateways for hostnames it owns*, because the hostname is a field inside the
object and Kubernetes authorisation acts on the API call rather than on field
values.

`admission-policies/` exists to close that gap. Until it is enforced, tenancy
depends on operator discipline, and this repository says so rather than
implying otherwise.

## Current state

The contracts above are specified and the manifests are not yet committed.
Where these objects came from is recorded in the deployment steps in the
[project README](../README.md).
