# Diagrams

```text
mermaid/    diagram sources authored for this repository
article/    figures reproduced from the two published articles
```

## How the authored diagrams work

The `.mmd` files are the source of truth. Documents embed them between marker
comments, and [`scripts/sync-diagrams.sh`](../../../scripts/sync-diagrams.sh)
writes the current source into every document that embeds it:

````markdown
<!-- diagram:architecture-overview -->

```mermaid
flowchart TB
  ...
```

<!-- /diagram:architecture-overview -->
````

```bash
make diagrams        # write each source into the documents that embed it
make diagrams-check  # fail if an embedded copy has drifted
```

Markers inside a fenced code block — like the one above — are documentation
rather than embed points, and the script skips them. Fences nest by length, so
an example containing a three-backtick block needs a four-backtick fence
around it.

GitHub renders a fenced `mermaid` block directly. That choice has three
consequences worth stating, because it is a departure from committing rendered
images:

- A reader needs no toolchain, and neither does CI.
- The diagram is text, so a change to it is a readable diff rather than an
  opaque binary blob.
- There is nothing generated to fall out of date with its source. A stale
  render is worse than no render, because the source says one thing and the
  published picture says another.

Keeping a separate source file *and* an embedded copy buys the ability to edit,
lint and render one diagram on its own. `make diagrams-check` is what makes
that safe: without it, the two copies drift and the published one wins
silently.

## The authored set

| Source | Shows |
| --- | --- |
| [architecture-overview](mermaid/architecture-overview.mmd) | Internet, external load balancer, control fabric, three independent failure domains with one RKE2 server each, joined by a separate pod fabric |
| [deployment-sequence](mermaid/deployment-sequence.mmd) | The eight build stages in order, with the two gates that cannot be verified after the fact |
| [network-routing](mermaid/network-routing.mmd) | Two datapaths side by side — cross-node pod traffic over native routing, and ClusterIP resolution through the eBPF service map — each annotated with what is deliberately *not* on the path |
| [gateway-request-path](mermaid/gateway-request-path.mmd) | The packet path from client to backend pod, with the three Gateway API resources feeding into it and the owner of each |
| [tls-issuance](mermaid/tls-issuance.mmd) | The ACME HTTP-01 loop through Gateway API, and the circular bootstrap dependency a temporary certificate breaks |
| [storage-failure-domains](mermaid/storage-failure-domains.mmd) | A claim resolving to a volume with two replicas on two dedicated disks in two failure domains, and the third node as rebuild capacity |
| [private-access](mermaid/private-access.mmd) | The private administrative path through the mesh router into the cluster CIDRs, set against the public path it deliberately does not use |

## Content rules

Every authored diagram uses the example topology and nothing else:

| | Value |
| --- | --- |
| Domain | `example.com` |
| Public addresses | RFC 5737 — `203.0.113.0/24` |
| Private fabrics | RFC 1918 — `10.10.1.0/24`, `10.10.2.0/24` |
| Hosts | `host-01`–`host-03` |
| Nodes | `rke2-cp-01`–`rke2-cp-03` |
| VLANs | `101`, `102` |

Never: a real hostname, a real public address, an original VLAN identifier, an
account or resource identifier, or a provider name.

## Style

There is one rule that is easy to get wrong: **pin `fill`, `stroke` and
`color` together**.

```text
classDef edgeStyle fill:#e8f1fb,stroke:#2f6fb0,stroke-width:2px,color:#12212f
```

Setting a light `fill` without also setting `color` produces a diagram that is
readable in GitHub's light theme and unreadable in its dark theme, because the
text colour follows the theme while the fill does not. Pinning both makes the
diagram render identically either way.

Two further conventions:

- **Control line breaks with `<br/>`, and keep lines short.** Mermaid wraps
  long labels on its own and the result is usually ugly. `<br/>` is the only
  HTML used; anything richer risks being stripped, depending on how a renderer
  is configured.
- **Watch the aspect ratio.** A diagram wider than roughly 4:1 scales down far
  enough in a README column that its text stops being legible. When one gets
  too wide, the fix is usually to move detail into an adjacent table rather
  than to shrink the labels. Nested `direction` inside a subgraph is also
  worth avoiding — Mermaid ignores it whenever edges cross the subgraph
  boundary, and the layout silently becomes a tall single column.

Render locally to check before committing:

```bash
make diagrams-render     # writes .render/, which is gitignored
```

## The article figures

`article/` holds figures from the two published articles, reproduced as they
appear there. They are the author's own diagrams.

They are **not** sanitized, and that is a deliberate, recorded exception:
several show the original environment's private VLAN identifiers and RFC 1918
addressing, and two are provider-console screenshots. The reasoning is in
[SECURITY.md](../../../SECURITY.md).

The content rules above therefore apply to `mermaid/` only. Being PNGs, these
figures are also outside what any text scan can inspect, which is the second
reason the authored diagrams are text.

The two article covers are used decoratively — one on the front page, one in
[docs/articles.md](../../articles.md) — and every other figure is referenced
from the section it illustrates.
