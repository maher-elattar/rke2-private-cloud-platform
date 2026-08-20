# Tests

The guiding rule for everything here is that a test should assert the property
that matters, not a proxy for it.

| Weak assertion | What it actually proves | Strong assertion |
| --- | --- | --- |
| The edge pod is `Running` | The scheduler was satisfied | The host has something bound on `:80` and `:443` |
| A claim is `Bound` | Provisioning worked | Data written, pod deleted, same bytes read from its replacement |
| A Helm release is `deployed` | The chart applied | The setting read back from the cluster matches what was asked for |
| A node is `Ready` | The kubelet is talking | Its `InternalIP` is on the pod fabric |

## Layout

```text
static/    offline: schema validation, rendering, policy, no cluster needed
smoke/     a live cluster: conditions, DNS, service routing, TLS, persistence
failure/   deliberate harm: node drain, replica loss, fabric interruption
```

## What each level can and cannot prove

**`static/`** runs anywhere, including in pull-request CI with no credentials.
It validates the environment configuration against its schema, renders every
release and manifest, and rejects unpinned images, public registry references
and inline secret data. It cannot prove anything about behaviour.

**`smoke/`** needs a real three-node cluster. It asserts etcd quorum, the
absence of kube-proxy, remote pod CIDRs routed over the intended interface, a
1400-byte path without fragmentation, cross-node service traffic, an issued
certificate, and data surviving pod replacement.

**`failure/`** is the level most platforms skip. Losing a node, losing a
storage replica and interrupting the pod fabric each produce a distinct and
partly counter-intuitive failure signature, and the only way to know the
documented failure model is accurate is to cause the failures.

## A limitation worth stating plainly

A single-machine Kubernetes environment such as kind or k3d cannot substitute
for `smoke/` or `failure/`. It cannot reproduce three independent failure
domains, a shared Layer 2 pod fabric, a 1400-byte underlay MTU, real host port
binding on separate machines, or replica placement across physical nodes.

Those are exactly the properties this architecture rests on. A green run on a
single-node cluster would therefore be evidence of very little, and treating it
as more than that is how a platform acquires confidence it has not earned.

## Current state

The levels, their boundaries and the assertions above are specified; the test
sources are not yet committed. The manual verification actually performed on
the original platform is recorded in the verification section of the
[project README](../README.md).
