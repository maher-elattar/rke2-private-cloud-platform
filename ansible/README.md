# Ansible

**Status: Planned — v0.2**

Host configuration and RKE2 cluster bootstrap: everything between "a VM
exists" and "a Kubernetes API answers".

## Why this is empty

This is [v0.2](../ROADMAP.md) work. The architecture, the network design and
the node identity model are documented first, in [`../docs/`](../docs/), so
that the automation implements a reviewed design rather than encoding an
undocumented one.

## What will belong here

| Area | Detail |
| --- | --- |
| Guest network configuration | Three interfaces, addresses, MTU, the static route to the load-balancer network, and a default route only on the egress interface |
| OS prerequisites | Packages, `iscsid` for Longhorn, swap disabled, `ip_forward` and bridge-netfilter sysctls, `br_netfilter` |
| Storage disk preparation | Filesystem creation, `/etc/fstab` entry by UUID with `noatime`, mount at `/var/lib/longhorn` |
| Kernel verification | Assert a version that supports eBPF kube-proxy replacement, **before** the node joins |
| RKE2 installation | Pinned version, verified installer |
| RKE2 server configuration | `node-ip`, `advertise-address`, CIDRs, `cni: none`, `disable-kube-proxy: true`, TLS SANs, disabled bundled components |
| Cluster bootstrap | First server, then joins through the load balancer's registration endpoint |
| Node labelling | Storage node selection labels |

Inputs come from [`../config/examples/lab.yaml`](../config/examples/lab.yaml).

## What does not belong here

- **Infrastructure.** Bridges, VLANs, VMs and disks are
  [`../terraform/`](../terraform/).
- **Platform components.** Cilium, Traefik, cert-manager and Longhorn are
  [`../helmfile/`](../helmfile/).
- **Kubernetes resources.** [`../kubernetes/`](../kubernetes/).
- **Secrets in plaintext.** The RKE2 token and any other credential are
  resolved from a secret store at run time. Encrypted-at-rest (SOPS with age)
  is acceptable; plaintext in a var file is not.
- **Real inventories.** Committed inventory uses the synthetic topology. A
  real environment's inventory lives outside this repository.

## Ordering the automation must respect

The original build produced several failures that were ordering problems, not
configuration problems. The automation should encode the ordering so that they
cannot recur:

1. **Network before Kubernetes.** All three interfaces addressed, routed and
   MTU-verified before RKE2 is installed. The design assumes Kubernetes
   inherits a topology that already exists.
2. **Verify the API endpoint before the CNI.** Cilium bootstraps against the
   load balancer, not the `kubernetes` Service, because Service forwarding is
   what Cilium is about to provide. `curl -k https://<endpoint>:6443/readyz`
   must return `ok` first — otherwise every later symptom looks like a CNI
   problem. See
   [ADR-0004](../docs/adr/0004-cilium-kube-proxy-replacement.md).
3. **Kernel version before join**, not after.
4. **Storage disk prepared before Longhorn**, so the mount exists when the
   data path is configured.
5. **First server, then joins.** Additional servers register through the load
   balancer's port 9345, so registration does not depend on one specific
   member being healthy.

## Verification the roles should assert

Not "did the task report `changed`" but "is the property true":

```bash
ping -M do -s 1372 <peer-pod-fabric-address>   # MTU holds end to end
kubectl get nodes -o wide                      # InternalIP on the pod fabric
kubectl -n kube-system get pods | grep -i kube-proxy   # expect: no output
ip route | grep 10.42                          # remote pod CIDRs via eth2
findmnt /var/lib/longhorn                      # storage disk mounted
```

The pattern throughout the source implementation was to read state back from
the system rather than trust the file that requested it. The automation should
keep that habit.

## Planned layout

```text
ansible/
├── README.md
├── ansible.cfg
├── inventories/
│   └── lab/                # synthetic example only
├── playbooks/
│   ├── site.yml
│   ├── host-prep.yml
│   └── rke2.yml
└── roles/
    ├── network/
    ├── os-prereqs/
    ├── storage-disk/
    ├── rke2-server/
    └── verify/
```

## Definition of done for v0.2

- A full run against a clean lab produces a three-node cluster with all nodes
  `Ready`.
- A second run reports no changes — idempotent, verified in CI.
- Every assertion in *Verification* above passes automatically.
- No plaintext secret anywhere in the tree; verified by CI.
