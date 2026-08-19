# Helmfile

**Status: Planned — v0.2**

Declarative management of the platform's Helm releases: the CNI, the edge, TLS
automation, storage, and private access.

## Why this is empty

This is [v0.2](../ROADMAP.md) work. The source implementation installed these
components with individual `helm upgrade --install` commands against values
files. That works and is reproducible by a careful person following a
document; it is not reproducible by a command.

## What will belong here

| Release | Namespace | Purpose |
| --- | --- | --- |
| `cilium` | `kube-system` | CNI, native routing, eBPF kube-proxy replacement, Hubble |
| `traefik` | `traefik-system` | Gateway API implementation on host ports 80 and 443 |
| `cert-manager` | `cert-manager` | Certificate lifecycle with Gateway API support |
| `longhorn` | `longhorn-system` | Replicated block storage |
| Mesh router | `netbird` | Private administrative routing |

Values are templated from
[`../config/examples/lab.yaml`](../config/examples/lab.yaml), so that the pod
CIDR, the MTU, the API endpoint and the pod-fabric interface are stated once
and consumed everywhere they appear.

## What does not belong here

- **Cluster bootstrap.** [`../ansible/`](../ansible/).
- **Non-Helm Kubernetes resources.** GatewayClass, ClusterIssuers, the
  StorageClass and RBAC are [`../kubernetes/`](../kubernetes/) — they are
  written as explicit manifests precisely so they are reviewable rather than
  chart-generated.
- **Secrets.** ACME account details and the mesh enrolment key are resolved at
  deploy time. Encrypted-at-rest with SOPS is acceptable; plaintext is not.
- **Unpinned versions.** Every chart version and every image digest pinned. A
  reference architecture whose component versions drift is not a reference.

## Ordering the automation must respect

Helmfile's dependency ordering exists for exactly this — the source
implementation hit several of these as real failures:

```text
1. Gateway API CRDs      before Traefik has anything useful to watch
2. Cilium                before anything else can network
3. cert-manager          before ClusterIssuers can be created
4. Traefik               after the CRDs
5. Longhorn              after storage disks are mounted (Ansible)
6. Mesh router           after the cluster networks exist
```

Install the CRDs with server-side apply. Client-side apply stores the previous
manifest in an annotation, and the Gateway API CRDs are large enough to exceed
the annotation size limit.

## Configuration facts the values must carry

These are the settings that make the architecture what it is. Getting any of
them wrong produces a cluster that runs and quietly does something different
from the design:

| Component | Setting | Why |
| --- | --- | --- |
| Cilium | `routingMode: native`, `autoDirectNodeRoutes: true` | No overlay; nodes route each other's pod CIDRs directly ([ADR-0003](../docs/adr/0003-cilium-native-routing.md)) |
| Cilium | `kubeProxyReplacement: true` | eBPF service datapath ([ADR-0004](../docs/adr/0004-cilium-kube-proxy-replacement.md)) |
| Cilium | `k8sServiceHost` = load-balancer private address | Bootstrap without Service forwarding |
| Cilium | `MTU` matching the fabric | Inherited constraint, not a tuning value |
| Cilium | `nodePort.directRoutingDevice` = pod-fabric interface | Keeps pod traffic on the data path |
| Traefik | DaemonSet + `hostNetwork`, `service.enabled: false` | The external LB already forwards the standard ports ([ADR-0006](../docs/adr/0006-traefik-host-network.md)) |
| Traefik | Gateway API provider only | One routing model ([ADR-0005](../docs/adr/0005-gateway-api.md)) |
| Traefik | Control-plane tolerations | Every node is a control-plane node |
| cert-manager | `enableGatewayAPI: true` | HTTP-01 solving through Gateway API |
| Longhorn | `defaultReplicaCount: 2`, `reclaimPolicy: Retain` | Matched to this cluster's failure model ([ADR-0007](../docs/adr/0007-longhorn-replication.md)) |
| Longhorn | Tolerations on **every** sub-component | Manager, driver, UI, both webhooks and the recovery backend each need their own |
| Longhorn | `persistence.defaultClass: false` | The platform defines its own StorageClass explicitly |

That Longhorn toleration row caused a real failure in the source
implementation — one missing toleration left a single component `Pending`
while the rest of the release looked healthy.

## Planned layout

```text
helmfile/
├── README.md
├── helmfile.yaml
├── environments/
│   └── lab.yaml            # derived from config/
└── values/
    ├── cilium.yaml.gotmpl
    ├── traefik.yaml.gotmpl
    ├── cert-manager.yaml.gotmpl
    └── longhorn.yaml.gotmpl
```

## Definition of done for v0.2

- `helmfile diff` is clean after `helmfile apply` — idempotent.
- Every chart version and image digest pinned.
- Values templated from `config/`, not duplicated across files.
- Post-install checks assert the properties, not just the release status:
  kube-proxy absent, pod-fabric routes present, host ports bound, the platform
  StorageClass default with `Retain`.
