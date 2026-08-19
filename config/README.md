# Platform configuration

**Status: contract defined, not yet consumed by automation.**

This directory holds the declarative description of a platform instance: how
many failure domains exist, what the three networks are, which addresses each
node takes, and how the platform components are configured.

It is the single place where an operator states *what their environment is*.
Everything else — hypervisor networks, VM definitions, RKE2 server config,
Helm values — is intended to be derived from it rather than restated.

## Files

| File | Purpose |
| --- | --- |
| [`examples/lab.yaml`](examples/lab.yaml) | A complete, fully commented three-node example using entirely synthetic values. |

## What this is in v0.1

Documentation. Nothing reads `lab.yaml` yet.

It exists now, before the automation, for two reasons:

1. The architecture documents in [`docs/`](../docs) describe decisions
   (three failure domains, three network roles, MTU consistency, node
   identity split, two storage replicas). Those decisions have concrete
   inputs. Writing the inputs down as data keeps the prose and the eventual
   code from drifting apart.
2. Designing the schema before writing the Terraform makes the schema a
   deliberate interface rather than a by-product of whichever tool happened
   to be written first.

## What this becomes

| Phase | Consumer | What it reads |
| --- | --- | --- |
| v0.2 | `terraform/` | `failureDomains`, `networks`, `nodes`, `loadBalancer` |
| v0.2 | `ansible/` | `networks`, `nodes`, `kubernetes` |
| v0.2 | `helmfile/` | `platform.*`, `kubernetes.podCIDR`, `kubernetes.serviceCIDR` |
| v0.3 | `tests/` | the whole document, as the expected state to assert against |

See [ROADMAP.md](../ROADMAP.md).

## Rules for values in this directory

- **Synthetic only.** Every address, VLAN ID, hostname and domain committed
  here must come from a documentation or private range and must not describe
  a real environment. Ranges in use: `203.0.113.0/24` (RFC 5737),
  `10.10.0.0/16` and `192.168.100.0/24` (RFC 1918), `example.com` (RFC 2606).
- **No secrets, ever.** Tokens, enrolment keys, ACME account addresses and
  kubeconfigs are referenced by name under the `secrets:` key and resolved at
  deploy time from a secret store. See [SECURITY.md](../SECURITY.md).
- **Real environments live outside this repository.** A private
  `config/<environment>.yaml` is the intended pattern, and `.gitignore`
  already excludes everything in `config/` except `README.md` and
  `examples/`.

## Conventions worth keeping

Two habits in the example are deliberate and worth carrying into a real
configuration:

- **Consistent final octet across subnets.** `rke2-cp-01` is `.11` on all
  three networks. Reading a routing table gets easier when the node number is
  visible regardless of which fabric you are looking at.
- **One MTU value, stated once.** The fabric MTU is a property of the
  network, not a tuning knob for the CNI. It has to be applied identically to
  the hypervisor VLAN interface, the bridge, the guest interface and Cilium.
  A single source for it makes that checkable.
