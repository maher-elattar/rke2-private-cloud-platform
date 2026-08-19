## What this changes

<!-- One or two sentences. What is different after this merges? -->

## Why

<!-- The reasoning, not the restatement. If this corrects something, say what
     was wrong. If it disagrees with a decision, say which constraint the ADR
     misjudged. -->

## Type

- [ ] Documentation correction — something here was wrong
- [ ] New or revised architecture documentation
- [ ] New or superseding ADR
- [ ] Diagram change
- [ ] Tooling or CI
- [ ] Implementation (v0.2+)

## Publication safety

- [ ] No real organisation, customer or personal names
- [ ] No real domains, hostnames or public addresses
- [ ] No VLAN IDs, account identifiers or private ranges from a real network
- [ ] No credentials, tokens, keys or certificate material — including in
      example values and comments
- [ ] Any new values use the synthetic topology from
      [`config/examples/lab.yaml`](../config/examples/lab.yaml)
- [ ] `make check-safety` passes

## Accuracy

- [ ] Every claim about the source implementation is supported by what was
      actually built there
- [ ] Nothing is described as **validated** unless a command was run and its
      output checked
- [ ] Nothing is described as existing in this repository unless it does
- [ ] The [status table](../README.md#public-reference-implementation-status)
      still reflects reality after this change

## Checks

- [ ] `make check` passes
- [ ] `make diagrams` run and both the `.d2` and the regenerated `.svg`
      committed (if a diagram changed)
- [ ] Internal links resolve

## Notes for the reviewer

<!-- Anything you were unsure about, or a decision you would like challenged. -->
