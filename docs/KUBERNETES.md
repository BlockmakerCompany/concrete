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
| Write path | UDP to any replica, auto fanned out | UDP to the node-local engine | localhost UDP |
| Best for | DSM cluster, multi-tenant shared state | Edge/IoT nodes, per-node caches | Co-located "data plane next to app" |
| Footprint | 3 × (8Mi req / 16Mi lim) | 1 per worker | +8–16Mi per app Pod |

### Latency characteristics

- **Sidecar:** sub-3µs engine processing + `mmap` read from the same Pod —
  the fastest consumer path (no network at all).
- **DaemonSet:** sub-3µs + loopback UDP per write; consumers on the same
  node read SHM directly.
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
updates converge because surviving replicas re-broadcast fresher state
(auto-stamp clamps to `current + 1` on re-write).

### Convergence check (debug sidecar)

```bash
helm install demo charts/concrete --set debugSidecar.enabled=true --set logLevel=2

kubectl get pods -l app.kubernetes.io/instance=demo -o name
kubectl logs <pod> -c concrete | grep 'MESH peers'   # → 2 with 3 replicas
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
`CONCRETE_MESH_HOST`, no DNS sockets, 2 epoll descriptors).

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
| `CONCRETE_MESH_HOST` | `<release>-mesh` (mesh mode) | — |
| `CONCRETE_DNS_INTERVAL` | `.Values.mesh.interval` | `5` |

> **Important:** `CONCRETE_MAX_SEQ_JUMP` (nanoseconds) also bounds how far
> a replica's `CLOCK_MONOTONIC` may lag a peer's stamp. Keep the default
> unless nodes boot in lockstep; the chaos suite raises it to 10 min only
> for partition-recovery scenarios.

---

## 7. Local Validation

```bash
# strict lint + all-topology template render (no cluster needed)
./tests/k8s/test_helm_mesh.sh

# full E2E against microk8s/kind/k3s (imports the image, 3-Pod convergence)
./tests/k8s/test_helm_mesh.sh   # Phase 2 runs when a cluster is reachable
```
