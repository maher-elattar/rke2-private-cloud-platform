# Security policy

## What this repository is

Architecture documentation for a Kubernetes platform. It contains no
credentials, no key material, and no connection to any running system.

There is nothing here to compromise at runtime. The security concern for this
repository is **publication safety**: that no credential or secret ever lands
in it.

## Reporting

**Do not open a public issue for anything sensitive.** Use GitHub's private
vulnerability reporting on this repository, or contact the maintainer
privately.

Report:

- A credential, token, key or certificate committed anywhere, including in
  Git history
- An organisation or customer name, or any third-party identifier
- An example configuration that is unsafe if copied as-is
- A vulnerability in tooling this repository ships

Please include the file and line, or the commit, and what you believe the
exposure is. A first response should be expected within a few days.

If you find a credential here, assume it is live and report it as such —
rotating a credential that turned out to be an example costs an hour, and the
opposite mistake costs considerably more.

## The example topology

The prose, the configuration contract and the Mermaid diagrams use one
consistent example topology:

| Category | What is used |
| --- | --- |
| Domain | `example.com` (RFC 2606) |
| Public addresses | `203.0.113.0/24` (RFC 5737 TEST-NET-3) |
| Private addresses | `10.10.0.0/16`, `192.168.100.0/24` (RFC 1918) |
| Hypervisors | `host-01`, `host-02`, `host-03` |
| Nodes | `rke2-cp-01`, `rke2-cp-02`, `rke2-cp-03` |
| VLAN IDs | `101`, `102` |
| Kubernetes object names | `platform-gateway`, `platform-block`, `platform-acme-issuer` |

Using one set of values everywhere means a reader can follow an address from
the configuration file through the network document into a diagram without
having to re-map it.

**Exception, stated so the claim is accurate:** the figures under
`docs/assets/diagrams/article/` are reproduced from the published articles as
they appear there, and several show the original lab's VLAN IDs and RFC 1918
addressing rather than the example topology.

**RFC 1918 addressing is not automatically safe to publish.** A set of subnets,
a load-balancer private address and per-node addresses together describe a real
network. That is a deliberate decision to make per repository, not an
assumption to inherit.

## Enforcement

Two overlapping checks, deliberately not redundant.

### `scripts/check-public-safety.sh`

```bash
scripts/check-public-safety.sh              # working tree
scripts/check-public-safety.sh --history    # plus all Git history
```

Checks for private keys, cloud and platform tokens, JWTs, hard-coded
credential assignments, kubeconfigs, `.env` files, Terraform state, Kubernetes
Secrets with inline data, addresses and domains outside the documentation
ranges, nested Git repositories, and embedded raster images in SVGs.

It also checks for a **local denylist of identifiers** read from
`.public-safety-identifiers`, which is **not committed** — committing the
values you are trying to keep out, so that a scanner can find them, would
publish exactly what the scan exists to prevent. The categories to fill in are
enumerated in `.public-safety-identifiers.example`.

That check is inherently local. CI cannot run it, so it must be run by a human
before publishing and before any push that adds documentation.

### Gitleaks

Configured in [`.gitleaks.toml`](.gitleaks.toml) and run in CI on every push
and pull request, over the full history. It covers known credential formats
across many providers; the safety script covers this project's specific
publication risks.

## Before publishing anything

1. `scripts/check-public-safety.sh --history` with the identifier file present
2. `gitleaks detect --source . --config .gitleaks.toml`
3. Read the diff. Automated checks catch patterns; a real hostname in prose is
   found by reading.
4. Check SVG text content — diagrams are published artefacts and their labels
   are searchable text. Raster figures are not text-scannable and must be
   reviewed by eye
5. Check `git config` and `git remote -v`
6. Confirm no nested Git repository exists anywhere in the tree

## Secrets that must never appear here

| Secret | Why it matters |
| --- | --- |
| RKE2 cluster token | Authorises a node to join as a control-plane and etcd member. Compromise is cluster compromise |
| Mesh enrolment key | Grants a peer access to the private network, and therefore to the cluster's internal CIDRs |
| ACME account key | Allows certificate issuance for validated hostnames |
| kubeconfig | Contains client certificates or tokens for the cluster |
| Provider API tokens | Control the infrastructure the cluster runs on |

If any of these has been exposed anywhere, **rotate it**. Do not rely on
removing it from a repository — assume it was fetched.

## Security of the architecture itself

Trust boundaries, what each enforces, and a consolidated list of what this
design does *not* protect against are in
[docs/security-model.md](docs/security-model.md). The significant gaps —
no backups, no NetworkPolicy, no encryption at rest, no admission control on
hostname ownership — are documented there rather than left implicit.

This is a reference architecture. Adapt it to your own threat model before
running it, starting with those gaps.

## Supported versions

Only the latest commit on the default branch. This is a reference
architecture, not shipped software, and there are no maintained release
branches.
