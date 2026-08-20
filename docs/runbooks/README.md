# Runbooks

Procedures for the things that happen after a platform is running: building
another one, upgrading it, recovering it, and diagnosing it at an hour when
nobody wants to be reasoning from first principles.

| Runbook | Use it when |
| --- | --- |
| [bootstrap.md](bootstrap.md) | Building a new environment from nothing, or rebuilding one |
| [upgrade.md](upgrade.md) | Moving RKE2 or a platform component to a new version |
| [node-failure.md](node-failure.md) | A machine or a node has been lost |
| [etcd-restore.md](etcd-restore.md) | Cluster state is lost or corrupt and must be restored from a snapshot |
| [longhorn-restore.md](longhorn-restore.md) | Volume data must be recovered |
| [troubleshooting.md](troubleshooting.md) | Something is wrong and the symptom points at the wrong layer |

## How these are written

Each runbook states what it assumes, what it changes, how to tell it worked,
and how to stop partway without leaving the platform in a worse state than
when you started.

Where a procedure has been exercised on a real cluster, it says so. Where it
has not, it says that too, and names what remains unproven. A recovery
procedure nobody has run is a plan, not a capability, and the difference is
worth knowing before the day you need it.

## The point of the distinction

Two replicas across two failure domains protects against hardware failure and
nothing else. It does not protect against corruption, accidental mass
deletion, ransomware, or loss of the site. A corrupt write is replicated
faithfully to both copies.

That is why [etcd-restore.md](etcd-restore.md) and
[longhorn-restore.md](longhorn-restore.md) exist separately from
[node-failure.md](node-failure.md). Losing a machine is the failure the
architecture was designed for. The other two are the ones it was not, and they
need a procedure rather than a property.
