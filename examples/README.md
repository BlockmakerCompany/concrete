# 📦 Concrete Examples

Turnkey, runnable examples for **Concrete v2.0.0** (Distributed Shared Memory
over UDP). Every stack pulls the official `FROM scratch` image
(`blockmaker/concrete:v2.0.0`) from Docker Hub when available; locally it is
built automatically so you do **not** need `nasm` or `ld` installed.

```
examples/
├── docker-standalone/   1 engine + 1 read-only Python consumer (sidecar IPC)
├── docker-mesh/         3-node DSM cluster with autonomous DNS discovery
├── consumers/           zero-copy readers: Go, Rust, Python
└── send_frame.py        minimal Wire Protocol v2 UDP producer
```

## 1. Single-Node Sidecar

```bash
cd examples/docker-standalone
docker compose up -d

# from anywhere on the host:
python3 ../send_frame.py 127.0.0.1 8080 7 "HELLO_CONCRETE"

docker compose logs -f consumer
# reader: mapped /dev/shm/concrete.data (4096 bytes, PROT_READ)
# BLOCK 7 = HELLO_CONCRETE
```

The consumer container shares the engine's IPC namespace
(`ipc: "service:concrete"`) and maps `/dev/shm/concrete.data` with
`O_RDONLY` + `mmap(PROT_READ, MAP_SHARED)` — zero network hops, zero locks,
hardware-enforced read-only isolation from the Assembly data plane.

## 2. 3-Node Autonomous DNS Mesh

```bash
cd examples/docker-mesh
docker compose up -d

# write to ONE node only:
python3 ../send_frame.py 127.0.0.1 18080 7 "MESH_EXAMPLE"

docker compose logs -f consumer-1 consumer-2 consumer-3
# all three print: BLOCK 7 = MESH_EXAMPLE
```

No manual IP configuration: each engine resolves the `concrete-mesh`
network alias through Docker's embedded DNS (the same mechanism as a
Kubernetes Headless Service behind CoreDNS), filters its own IP and
loopback, then fans the stamped frame out to every peer with
`ttl 1 -> 0` (single-hop loop guard, non-blocking `MSG_DONTWAIT`).

## 3. Polyglot Zero-Copy Consumers

All three reference readers do exactly this contract:

1. `open("/dev/shm/concrete.data", O_RDONLY)`
2. `mmap(4096, PROT_READ, MAP_SHARED)`
3. read aligned 64-byte slots at `offset = block_id * 64`

| Language | File | Run |
|---|---|---|
| Python | `consumers/python/reader.py` | `python3 consumers/python/reader.py` |
| Go (stdlib only) | `consumers/go/reader.go` | `go run consumers/go/reader.go` |
| Rust (no deps) | `consumers/rust/src/main.rs` | `cargo run --manifest-path consumers/rust/Cargo.toml -- --once` |

```bash
# feed them something to watch (requires a running engine):
python3 examples/send_frame.py 127.0.0.1 8080 12 "POLYGLOT"
```

## 4. Wire Protocol v2 producer one-liner

```python
python3 -c "
import sys; sys.path.insert(0, 'examples')
from send_frame import build_frame
import socket
socket.socket(socket.AF_INET, socket.SOCK_DGRAM).sendto(
    build_frame(7, b'HELLO_CONCRETE'), ('127.0.0.1', 8080))
"
```

## Validation

```bash
./tests/e2e/test_examples_smoke.sh
```

Boots both stacks, fires primary frames, and asserts consumer stdout
across all mesh nodes within 500 ms (T4.1.1).
