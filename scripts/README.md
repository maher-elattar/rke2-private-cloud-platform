# Scripts

Repository tooling. Everything here runs against the repository itself and
needs no infrastructure, no cluster and no credentials.

## Contents

| Script | Purpose |
| --- | --- |
| [`check-public-safety.sh`](check-public-safety.sh) | Publication safety scan — credentials, key material, sensitive files, non-synthetic network values, and identifiers from the original environment |

## `check-public-safety.sh`

```bash
scripts/check-public-safety.sh              # scan the working tree
scripts/check-public-safety.sh --history    # also scan all Git history
```

Or via `make`:

```bash
make check-safety
make check-safety-history
```

Exit codes: `0` clean, `1` findings, `2` usage or environment error.

### The two halves

**Generic checks** always run. They look for private keys, cloud and platform
tokens, JWTs, hard-coded credential assignments, kubeconfigs, `.env` files,
Terraform state, Kubernetes Secrets with inline data, and IP addresses or
domains outside the documentation ranges. Every pattern is safe to commit.

**Original-environment identifier checks** require a local file that is
deliberately **not** committed:

```bash
cp .public-safety-identifiers.example .public-safety-identifiers
$EDITOR .public-safety-identifiers
```

One identifier per line; fixed-string, case-insensitive matching, so a partial
value works — an organisation name matches its domain, its Gateway name and
its StorageClass name in a single entry.

This split exists because the identifiers you most need to scan for are
precisely the ones that must not be published. Committing them so the scanner
can find them would leak exactly what the scanner is for. The example file
enumerates the *categories* to fill in — organisation and people, domains,
email addresses, public addresses, private addressing that reveals the
topology, VLAN and fabric identifiers, machine names, Kubernetes object names,
remote access, repositories and documents, provider identifiers — so the
structure is public even though the values are not.

If the file is absent the scan says so, loudly, and still exits `0` for the
generic checks. That is the honest outcome: the generic checks passed and the
identifier check did not run. Before a first publication, run it with the file
present.

### On RFC 1918 addresses

Check 4 rejects any IPv4 address outside RFC 1918 and the RFC 5737
documentation ranges. That is a floor, not a ceiling.

Private addressing is not automatically safe to publish. A specific set of
subnets, a load-balancer private address and per-node addresses together
describe a real network, and an attacker who reaches that network benefits
from knowing its shape. This repository uses a deliberately synthetic topology
(`10.10.0.0/16`, `192.168.100.0/24`, VLAN 101 and 102) that is not a
substitution of the original, and the identifier file is where the original
private ranges belong so the scan catches them if one is ever pasted in.

### On diagrams

Authored diagrams are [Mermaid sources](../docs/assets/diagrams/mermaid)
embedded in the documents as text, so an identifier in a diagram is found by
exactly the same scan that reads a Markdown paragraph. That is the main reason
the diagrams are text rather than images: a screenshot can carry a hostname
that no text scan will ever see.

Embedded base64 raster images are flagged separately for the same reason —
their content cannot be inspected this way at all.

The figures under `docs/assets/diagrams/article/` are PNGs and are therefore
outside what any of this can check. They are a recorded exception rather than
an oversight; see [SECURITY.md](../SECURITY.md).

### Relationship to Gitleaks

They overlap on purpose and are not redundant.

| | Gitleaks | `check-public-safety.sh` |
| --- | --- | --- |
| Finds | Known credential formats, across many providers | Credentials **and** this project's specific publication risks |
| Knows about | Generic secret shapes | The original environment's identifiers; the synthetic topology; nested repositories; SVG content |
| Configured in | [`.gitleaks.toml`](../.gitleaks.toml) | `.public-safety-identifiers` (local, uncommitted) |
| Runs in CI | Yes | Yes — generic checks only, since the identifier file is not available to CI |

The identifier check is inherently local. CI cannot run it, which is why it
must be run by a human before publishing and before any push that adds
documentation.

## What does not belong here

- Deployment scripts. Automation lives in
  `terraform/`, `ansible/` and
  `helmfile/`.
- Anything requiring cluster or provider credentials.
- Anything with a real hostname, address or identifier in it.

## Adding a script

- POSIX-compatible `bash`, with `set -uo pipefail`.
- A `--help` that explains itself without needing this README.
- Meaningful exit codes.
- No network access and no credentials.
- Add it to the `Makefile` if it is something anyone will run
  more than once.
