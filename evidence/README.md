# Evidence

Captured output from verification runs, so that a claim made in the
documentation can be traced to something a machine produced rather than to
something a person wrote.

## What belongs here

```text
sanitized-example/    a complete worked run, safe to publish
```

A stored run records the component versions exercised, the assertions that
ran, their results including failures, and the redacted command output behind
each one.

Failures are kept. A verification suite that has only ever recorded passes is
either very young or not being read, and either way the record is worth less
than one that shows what broke and when.

## What does not belong here

Raw output from a live environment. It contains node addresses, hostnames,
certificate details, tokens in command lines, and occasionally the contents of
a Secret. Sanitisation is a deliberate step, not something to be trusted to
whoever remembers to check before committing.

Rules that follow from that:

- Only files under `sanitized-example/` are tracked.
- Anything captured from a real environment is written outside the repository
  and reviewed before any part of it is copied in.
- [`scripts/check-public-safety.sh`](../scripts/check-public-safety.sh) scans
  whatever ends up here, and it is the last line of defence rather than the
  first.

## The distinction this directory is for

Documentation states what the platform does. Evidence states what was observed
when someone checked. Keeping them in separate places makes it obvious which
kind of claim is being made, and makes it possible to notice when a documented
property has never actually been verified.

## Current state

No captured runs are committed yet. Manual verification performed on the
original platform is written up in the verification section of the
[project README](../README.md), which is honest about being a record of
commands run by hand rather than a reproducible suite.
