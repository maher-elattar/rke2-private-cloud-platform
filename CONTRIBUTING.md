# Contributing

This is a reference architecture and portfolio project rather than a shipped
product, so the most valuable contributions are corrections and disagreements
rather than features.

## Most useful contributions

**Technical corrections.** If something here is wrong — a claim about Cilium's
behaviour, an incorrect statement about etcd quorum, a command that does not
do what the text says — that is worth an issue or a PR.

**Disagreement with a decision.** The [ADRs](docs/adr/) exist to be argued
with. If a decision is wrong for reasons the ADR does not address, say so. The
useful form is: which constraint was misjudged, and what the alternative
costs.

**Gaps that are not documented.** The [security model](docs/security-model.md)
and [failure model](docs/failure-model.md) list known limitations. Something
missing from both lists is a real finding.

**Publication safety issues.** An identifier, address or credential that
should not be here. See [SECURITY.md](SECURITY.md) — report privately, not in
a public issue.

## Ground rules

### Synthetic values only

Every address, hostname, domain and VLAN ID must come from the documentation
or private ranges already in use:

| Category | Value |
| --- | --- |
| Domain | `example.com` |
| Public addresses | `203.0.113.0/24` |
| Private addresses | `10.10.0.0/16`, `192.168.100.0/24` |
| Hypervisors | `host-01`–`host-03` |
| Nodes | `rke2-cp-01`–`rke2-cp-03` |
| VLANs | `101`, `102` |

The authoritative set is
[`config/examples/lab.yaml`](config/examples/lab.yaml). Anything else is a
publication-safety problem, not a style preference.

### No secrets, ever

Not real ones, and not realistic-looking placeholders that a scanner will
flag. Use `<angle-bracket-descriptions>`.

### Claims must be qualified

The distinction is used consistently and matters more than the prose:

| Term | Means |
| --- | --- |
| **Implemented** | Deployed and running in the source environment |
| **Validated** | A command was run and its output checked |
| **Predicted** | Reasoned from the design, not observed |
| **Planned** | Not built |

Do not promote a claim from *predicted* to *validated* without the evidence
that justifies it, and put that evidence in [`evidence/`](evidence/).

### Do not make the repository look more complete than it is

The [status table](README.md#public-reference-implementation-status) separates
what the source environment ran from what this repository provides. Keep it
accurate. A PR that adds a capability must update that row; a PR that adds
documentation about a capability must not.

## Before opening a PR

```bash
make check          # markdown lint, link check, structure, safety scan
make diagrams       # only if you changed a .d2 source
```

If you changed a diagram, commit the `.d2` **and** the regenerated `.svg` in
the same change. A source whose render is stale is worse than no render.

CI runs documentation validation and secret scanning. Neither requires any
infrastructure credentials, and no workflow in this repository holds a secret
or deploys anything.

## Writing style

The documentation has a consistent voice and it is worth matching:

- **State the cost of every decision.** A decision documented only by its
  benefits has not been documented.
- **Say what is missing.** Gaps appear in the document where they matter, not
  only in the roadmap.
- **Explain the reasoning, not just the configuration.** `numberOfReplicas: 2`
  is a setting; *two replicas because losing two of three nodes already costs
  etcd quorum* is the useful part.
- **Prefer the specific.** "This caused a real failure during the build" beats
  "this can be problematic".
- No marketing language. No invented numbers — no performance figures, uptime
  percentages or business-impact claims that were not measured.

## Adding an ADR

Number sequentially and follow the existing format: Status, Context, Decision,
Alternatives considered, Consequences, Operational implications.

The last two sections are where the value is. If the alternatives section
dismisses options in a sentence each, the decision has not been examined.

Never edit an accepted ADR to reflect a change of mind — write a new one that
supersedes it, and mark the original. The record of what was believed at the
time is the point.

## Adding to a planned directory

`terraform/`, `ansible/`, `helmfile/`, `kubernetes/`, `tests/` and `evidence/`
are empty on purpose, and each README states what belongs there and which
phase populates it. Please read it before adding files — a partial
implementation that makes a directory look populated is worse than an honest
empty one.

## Commits

Conventional-commit prefixes: `docs:`, `feat:`, `fix:`, `ci:`, `chore:`,
`refactor:`. Present tense, and a body when the change needs a reason.

## Code of conduct

Be straightforward and technical. Disagreement about engineering decisions is
welcome and is most of the point; personal remarks are not.
