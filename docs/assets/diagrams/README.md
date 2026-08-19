# Diagrams

Two sets of figures.

```text
article/    figures from the published write-up, as they appear there
sources/    D2 diagram sources authored for this repository
rendered/   the committed SVG renders of those sources
```

The D2 source is the artefact under review — a diagram change should be a
readable diff, not an opaque binary. The SVG is committed alongside it so that
GitHub, and anyone reading the documentation, sees the picture without needing
a toolchain.

## Article figures

`article/` holds the diagrams from the two published articles, reproduced as
they appear there. They cover material the repository diagrams do not — the
hypervisor bridge layout, the Cilium bootstrap deadlock, the VXLAN comparison,
the Ingress-versus-Gateway-API ownership split, the Traefik capability chain,
and the RBAC-versus-admission-policy boundary.

Several of them show the original lab's VLAN IDs and RFC 1918 addressing
rather than the example topology used in the prose. That is deliberate and is
noted in [SECURITY.md](../../../SECURITY.md).

Raster figures cannot be text-scanned, so anything added there is reviewed by
eye rather than by the safety script.

## Repository diagrams

| Diagram | Source | Shows |
| --- | --- | --- |
| [architecture-overview.svg](rendered/architecture-overview.svg) | [`.d2`](sources/architecture-overview.d2) | Internet → external load balancer → control fabric → three independent failure domains, one RKE2 server node each, joined by a separate pod fabric. Annotates etcd quorum, native routing and the absence of an overlay. This is the hero image in the README. |
| [network-routing.svg](rendered/network-routing.svg) | [`.d2`](sources/network-routing.d2) | Two datapaths side by side: cross-node pod-to-pod via Cilium, a Linux route and the pod fabric; and ClusterIP resolution through the eBPF service map. Each is annotated with what is explicitly *not* on the path — no VXLAN, no iptables service chains. |
| [gateway-tls-flow.svg](rendered/gateway-tls-flow.svg) | [`.d2`](sources/gateway-tls-flow.d2) | The public request path from client to backend pod, the cert-manager ACME HTTP-01 issuance loop including the certificate bootstrap dependency, and the GatewayClass / Gateway / HTTPRoute ownership split. |
| [storage-failure-domains.svg](rendered/storage-failure-domains.svg) | [`.d2`](sources/storage-failure-domains.d2) | Three hosts, one node each, a dedicated storage disk per node, a volume with two replicas in different failure domains, and `Retain` behaviour — with an explicit statement that two replicas is not a backup. |
| [private-access.svg](rendered/private-access.svg) | [`.d2`](sources/private-access.d2) | The private administrative path through the mesh router pod into the cluster CIDRs, set against the public ingress path it deliberately does not use. |

## Rendering

D2 is not required to read this repository — the SVGs are committed. It is
required to change a diagram.

```bash
# Install: https://d2lang.com/tour/install

cd docs/assets/diagrams/sources
for f in *.d2; do
  d2 --layout elk --theme 0 --pad 40 "$f" "../rendered/${f%.d2}.svg"
done
```

Or from the repository root:

```bash
make diagrams
```

Settings are fixed so that regenerating a diagram produces a minimal diff:

| Setting | Value | Why |
| --- | --- | --- |
| `--layout elk` | ELK | Handles layered graphs with grouped containers better than dagre here |
| `--theme 0` | Neutral default | Colour is applied per-class in the source, so the theme stays out of the way |
| `--pad 40` | 40px | Keeps the drawing off the edge when embedded in a Markdown page |

Regenerate and commit both files in the same change. A source file whose SVG
is stale is worse than no SVG.

## Style conventions

Applied through D2 `classes:` blocks at the top of each source file rather
than inline, so that changing the palette is one edit.

| Element | Treatment |
| --- | --- |
| Background | Light. These are read on GitHub, in a browser, and in a PDF |
| External / edge components | Blue fill `#eaf2fb`, blue stroke `#2f6fb0` |
| Fabrics and kernel-level datapath | Green fill `#eef7f1`, green stroke `#2e7d5b` |
| Failure domains | Dashed grey border, near-white fill |
| Ownership / trust boundaries | Purple fill `#f6f2fb`, purple stroke `#6b4fa0` |
| Explanatory notes | Amber fill `#fffaeb` |
| Risks and things that are *not* on a path | Red fill `#fdf2f2`, red stroke `#b04a4a` |
| Corners | Rounded, 6–10px |

Two habits that carry more weight than the palette:

**Show what is absent.** Several diagrams call out what is deliberately not on
a path — no VXLAN outer header, no iptables service chains, no public route to
administrative services. A diagram that only shows what exists cannot express
a design decision that was about removing something.

**Put the caveat in the picture.** "Two replicas is not a backup" belongs on
the storage diagram, not only in the prose beneath it. Diagrams get screenshot
and pasted into conversations without their surrounding text.

## Content rules

Diagrams are published artefacts and are scanned by
[`scripts/check-public-safety.sh`](../../../scripts/check-public-safety.sh),
which reads SVG text content as well as the D2 sources.

- Synthetic values only, consistent with
  [`config/examples/lab.yaml`](../../../config/examples/lab.yaml).
- No organisation or customer names, logos, or branding.
- No real domains, public IP addresses, VLAN IDs, hostnames or account
  identifiers.
- No credentials, tokens or key material.
- No screenshots. Screenshots leak whatever else was on the screen, do not
  diff, and cannot be regenerated when the architecture changes.

The values used throughout: `example.com`, `host-01`–`host-03`,
`rke2-cp-01`–`rke2-cp-03`, `203.0.113.10` (RFC 5737), `10.10.0.0/16` and
`192.168.100.0/24` (RFC 1918), VLAN 101 and 102.

These rules apply to `sources/` and `rendered/`. Figures in `article/` are
reproduced as published.
