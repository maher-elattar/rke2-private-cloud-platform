# Runbook — bootstrap a platform

Builds a complete three-node platform from an empty environment, in the order
the dependencies require.

**Assumes:** three hypervisors reachable and installed, the private L2 fabrics
physically attached, an environment configuration prepared, and credentials
available in the shell for the provider and the secret store.

**Changes:** everything. This is the one procedure that creates the platform.

**Duration:** the cluster is serving in well under an hour; the two gates are
what the time is actually spent on.

---

## Before starting

```bash
export PLATFORM_CONFIG=config/examples/lab.yaml
make doctor
```

`doctor` validates the configuration against its schema and checks tool
versions. It reads and changes nothing, and it is worth running because the
errors it catches — an address outside its subnet, an MTU that disagrees with
itself, two nodes in one failure domain — are cheap here and expensive later.

Then look at what the run intends to do:

```bash
make plan
```

If the plan does not describe the change you expected, the correction belongs
in the configuration, not in a manual adjustment after applying.

---

## Stage 1 — underlay

```bash
terraform -chdir=terraform/environments/example init
terraform -chdir=terraform/environments/example apply
```

Creates the two tagged fabrics at MTU 1400, the load balancer with its four
TCP services, and the three virtual machines with their interfaces and disks.

Confirm the load balancer has all three nodes as backends and that its health
checks are TCP. An HTTP health check against port 80 will report a healthy
edge as dead, because the edge routes by hostname and answers a probe carrying
no meaningful `Host` header with a perfectly correct `404`.

---

## Stage 2 — hosts

```bash
ansible-playbook -i ansible/inventories/example \
  ansible/playbooks/prepare-proxmox.yml

ansible-playbook -i ansible/inventories/example \
  ansible/playbooks/prepare-nodes.yml

ansible-playbook -i ansible/inventories/example \
  ansible/playbooks/prepare-longhorn-disks.yml -e confirm_destructive=true
```

The hypervisor playbook runs one host at a time, taking a configuration backup
and re-testing connectivity before it moves on. Reconfiguring three hypervisors
in parallel can remove the path you are managing them over.

The disk playbook formats a device and therefore requires the confirmation
variable explicitly. It will refuse to touch anything outside its allowlist.

### Gate — the MTU path must hold end to end

```bash
# 1372 bytes of payload plus 28 of headers is exactly 1400.
# -M do forbids fragmentation, so this fails rather than silently splitting.
ping -M do -s 1372 <peer-pod-fabric-address>
```

Run it between all three nodes. This has to pass before any workload exists.

A single hop configured at the wrong MTU does not fail loudly. Small requests
succeed, DNS resolves, TLS handshakes complete, and `ping` with default size
works. What breaks is large-payload transfer, weeks later, presenting as an
application bug.

---

## Stage 3 — cluster

```bash
ansible-playbook -i ansible/inventories/example \
  ansible/playbooks/bootstrap-rke2.yml
```

Initialises the first server, then joins the other two through the load
balancer's supervisor endpoint so that joining never depends on one particular
node being up.

```bash
kubectl get nodes -o wide
```

Nodes are `NotReady` at this point and that is correct: there is no CNI yet.
What matters is that all three appear, and that each `INTERNAL-IP` is on the
pod fabric rather than the control fabric. If node identity landed on the wrong
interface, fix it now — Cilium will build its routing on top of it.

### Gate — the API endpoint must answer before the CNI installs

```bash
curl -k https://<load-balancer-private-address>:6443/readyz
```

Expect `ok`.

This is the single most valuable check in the whole procedure. Cilium cannot
bootstrap through the `kubernetes` Service, because Service forwarding is what
Cilium is about to provide, so it is pointed at this endpoint instead. If the
endpoint is unreachable and Cilium is installed anyway, every subsequent
symptom looks like a CNI fault and the investigation starts in the wrong layer.

---

## Stage 4 — networking

```bash
helmfile -e example -f helmfile/helmfile.yaml.gotmpl \
  -l name=gateway-api-crds apply

helmfile -e example -f helmfile/helmfile.yaml.gotmpl \
  -l name=cilium apply

kubectl -n kube-system rollout status ds/cilium --timeout=10m
```

Then confirm the datapath is the one that was designed, rather than merely
working:

```bash
kubectl get nodes -o wide                     # all three Ready
kubectl -n kube-system get pods | grep -i kube-proxy   # expect no output
ip route | grep 10.42                          # remote pod CIDRs via the pod fabric
tcpdump -ni eth2 net 10.42.0.0/16              # real pod IPs, no outer header
```

The `tcpdump` is the decisive one. Real pod source and destination addresses on
the wire mean traffic is being routed natively. An outer encapsulation header
would mean an overlay is in use and the MTU budget and the security model are
both different from what is documented.

---

## Stage 5 — platform

```bash
helmfile -e example -f helmfile/helmfile.yaml.gotmpl apply

kubectl apply -k kubernetes/platform/gateway-api
kubectl apply -k kubernetes/platform/cert-issuers
kubectl apply -k kubernetes/platform/storage
```

Brings up the edge, certificate automation and storage, then the routing
contract, the ACME issuers and the default storage class.

```bash
ss -lntp | egrep ':80|:443'          # on a node: the host port is really bound
kubectl get gatewayclass
kubectl get clusterissuer
kubectl get storageclass -o wide
```

A `Running` edge pod does not prove a port is bound. `ss` does.

---

## Stage 6 — access

```bash
kubectl apply -k kubernetes/access/netbird
kubectl apply -k kubernetes/platform/tenant-rbac
```

The mesh router advertises the pod and Service CIDRs to the private overlay.
Complete the corresponding route and policy in the mesh control plane, then
confirm an internal service answers from an enrolled device.

---

## Stage 7 — verify

```bash
make verify
make evidence
```

Static checks first, then behavioural assertions against the live cluster, then
a sanitized record of what was asserted and what the result was.

---

## Stopping partway

Each stage is safe to stop after. The platform is not serving until stage 5,
so an interruption before that leaves an incomplete build rather than a broken
service.

The one exception is stage 2's disk step: a formatted disk is formatted. If it
is interrupted between formatting and mounting, re-run the playbook rather than
mounting by hand, so the filesystem UUID ends up in `/etc/fstab` the same way
it would have.

---

## Status

The stage sequence, ordering and both gates are exactly those used to build
the original platform, and the verification commands are the ones that were
run there.

The automation entry points above are the interface this repository defines for
that sequence. The declarative sources behind them are described in
[`terraform/`](../../terraform), [`ansible/`](../../ansible),
[`helmfile/`](../../helmfile) and [`kubernetes/`](../../kubernetes).
