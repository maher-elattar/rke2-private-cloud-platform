# Documentation

Architecture documentation for the RKE2 Private Cloud Platform.

Every document describes an architecture that was built and operated in a
private environment, restated here with entirely synthetic identifiers. Where
a claim rests on something that was actually executed and checked, it says so;
where it rests on reasoning about the design, it says that instead.

## Start here

| If you want to… | Read |
| --- | --- |
| Understand the whole system in ten minutes | [architecture.md](architecture.md) |
| See the engineering reasoning and what broke | [case-study.md](case-study.md) |
| Understand the network and why there is no overlay | [network-design.md](network-design.md) |
| Follow a packet end to end | [traffic-flows.md](traffic-flows.md) |
| Know what happens when things fail | [failure-model.md](failure-model.md) |
| Understand how state is kept and how safe it is | [storage-design.md](storage-design.md) |
| Review trust boundaries and gaps | [security-model.md](security-model.md) |
| See why each choice was made | [adr/](adr/) |

## Contents

### Architecture

- **[architecture.md](architecture.md)** — design goals, physical topology,
  failure domains, the compact three-node model, embedded etcd, the external
  load balancer, platform layers, component responsibilities, and what the
  platform explicitly does not provide.
- **[network-design.md](network-design.md)** — network segmentation, MTU as an
  inherited constraint, the node identity split, Kubernetes CIDRs, Cilium
  native routing, why not VXLAN, kube-proxy replacement and its bootstrap
  problem, the firewall model, and verification commands.
- **[traffic-flows.md](traffic-flows.md)** — four packet paths hop by hop:
  external HTTPS, cross-node pod-to-pod, ClusterIP to backend, and operator to
  a private service. Plus a table for distinguishing failures that look alike.

### Operations

- **[failure-model.md](failure-model.md)** — ten failure scenarios, each with
  expected effect, what continues, what fails, mitigations in place, and the
  validation still owed. Every scenario is currently a prediction; that is
  stated explicitly.
- **[storage-design.md](storage-design.md)** — dedicated disks, replica
  placement, the two-replica reasoning, `Retain`, expansion, the distinction
  between persistence and backup, and current DR limitations.
- **[security-model.md](security-model.md)** — trust boundaries, public edge
  exposure, control-plane surfaces, administrative access, secrets, namespace
  boundaries, the structural hostname-ownership gap, storage risks, supply
  chain, and a consolidated limitations table.

### Decisions

- **[adr/](adr/)** — eight architecture decision records, each with the
  alternatives that were rejected and why.

### Reference

- **[diagrams/](diagrams/)** — five diagrams as D2 source plus rendered SVG.
- **[articles.md](articles.md)** — the two published articles this
  architecture was originally written up in, and how they relate to this
  repository.
- **[runbooks/](runbooks/)** — planned. Operational procedures, once there are
  procedures that have actually been executed.

## How claims are qualified

The distinction is used consistently, because a reference architecture is only
useful if you can tell design from evidence:

| Term | Means |
| --- | --- |
| **Implemented** | Deployed and running in the source environment |
| **Validated** | A specific command was run and its output checked. The full list is in [case-study.md](case-study.md#validation-performed) |
| **Predicted** | Derived from the architecture and component documentation, not observed. All of [failure-model.md](failure-model.md) is in this category |
| **Planned** | Not built. See [ROADMAP.md](../ROADMAP.md) for the phase |

Nothing in this repository is deployed by this repository yet. See the status
table in the [root README](../README.md#public-reference-implementation-status).

## Conventions

**Synthetic values throughout.** `example.com`, `host-01`–`host-03`,
`rke2-cp-01`–`rke2-cp-03`, `203.0.113.10` (RFC 5737 documentation range),
`10.10.0.0/16` and `192.168.100.0/24` (RFC 1918), VLAN 101 and 102. The
authoritative set is [`config/examples/lab.yaml`](../config/examples/lab.yaml);
these documents should agree with it, and
[`scripts/check-public-safety.sh`](../scripts/check-public-safety.sh) checks
that nothing else has crept in.

**Gaps are stated, not deferred.** Missing backups, absent monitoring, no
admission control on hostname ownership, no NetworkPolicy — these appear in the
documents where they matter rather than only in the roadmap. A design that
documents only what it does well is not describing a system anyone has to
operate.
