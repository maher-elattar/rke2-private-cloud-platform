# Runbook — troubleshooting

Every entry here is a failure where the symptom pointed at the wrong layer.
That is the only reason they are worth writing down: the ones that present
honestly do not need a runbook.

**Assumes:** cluster access, and shell access to at least one node.

**Changes:** nothing, unless a fix is applied. The diagnosis steps are reads.

---

## Where to start

| Symptom | Look here first |
| --- | --- |
| Load balancer reports a backend unhealthy, the edge looks fine | The health check type |
| Edge pod `Running`, nothing listening on the host port | The capability chain |
| `Gateway` never becomes ready | Certificate ordering, not configuration |
| Storage components stay `Pending` | Tolerations, per sub-component |
| CNI cannot reach the API | The endpoint it was told to bootstrap against |
| Large transfers fail, small requests succeed | MTU at some single hop |
| Private route exists, destination times out | Three possible causes, see below |

---

## The load balancer says port 80 is unhealthy

The edge is healthy and serving. The health check is the problem.

The edge routes by hostname. An HTTP probe for `/` carrying whatever `Host`
header the load balancer chose can correctly return `404` from a completely
healthy proxy, and the load balancer reads that as a dead backend.

**Fix:** use a TCP health check. The question a health check should answer here
is whether something is accepting connections on that port, and TCP answers
exactly that. An HTTP check would be asserting something about routing, which
is not what backend health means.

---

## The edge pod is Running but nothing is bound on :80

Ports below 1024 need `CAP_NET_BIND_SERVICE`, and the capability has to be on
the binary itself, not merely granted to the container. The image filesystem is
read-only, so the chain is:

1. An init container copies the binary to a writable volume.
2. A second init container applies `setcap` to the copy.
3. The main container runs the copy, unprivileged.
4. `allowPrivilegeEscalation: true` is set — not to gain privilege, but because
   `no_new_privs` would otherwise stop the file capability taking effect at
   `exec`.
5. The volume is mounted over the original binary's path.

Break any one link and the pod starts, reports healthy, and binds nothing.

```bash
kubectl -n <edge-namespace> logs <pod> -c setcap
kubectl -n <edge-namespace> get pod <pod> \
  -o jsonpath='{.spec.containers[0].securityContext}'
ss -lntp | egrep ':80|:443'
```

**Fix:** confirm all five links. The `ss` output on the node is the only real
confirmation; pod status is not.

---

## A Gateway never becomes ready

Almost always the missing TLS Secret, which is an ordering problem rather than
a misconfiguration:

- The HTTPS listener cannot initialise without the TLS Secret.
- The Secret does not exist until ACME validation succeeds.
- Validation needs a route attached to a Gateway that has not initialised.

**Fix:** break the circle with a placeholder certificate so the listener comes
up first:

```yaml
metadata:
  annotations:
    cert-manager.io/issue-temporary-certificate: "true"
```

The listener initialises, the solver route attaches, validation completes, and
the real certificate replaces the placeholder.

```bash
kubectl -n <ns> describe gateway platform-gateway
kubectl -n <ns> get certificate,certificaterequest,order,challenge
```

If a challenge exists but never completes, serve the token yourself and see
what the public path actually returns:

```bash
curl -i --resolve app.example.com:80:<lb-address> \
  "http://app.example.com/.well-known/acme-challenge/<token>"
```

Use the staging issuer while doing this. Production ACME rate limits turn one
problem into two.

---

## Storage components stay Pending

Every node carries the control-plane taint, because every node is a
control-plane node. A chart that deploys several workloads needs a toleration
on *each* of them, and it is normal for one sub-component to be missed.

```bash
kubectl -n longhorn-system get pods
kubectl -n longhorn-system describe pod <pending-pod> | grep -A5 -i 'events\|toleration'
kubectl describe node <node> | grep -i taint -A3
```

**Fix:** add the toleration for the specific sub-component that is missing it,
not globally.

---

## The CNI cannot reach the API

```bash
curl -k https://<lb-private-address>:6443/readyz
curl -k https://<lb-public-address>:6443/readyz
```

The CNI bootstraps against an endpoint that exists independently of Kubernetes
networking, because Service forwarding is what it is about to provide. If that
endpoint is wrong or unreachable, the CNI never starts and every other symptom
follows from it.

```bash
ip route | grep <lb-network>      # is there a route to the LB network at all
ping -c3 <control-fabric-gateway>
```

**Fix:** correct the route or the endpoint, then roll the CNI. This check
belongs *before* installation — it is a gate in
[bootstrap.md](bootstrap.md) for exactly this reason.

---

## Large transfers fail while small requests succeed

One hop is at the wrong MTU. The value has to hold at four places: the fabric
sub-interface, the hypervisor bridge, the guest interface, and the CNI.

```bash
ping -M do -s 1372 <peer-pod-fabric-address>   # 1400-byte path, no fragmenting
ip -br link                                     # MTU on each interface
kubectl -n kube-system exec ds/cilium -- cilium status | grep -i mtu
```

**Fix:** make the four agree. The requirement is consistency, not the specific
number.

---

## A private route exists but the destination times out

Three different causes, indistinguishable from the client. Attach a debug
container to the router pod's own network namespace and the question becomes
answerable:

```bash
NBPOD=$(kubectl -n netbird get pod -l app=netbird-router \
  -o jsonpath='{.items[0].metadata.name}')

kubectl -n netbird debug -it pod/$NBPOD \
  --image=nicolaka/netshoot --target=netbird -- bash
```

Inside:

```bash
cat /proc/sys/net/ipv4/ip_forward
tcpdump -ni any 'host <target-service-address>'
```

| Observation | Cause |
| --- | --- |
| No packets arrive | Mesh policy or route distribution — the client never sent them here |
| Packets arrive, none leave | Forwarding disabled, or the pod lacks `NET_ADMIN` |
| Packets leave, no reply | Masquerade missing, so the backend has no return route |

That last one is the subtle case: without masquerading, a backend pod receives
a packet from a mesh address and has nothing in the cluster routing table that
knows how to reply.

This technique is the generalisable part. Converting "the private network is
broken" into three distinguishable answers is worth more than any individual
fix here.

---

## Status

Every entry above is a failure encountered and resolved while building the
original platform. The commands are the ones used to diagnose them.
