# ☸️ Concrete on Kubernetes

Deployment guide and topology trade-offs for Concrete v2.0.0. The official
chart lives at `charts/concrete/` (Helm 3, `helm lint --strict` clean).

```bash
helm install my-mesh charts/concrete --set mode=mesh --set replicaCount=3
```

---

## 1. Topology Decision Guide

| | **Headless Mesh** (default) | **DaemonSet** | **Sidecar** |
|---|---|---|---|
| `mode` | `mesh` | `daemonset` | `sidecar-snippet` |
| Workload | Deployment/StatefulSet | DaemonSet | Pod template |
| State scope | Cluster-wide (all replicas converge) | Node-local | Pod-local |
| Peer discovery | CoreDNS Headless Service (native `dns_mesh_parse`) | — | — |
| Local app write path | SHM block + `PORT+1` wake | SHM read for tenant Pods (read-only mount); write via wire UDP or a RW mount | SHM block + `PORT+1` wake (same Pod IPC namespace) |
| Wire ingress | UDP `:CONCRETE_PORT` to any replica, auto fanned out | UDP to the node-local engine | optional UDP inside the Pod |
| Best for | DSM cluster, multi-tenant shared state | Edge/IoT nodes, per-node caches | Co-located "data plane next to app" |
| Footprint | 3 × (8Mi req / 16Mi lim) | 1 per worker | +8–16Mi per app Pod |

### Latency characteristics

- **Sidecar:** sub-3µs engine processing + `mmap` read from the same Pod —
  the fastest consumer path (no network at all). Local producers add one
  loopback wake-up datagram to `PORT+1`.
- **DaemonSet:** sub-3µs + one loopback wake-up per local write; consumers
  on the same node read SHM directly.
- **Mesh:** sub-3µs local commit; replicas converge within one UDP
  round-trip per hop (non-blocking fan-out, `MSG_DONTWAIT` — a slow peer
  never stalls the writer).

---

## 2. Mode `mesh` — Distributed Shared Memory Cluster (default)

The chart creates a **Headless Service** (`clusterIP: None`,
`publishNotReadyAddresses: false`) named `<release>-mesh` and injects the
**FQDN** into the engine (it sends absolute DNS queries, so CoreDNS needs
the full cluster-zone name):

```
CONCRETE_MESH_HOST=<release>-mesh.<namespace>.svc.cluster.local
CONCRETE_DNS_INTERVAL=5
```

Each Pod resolves the Headless name through CoreDNS on a 5s `timerfd`
tick (first query fires 1 ms after boot), receives every Ready Pod IP as
an `A` record, filters out its own IP and loopback via a zero-packet
connect-probe, and fans every primary frame (`ttl 1 → 0`) to all peers.

```yaml
# charts/concrete/values.yaml — mesh defaults
mode: mesh
replicaCount: 3
workloadKind: Deployment      # or StatefulSet (adds serviceName)
ingest:
  service:
    enabled: true             # optional ClusterIP front door (UDP)
```

**Scaling:** scale `replicaCount`; new Pods appear in CoreDNS within one
refresh interval and the whole cluster heals without restarts. Rolling
updates converge as soon as new primary traffic flows: surviving replicas
relay committed frames and the HLC clamps to `current + 1` on rewrite. There
is no anti-entropy re-broadcast of idle blocks, and `/dev/shm` is an
`emptyDir` scoped to the Pod, so a restarted Pod starts empty and learns
state only from subsequent mutations.

### Convergence check (debug sidecar)

```bash
helm install demo charts/concrete --set debugSidecar.enabled=true --set logLevel=2

kubectl get pods -l app.kubernetes.io/instance=demo -o name
kubectl logs <pod> -c concrete | grep 'MESH peers'   # expects 2 peers with 3 replicas
for p in $(kubectl get pods -l app.kubernetes.io/instance=demo -o name); do
  kubectl exec "$p" -c shm-debug -- sha256sum /dev/shm/concrete.data
done
```

All Pods must report the identical SHA-256 — the chart ships
`tests/k8s/test_helm_mesh.sh` automating exactly this.

---

## 3. Mode `daemonset` — Node-Local Shared Plane

One engine per worker, mounting the host's tmpfs-backed
`/dev/shm/concrete` (`hostPath: DirectoryOrCreate`). Tenant Pods on the
same node map the file read-only (`block_id * 64` slots) with **zero
network hops and zero CoreDNS work** (standalone mode: no
`CONCRETE_MESH_HOST`, no DNS sockets, 2 descriptors registered in epoll:
ingestion + wake-up). Read-only tenants are consumers; a producer tenant
needs a read-write hostPath mount, must use Blocks `1..63` and wake the
engine on `PORT+1`.

