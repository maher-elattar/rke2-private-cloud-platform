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
- [ ] Where a procedure has not been exercised on a real cluster, its runbook
      says so
- [ ] Each layer's README still reflects its actual state after this change

## Checks

- [ ] `make check` passes
- [ ] `make diagrams` run and the `.mmd` source committed (if a diagram
      changed), with no hand-edited `mermaid` blocks
- [ ] `make diagrams-render` inspected, and the diagram is legible in both
      GitHub themes
- [ ] Internal links resolve

## Notes for the reviewer

<!-- Anything you were unsure about, or a decision you would like challenged. -->
