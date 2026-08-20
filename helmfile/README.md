# Helmfile — platform components

Helmfile owns the four Helm releases that turn a bare RKE2 cluster into a
platform: the CNI, the edge, certificate automation, and storage.

A `helm install` typed at a terminal is a decision nobody can review. The same
release declared here has a pinned chart version, templated values, a recorded
dependency order, and a diff that can be read before it is applied.

## Layout

```text
helmfile.yaml.gotmpl      releases, versions, and the order they converge in
environments/
  <env>.yaml              values bound to one environment
values/
  cilium.yaml.gotmpl
  traefik.yaml.gotmpl
  cert-manager.yaml.gotmpl
  longhorn.yaml.gotmpl
```

## Release order, and why it is not arbitrary

| # | Release | Depends on | Reason |
| --- | --- | --- | --- |
| 1 | Gateway API CRDs | Nothing in cluster | Traefik and cert-manager both watch these kinds; a controller that starts before its CRDs exist logs errors and needs a restart |
| 2 | Cilium | A reachable API endpoint that is not a Kubernetes Service | Until the CNI is running, no pod networking exists and nodes stay `NotReady` |
| 3 | Traefik | Cilium, Gateway API CRDs | Needs pod networking and the kinds it implements |
| 4 | cert-manager | Gateway API CRDs, Traefik | Its HTTP-01 solver attaches a route to a live Gateway |
| 5 | Longhorn | Cilium | Replication rides pod networking |

Cilium's position is the subtle one. It cannot bootstrap through the
`kubernetes` Service, because Service forwarding is precisely what Cilium is
about to provide. It is pointed at the load balancer's private address, and
that endpoint has to be *proven* reachable first — otherwise every later
symptom looks like a CNI fault and the investigation starts in the wrong layer.

## Contract

- **Every chart and application version is pinned.** An unpinned chart turns a
  redeploy into an unplanned upgrade. This is not hypothetical: a values file
  can pin an application version while the chart around it moves, and the two
  then disagree silently.
- **Every environment-specific value is templated.** Addresses, MTU, CIDRs,
  hostnames and disk paths come from the environment configuration in
  [`config/`](../config), so the same release definitions describe a lab and a
  production topology.
- **CRDs are vendored or checksummed.** Applying a moving URL from the internet
  means the cluster receives whatever that URL served today.
- **No secret material.** ACME account details and the mesh enrolment key are
  referenced, never inlined. See [`SECURITY.md`](../SECURITY.md).

## Current state

The release set, ordering constraints and value contract above are specified;
the Helmfile sources are not yet committed. The component versions this
platform was built and exercised on are recorded in the component baseline in
the [project README](../README.md).