> `hostPath` ignores `fsGroup` and the engine runs as UID `65532`: pre-create
> the directory on every node writable by that UID
> (`install -d -m 0777 /dev/shm/concrete`).
>
> No ClusterIP ingest Service is rendered in this mode: every engine is
> standalone (no `CONCRETE_MESH_HOST`), so load-balancing external producers
> across Pods would split node-local state. Target one node explicitly (Pod
> IP, `hostNetwork`/NodePort, or a per-node Service) and read that node's SHM.

```yaml
mode: daemonset
daemonset:
  hostShmPath: /dev/shm/concrete
```

> Prefer distinct path prefixes per release if you run multiple
> DaemonSets on one node (`/dev/shm/concrete-teamA`).

---

## 4. Mode `sidecar-snippet` — Helper Template

Renders a complete Pod manifest pairing `blockmaker/concrete` with an
application container over `emptyDir: {medium: Memory, sizeLimit: 64Mi}`
mounted at `/dev/shm`:

```yaml
mode: sidecar-snippet
sidecar:
  appImage: registry.example.com/myapp:1.0   # replace with your app
```

Copy the rendered Pod spec into your own manifests. The application
container mounts `/dev/shm` **read-only** and consumes state with the
reference readers (`examples/consumers/{go,rust,python}`):

```go
file, _ := os.OpenFile("/dev/shm/concrete.data", os.O_RDONLY, 0)
data, _ := syscall.Mmap(int(file.Fd()), 0, 4096, syscall.PROT_READ, syscall.MAP_SHARED)
slot := data[7*64 : 7*64+64] // Block 7
```

> For local production, mount `/dev/shm` read-write instead, write Blocks
> `1..63`, set the dirty bit at offset `8`, then wake `127.0.0.1:PORT+1`
> (see the producer snippet in the README). Block 0 is engine metadata.

---

## 5. Security Hardening ("The Void")

Because the image is `FROM scratch` (no shell, no package manager, no
dynamic loader), the chart enforces a minimal, auditable context:

```yaml
securityContext:
  runAsNonRoot: true
  runAsUser: 65532
  runAsGroup: 65532
  allowPrivilegeEscalation: false
  readOnlyRootFilesystem: true
  capabilities:
    drop: ["ALL"]            # + NET_BIND_SERVICE automatically if port < 1024
```

- **No probes via exec:** the scratch image has no binaries, so the chart
  ships no livenessProbe/readinessProbe. Process health = Pod restart
  policy; ingestion health can be monitored via UDP black-hole probes.
- **/dev/shm sizing:** `emptyDir(medium: Memory)` caps engine RAM use
  (default 64Mi ≫ the 4 KB slab); adjust with `shm.sizeLimit`.
- **Resources:** `requests: {cpu: 50m, memory: 8Mi}`, `limits: {cpu: 500m,
  memory: 16Mi}` — measured RSS under a 50k storm stays < 1 MiB.

---

## 6. Environment Variables (all chart-managed)

| Variable | Chart source | Default |
|---|---|---|
| `CONCRETE_PORT` | `.Values.port` | `8080` |
| `CONCRETE_LOG` | `.Values.logLevel` | `1` |
| `CONCRETE_MAX_SEQ_JUMP` | `.Values.maxSeqJump` | `60000000000` |
| `CONCRETE_MESH_HOST` | `<release>-mesh.<namespace>.svc.cluster.local` or `.Values.mesh.host` (mesh mode) | — |
| `CONCRETE_DNS_INTERVAL` | `.Values.mesh.interval` | `5` |

> **Important:** `CONCRETE_MAX_SEQ_JUMP` (nanoseconds) is the forward-jump
> poison horizon for **explicit non-zero** sequences: a frame more than the
> horizon ahead of a block's current stamp is dropped. Auto-stamped
> (`seq=0, ttl=1`) frames bypass it. Nodes with very different
> `CLOCK_MONOTONIC` epochs (different boot times) can exceed it when
> exchanging explicit stamps; the chaos suite raises it to 10 min only for
> partition-recovery scenarios.
>
> `CONCRETE_PORT` also derives the loopback wake-up port `PORT+1`. The chart
> declares both container ports: `ingest` = `0.0.0.0:CONCRETE_PORT`
> (`TAG_REMOTE`, Wire v2 mesh) and `trigger` = `127.0.0.1:CONCRETE_PORT+1`
> (`TAG_LOCAL`, dirty-bitmap wake-up). Co-located services such as La Roca
> PubSub must avoid that pair; set `.Values.port` to a free base such as
> `9090` (binds `9090`/`9091`).
>
> `CONCRETE_SHM` is intentionally not set by the chart: the engine keeps its
> default `/dev/shm/concrete.data`, and the chart controls the mount instead
> (`shm.sizeLimit` for mesh/sidecar `emptyDir`, `daemonset.hostShmPath` for
> the hostPath topology).

---

## 7. Local Validation

```bash
# strict lint + all-topology template render (no cluster needed);
# Phase 2 adds full E2E against microk8s/kind/k3s when a cluster is reachable
./tests/k8s/test_helm_mesh.sh
```
