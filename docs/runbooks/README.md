# Runbooks

**Status: Planned — v0.3**

Operational procedures for running and recovering this platform.

## Why this directory is empty

A runbook is a procedure someone has executed and timed. Writing plausible
recovery steps that have never been run produces a document that is most
likely to be wrong at the moment it is most needed — during an incident, being
followed by someone under pressure who assumes it was tested.

The failure scenarios are analysed in
[../failure-model.md](../failure-model.md), and every one of them is currently
labelled as a prediction rather than an observation. Runbooks get written from
the observations, once [v0.3](../../ROADMAP.md) has produced them.

## What belongs here

Procedures that have been rehearsed in a lab, with the timings and the
surprises recorded.

| Runbook | Depends on |
| --- | --- |
| Recover a failed node | Rehearsed node loss and rejoin |
| Recover etcd quorum after a two-node loss | Rehearsed snapshot restore |
| Restore etcd from a snapshot | Snapshot automation existing at all |
| Restore a Longhorn volume from backup | A backup target existing at all |
| Replace a failed storage disk | Rehearsed disk failure and rebuild |
| Diagnose a pod-fabric outage | Rehearsed L2 failure |
| Rotate the RKE2 cluster token | Rehearsed rotation |
| Rotate the mesh enrolment key | Rehearsed rotation |
| Upgrade RKE2 across the three nodes | A rehearsed rolling upgrade |
| Upgrade Cilium without dropping the datapath | A rehearsed CNI upgrade |
| Add a node | v0.2 automation |
| Onboard a tenant namespace | v0.2 automation |

## What does not belong here

- Procedures nobody has run. Those are hypotheses, and they belong in
  [../failure-model.md](../failure-model.md) as predictions.
- Architecture explanation. That is [../architecture.md](../architecture.md)
  and the [ADRs](../adr/).
- Anything containing real hostnames, addresses or credentials. Runbooks are
  the documents most likely to accumulate them, because they are written
  against a real environment. Use the synthetic values from
  [`config/examples/lab.yaml`](../../config/examples/lab.yaml).

## Format

Each runbook should answer, in this order:

```text
Symptom            what an operator sees, before they know the cause
Diagnosis          commands that distinguish this from adjacent problems
Impact             what is broken right now, and what still works
Procedure          numbered steps, with expected output for each
Verification       how to know it actually worked
Rollback           what to do if the procedure makes things worse
Expected duration  measured, not estimated
```

The *Diagnosis* section matters most and is the usual omission. Several
failures in this platform present identically — a mesh timeout can be route
distribution, IP forwarding or return-path NAT; an unhealthy load balancer
backend can be an unbound port or a misconfigured probe. A runbook whose first
step assumes the cause has already skipped the hard part.
