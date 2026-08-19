# Evidence

**Status: Planned — v0.3**

Recorded output from real deployments and real failure tests: the artefacts
that turn a claim into a demonstrated result.

## Why this is empty

This is [v0.3](../ROADMAP.md) work, and it is empty for a reason worth
stating plainly.

Everything in this repository today is either **implemented in the source
environment** or **planned**. The public reconstruction has not deployed
anything yet, so there is nothing here that could honestly be called evidence.

Filling this directory with output copied from the source environment would be
worse than leaving it empty: that output contains real hostnames and
addresses, it was produced by a system this repository has not built, and
presenting it as this project's evidence would misrepresent what has been
demonstrated. The distinction between *this architecture was built* and *this
repository builds it* is the one the whole publication status table exists to
maintain.

## What will belong here

Output from `tests/`, collected automatically, against a disposable lab.

| Artefact | Produced by | Demonstrates |
| --- | --- | --- |
| Deployment transcript | A full v0.2 run from bare hypervisors | That the automation actually works end to end |
| Idempotence report | A second run with no changes | That re-running is safe |
| Acceptance results | `tests/acceptance/` | That the deployed platform has the documented properties |
| Datapath captures | `tcpdump` on the pod fabric | Real pod IPs, no encapsulation |
| Routing tables | `ip route` from each node | Native routing in effect |
| `cilium status` output | Each node | Healthy eBPF datapath, kube-proxy absent |
| Failure test records | `tests/failure/` | Observed behaviour and **measured** recovery times |
| Backup restore records | A rehearsed restore | That recovery works and how long it takes |
| Compatibility matrix | Runs across component versions | Which combinations are known good |

## Rules for anything committed here

1. **Generated, never hand-written.** Evidence is captured output. A summary
   someone typed from memory is a claim, and claims belong in the
   documentation where they can be qualified.
2. **Sanitized before commit.** Real output contains addresses, hostnames and
   sometimes tokens. It passes
   [`../scripts/check-public-safety.sh`](../scripts/check-public-safety.sh)
   and Gitleaks before it lands.
3. **Dated and versioned.** Evidence describes one commit against one set of
   component versions. Undated evidence is not evidence.
4. **Failures included.** A test run that found a problem is more useful than
   one that did not. Removing inconvenient results makes the whole directory
   worthless.
5. **Reproducible.** Each artefact names the command and the lab topology that
   produced it, so someone else can obtain their own.

## What does not belong here

- Output copied from the source environment. See above.
- Screenshots. They leak whatever else was on the screen, do not diff, and
  cannot be regenerated.
- Marketing summaries. This directory is raw output, not a report.
- Anything with real identifiers, addresses or credentials.
- Benchmark numbers presented without the method that produced them.

## Planned layout

```text
evidence/
├── README.md
├── deployments/         # full run transcripts, dated
├── acceptance/          # test suite results per run
├── failure/             # failure test records with measured timings
└── compatibility/       # matrix of validated component versions
```

## Definition of done for v1.0

An evidence bundle for one tagged release containing: a clean end-to-end
deployment from bare hypervisors, a passing acceptance suite, executed failure
tests with measured recovery times, a rehearsed backup and restore, and a
documented compatibility matrix.

At that point the [README status table](../README.md#public-reference-implementation-status)
can move rows from *Automation planned* to *Reproduced and validated* — and
each of those cells will link to the artefact that justifies it.
