# 🧱 Concrete
### High-Performance Memory Synchronization Agent (Pure x86_64 Assembly)

[![Docker Image Size](https://img.shields.io/docker/image-size/blockmaker/concrete/latest)](https://hub.docker.com/r/blockmaker/concrete)
[![Docker Pulls](https://img.shields.io/docker/pulls/blockmaker/concrete)](https://hub.docker.com/r/blockmaker/concrete)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](https://opensource.org/licenses/MIT)
[![Platform: Linux](https://img.shields.io/badge/Platform-Linux-orange.svg)](https://kernel.org)
[![Language: ASM](https://img.shields.io/badge/Language-x86__64_ASM-red.svg)](https://nasm.us)

**Concrete** is a minimalist, ultra-low latency synchronization engine designed for distributed systems. Written entirely in **x86_64 Assembly**, it bypasses the standard C library (`libc`) to interact directly with the Linux Kernel via syscalls, achieving near-zero overhead.

---

## 📑 Table of Contents
* [🎯 The Problem & Solution](#-the-problem--the-runtime-tax-in-high-frequency-systems)
* [⚡ Performance Metrics](#-performance-metrics)
* [🏗 System Architecture](#-system-architecture)
* [🛠 Technical Specifications](#-technical-specifications--protocol)
* [🚦 Getting Started](#-getting-started)
* [⚙️ Configuration](#️-configuration)
* [🧪 Testing & QA](#-testing--quality-assurance)
* [📈 Roadmap](#-roadmap--future-development)

---

## 🎯 The Problem: The "Runtime Tax" in High-Frequency Systems

In traditional ingestion stacks (e.g., Python/Node/Go + Redis), processing 500,000 packets per second introduces significant overhead:
* **Context Switching:** Constant jumping between Kernel and User space.
* **Memory Copying:** Data is copied from the NIC buffer to Kernel space, then to the Application buffer.
* **GC Pauses:** Runtimes stop execution to clean up temporary objects.

**At scale, your CPU spends 70% of its time managing the data, not processing it.**

## ⚡ The Solution: Concrete's Fast-Path Architecture

Concrete provides a **Zero-Copy Data Plane** written in x86_64 Assembly. It acts as a dedicated high-speed buffer between the network and your business logic.



### 1. The Ingestion Interface (UDP)
A sensor or a ticker-plant sends a raw UDP frame (**Wire Protocol v2**, 80 bytes):
* **Magic (4 bytes):** `CONC` (`0x434E4F43` little-endian) — instant register-level validation.
* **TTL (1 byte):** Hop flag. `1` = primary ingress (eligible for mesh fan-out), `0` = internal replica.
* **Block ID (1 byte):** Target Block (0-63). Values above 63 are guillotined.
* **Flags (2 bytes):** Reserved (`0x0000`).
* **Sequence ID (8 bytes):** 64-bit monotonic timestamp. `0` = auto-stamp by the engine's Hybrid Logical Clock.
* **Payload (64 bytes):** Raw binary data.

### 2. The Internal Processing (Assembly Core)
The Core uses `epoll` in level-triggered mode. When a packet arrives:
1.  **Direct Read:** `recvfrom` moves data directly into the Core's `.bss` buffer.
2.  **Instant Validation:** Assembly `cmp` instructions validate size, magic, TTL, and block bounds in CPU cycles, not milliseconds.
3.  **Lock-Free Ordering:** A `lock cmpxchg` CAS loop (`seq_guard`) rejects stale, duplicated, or poisoned sequence numbers *in registers* — Last-Write-Wins without a single lock.
4.  **Auto-Stamp:** Primary frames sent with `seq_id = 0` receive a strictly monotonic `CLOCK_MONOTONIC` timestamp (`seq_clock`), with an anti-replay horizon that cannot be frozen by poisoned packets.
5.  **Zero-Copy Write:** The payload is moved directly into a **Shared Memory (SHM)** segment at a calculated offset (`block_id << 6`).

### 3. The Consumer Interface (Shared Memory)
Your high-level application (written in Go, C++, or Rust) maps the same SHM file. **It can read the latest data without a single network call or database query.**

```go
// Example: A Go consumer reading from Concrete SHM
file, _ := os.OpenFile("/dev/shm/concrete.data", os.O_RDONLY, 0666)
data, _ := mmap.Map(file, mmap.RDONLY, 0)

// Accessing Block 7 is just a pointer offset away
latestValue := data[7*64 : 7*64 + 64] 
```

**Result:** Your application logic stays in a high-level language, but your data ingestion happens at the speed of the processor.

---

## 🎯 Project Philosophy
In modern infrastructure, overhead is the enemy. **Concrete** was built to prove that a synchronization layer can be both robust and virtually weightless.

* **Zero Dependencies:** No interpreted languages, no runtime, no virtual machines. Just binary instructions.
* **Kernel-Native:** Utilizes `epoll` for event-driven networking and `mmap` for direct hardware-backed shared memory.
* **Safety First:** Despite being low-level, the core implements strict bounds-checking to prevent Buffer Overflows and unauthorized memory access.

---

## ⚡ Performance Metrics
Concrete is optimized for high-throughput, low-latency environments where every CPU cycle counts.

* **Runtime Footprint:** < 1MB Resident Set Size (RSS).
* **Binary Size:** ~10KB (Static executable, no `libc`).
* **Networking Complexity:** $O(1)$ event processing via `epoll_wait`.
* **Memory Sync Latency:** Microsecond-range `rep movsb` operations for 64-byte block alignment.
* **Packet Handling:** Direct-to-RAM injection. No intermediate buffers or high-level string parsing.

### 📊 Competitor Comparison (Approximate)

| Feature | Python/Node | Go/Rust (Std) | **Concrete (ASM)** |
| :--- | :--- | :--- | :--- |
| **Runtime Overhead** | High (VM/Interpreter) | Low (Runtime/GC) | **Zero (Native)** |
| **Memory Access** | Abstraction Layers | Pointers/References | **Direct Syscall/SHM** |
| **Context Switches** | Frequent | Minimal | **Optimized epoll loop** |
| **Max Throughput** | ~50k PPS | ~150k-250k PPS | **480k+ PPS** |
| **Binary Size** | >50MB (Env) | >5MB | **~10KB** |

---

## 🏗 System Architecture

### Data Flow Diagram
The following ASCII diagram illustrates the path of a synchronization packet from the network interface to the Shared Memory (SHM) segment:

```text
[ UDP Packet ] -> [ Network Card ]
|
v
[ Linux Kernel ] -> [ epoll_wait() ]
|
(80-byte v2 frame) <-----/
|
v
[ Concrete Core ]
|
|-- 1. Validate Size / Magic / TTL / Block (registers)
|-- 2. Sequence Guard: `lock cmpxchg` vs block_seq_table (LWW)
|-- 3. Auto-Stamp: clock_gettime + HLC clamp (if seq_id == 0)
|-- 4. Calculate Offset (block_id << 6)
|-- 5. Execute `rep movsb` (64 bytes)
|
v
[ /dev/shm/concrete.data ] <--- [ Other Microservices ]
```

---

## 🛠 Technical Specifications & Protocol

### The 80-Byte Wire Protocol v2 Packet
Every incoming UDP packet must follow this exact structure. Any variation results in an immediate packet drop — the CAS sequence guard additionally rejects anything that is not strictly fresher than the block's current state.

| Offset | Field | Size | Description |
| :--- | :--- | :--- | :--- |
| **00** | **Magic** | 4 Bytes | `"CONC"` (`0x434E4F43` little-endian). |
| **04** | **TTL** | 1 Byte | Hop flag: `0x01` primary ingress, `0x00` internal replica. `> 1` rejected. |
| **05** | **Block ID** | 1 Byte | Target block. Range 0-63 (`> 63` rejected). |
| **06** | **Flags** | 2 Bytes | Reserved (`0x0000`). |
| **08** | **Sequence ID** | 8 Bytes | 64-bit unsigned monotonic counter / nanosecond timestamp (little-endian). `0` = engine auto-stamps. |
| **16** | **Payload** | 64 Bytes | Raw data written to SHM at `block_id * 64`. |

**Ordering guarantees:** the per-block 64-bit sequence table lives in `.bss` (512 bytes, 8 cache lines) and is updated exclusively via `lock cmpxchg`. Any packet whose `seq_id` is `<= current` (delayed/duplicate) or beyond `current + CONCRETE_MAX_SEQ_JUMP` (poisoned future stamp) is dropped before touching Shared Memory.

### Memory Layout
The Shared Memory region is a fixed 4KB slab, perfectly aligned for CPU cache efficiency.

```text
0x0000 [ Block 0 (64 bytes)  ]
0x0040 [ Block 1 (64 bytes)  ]
...
0x01C0 [ Block 7 (64 bytes)  ] <-- Example Test Offset
...
0x0FC0 [ Block 63 (64 bytes) ]
```

### 📟 The Syscall Stack
Concrete bypasses `libc` and talks directly to the CPU using:
* `sys_socket` & `sys_bind`: Socket initialization.
* `sys_epoll_create1` & `sys_epoll_ctl`: Event notification setup.
* `sys_epoll_wait`: The high-frequency event loop.
* `sys_recvfrom`: Zero-copy network ingestion.
* `sys_clock_gettime`: Raw monotonic timestamp for auto-stamped sequences (vDSO bypassed for auditability).
* `sys_mmap`: Shared memory mapping.
* `sys_write`: Minimalist logging to `stdout`.

---

## 🚀 Quick Start (Pre-built Image)

If you don't want to build from source, you can pull the official hardened image directly from **Docker Hub**:

```bash
# Pull the ultra-minimalist (scratch-based) image
docker pull blockmaker/concrete:latest

# Run the core agent (Map your local /dev/shm for direct access)
docker run -d \
  --name concrete-core \
  -p 8080:8080/udp \
  --ipc="shareable" \
  blockmaker/concrete:latest

# Write block 7 and read it back (zero network for the consumer!)
python3 examples/send_frame.py 127.0.0.1 8080 7 "HELLO_CONCRETE"
```

### Single-node sidecar (Docker Compose)

```bash
cd examples/docker-standalone && docker compose up -d
python3 ../send_frame.py 127.0.0.1 8080 7 "HELLO_CONCRETE"
docker compose logs -f consumer      # -> BLOCK 7 = HELLO_CONCRETE
```

### 3-node DSM mesh (autonomous DNS discovery)

```bash
cd examples/docker-mesh && docker compose up -d
python3 ../send_frame.py 127.0.0.1 18080 7 "MESH_EXAMPLE"
docker compose logs -f consumer-1 consumer-2 consumer-3
# all three print: BLOCK 7 = MESH_EXAMPLE
```

### Kubernetes (Helm)

```bash
helm install my-mesh charts/concrete --set mode=mesh --set replicaCount=3
# Headless Service + CoreDNS auto-discovery; see docs/KUBERNETES.md
```

---

## 🚦 Getting Started

### Prerequisites
* **Linux Environment** (Kernel 4.x+)
* **Docker & Docker Compose**
* **NASM & Binutils** (For native builds)

### 1. Orchestrated Deployment & Test
The fastest way to verify Concrete is using the automated test suite. This compiles the source, spins up the Core, and executes a native trigger to verify memory integrity.

```bash
docker compose up --build --abort-on-container-exit --exit-code-from tester
```

### 2. Native Build
To build the binaries directly on your Linux host:

```bash
# Build binaries in /bin
make clean && make

# Start the synchronization agent
./bin/concrete_core
```

### 3. Manual Memory Injection
Use the included `concrete_trigger` utility to manually sync data:

```bash
# Usage: ./bin/concrete_trigger <ID> "<MESSAGE>"
./bin/concrete_trigger 7 "PROT_V2_ACTIVE"
```

---

## ⚙️ Configuration

Concrete is highly customizable through Environment Variables. This makes it a perfect fit for Docker and Kubernetes deployments.

| Variable | Default | Description |
| :--- | :--- | :--- |
| `CONCRETE_PORT` | `8080` | The base UDP port. The Agent listens for cluster syncs on this port, and opens `PORT + 1` (e.g., 8081) for local IPC triggers. |
| `CONCRETE_SHM` | `/dev/shm/concrete.data` | The absolute path to the POSIX Shared Memory file. |
| `CONCRETE_LOG` | `1` | Verbosity level. `0` = Silent (Max Performance), `1` = Info (Startup/Shutdown), `2` = Debug (Trace every delta/merge + mesh discovery). |
| `CONCRETE_MAX_SEQ_JUMP` | `60000000000` | Anti-replay horizon in nanoseconds. Incoming `seq_id` deltas beyond `current + jump` are dropped in registers, so a poisoned future stamp can never freeze a block. |
| `CONCRETE_MESH_HOST` | *(unset)* | Headless service name for mesh peer discovery. Unset = pure standalone mode (zero DNS boot work, zero extra descriptors). |
| `CONCRETE_DNS_INTERVAL` | `5` | Seconds between mesh refresh queries (first query fires 1ms after boot). |

### Example `docker-compose.yml` snippet:

```yaml
services:
  concrete:
    build: .
    environment:
      - CONCRETE_PORT=8080
      - CONCRETE_LOG=2
```

---

## 🧪 Testing & Quality Assurance

Concrete includes a comprehensive suite to ensure protocol integrity, memory safety, and high-frequency stability.

### 1. Environment Preparation
Before running native tests, initialize the Shared Memory segment to ensure correct permissions and size:
```bash
sh scripts/setup_shm.sh
```

### 2. Functional Validation
The functional suite verifies block alignment, data persistence, and boundary conditions (ID 0 to 63).
```bash
# Run via Docker Compose (Recommended for isolated validation)
docker-compose up tester

# Or run natively (Requires core running in background)
sh scripts/test_functional.sh
```

### 3. Unit Test Suite (Pure Modules)
Every pure Assembly module (parsers, CAS guard) ships a standalone C unit test compiled in `/tmp` and executed in the foreground:
```bash
./tests/run_unit_tests.sh            # all suites
./tests/run_unit_tests.sh src/sync   # filter by directory
```

### 4. Protocol & Ordering Integration Tests
Python + `strace` harness covering the acceptance criteria of the active roadmap stories (frame guillotine, CAS ordering, auto-stamp, poison horizon, hot-path syscall audit):
```bash
python3 tests/unit/test_seq_ordering.py       # T1.1.1 LWW ordering
python3 tests/unit/test_frame_v2_bounds.py    # T1.1.2 hostile frames
python3 tests/unit/test_auto_stamp.py         # T1.2.1 HLC auto-stamp
python3 tests/unit/test_poison_horizon.py     # T1.2.2 anti-replay
./tests/sys/test_hotpath_syscalls.sh          # T1.1.3 zero-syscall audit
./tests/sys/test_explicit_seq_bypass.sh       # T1.2.3 explicit-seq bypass
```
Each test launches its own `bin/concrete_core` as a short-lived child and cleans up via SIGTERM.

### 4. Examples & Kubernetes Validation
```bash
./tests/e2e/test_examples_smoke.sh   # T4.1.1 boots both example stacks + 500ms consumer assertions
./tests/k8s/test_helm_mesh.sh        # T4.2.1 helm lint --strict + template; E2E if a cluster is reachable
```

### 3. Security Audit (Protocol Fuzzing)
This test spawns an isolated Docker container and attacks the UDP socket with malformed, truncated, and out-of-bounds packets to verify the x86_64 Core's resilience.
```bash
sh scripts/security_fuzz.sh
```

### 4. High-Frequency Benchmarking
To measure the true throughput of the Assembly engine without Bash overhead, we use a high-concurrency Go stresser.

**Performance Metrics:**
* **Throughput:** ~390,000 - 480,000 PPS (Packets Per Second).
* **Latency:** Sub-3 microseconds internal processing.
* **Zero-Copy:** Direct Kernel-to-SHM data flow.

**Execution:**
1. Ensure the core is running: `./bin/concrete_core &`
2. Launch the stress test:
```bash
go run scripts/bench.go
```
3. Inspect the results in RAM:
```bash
hexdump -C /dev/shm/concrete.data | head -n 20
```

---

## 🛠️ Project Structure
* `src/`: x86_64 Assembly source code (top-level baseline modules + subsystem router `src/INDEX.md`).
  * `src/sync/`: Wire Protocol v2 ordering + mesh relay (`seq_guard` CAS LWW, `seq_clock` HLC auto-stamp + horizon, `mesh_relay` TTL fan-out, `mesh_discovery/refresh/selfip/swap`), each with a ≤35-line ABI sidecar `.md`.
  * `src/net/`: Boot-time DNS service discovery (RFC 1035 stack, Epic 2).
* `examples/`: turnkey stacks — `docker-standalone/` (sidecar IPC), `docker-mesh/` (3-node DNS mesh), polyglot zero-copy consumers (`go/`, `rust/`, `python/`), `send_frame.py` producer.
* `charts/concrete/`: Zero-Bloat Helm chart — Headless Mesh (default), DaemonSet and Sidecar topologies, hardened securityContext, 8Mi requests.
* `docs/`: `ARCHITECTURE.md` (packet flow, CAS/HLC invariants, DNS state machine, memory map) and `KUBERNETES.md` (topology decision guide + hardening).
* `tests/`: `run_unit_tests.sh` (pure-module C suites), Python/strace integration harness per story, `chaos/` (convergence + split-brain), `sys/` (syscall audits), `e2e/` (example smoke), `k8s/` (Helm lint + cluster E2E).
* `bin/`: Compiled ELF64 binaries.
* `scripts/setup_shm.sh`: Environment and permission initializer.
* `scripts/test_functional.sh`: Logic and boundary validation.
* `scripts/security_fuzz.sh`: Docker-based vulnerability audit.
* `scripts/bench.go`: High-performance Go-based stresser.
* `ROADMAP.md`: Story-by-story technical backlog with live status board.

---

## 📈 Roadmap & Future Development

The full technical backlog (Epic 1 Wire Protocol v2 & Atomic Ordering, Epic 2 Autonomous DNS Peer Discovery, Epic 3 Zero-Blocking Mesh Replication, Epic 4 Cloud-Native Packaging) with a live status board lives in **[ROADMAP.md](ROADMAP.md)**.

**Status snapshot:**
- [x] **Baseline `v1.0.0`:** Single-node epoll fast-path + SHM slab.
- [x] **Epic 1 — Wire Protocol v2 & Atomic Ordering:** 80-byte frame, hardware CAS sequence guard, HLC auto-stamp, anti-replay horizon.
- [x] **Epic 2 — Autonomous DNS Peer Discovery:** RFC 1035 stack, multi-A Headless extractor, timerfd refresh loop, zero-packet self-IP filtering (validated on 3-node Docker mesh + churn).
- [x] **Epic 3 — Zero-Blocking Mesh Replication:** TTL-gated non-blocking fan-out relay, validated by the chaos suite (concurrent flood convergence, netem reorder, split-brain heal, storm bounds).
- [x] **Epic 4 — Cloud-Native Packaging, Examples & DX:** runnable examples + polyglot consumers, Zero-Bloat Helm chart (3 topologies), architecture/Kubernetes docs, ABI sidecar lint.

---

## 📜 License
This project is licensed under the **MIT License**. See the `LICENSE` file for details.

---

## 🏢 Backed by BlockMaker S.R.L.

**Concrete** was engineered from scratch by the engineering team at **BlockMaker S.R.L.**, led by **Fernando Ezequiel Mancuso** (Head of Engineering).

At BlockMaker, we believe in deep tech, zero-dependency architectures, and pushing the absolute limits of hardware efficiency. We are actively encouraging the global engineering community to fork, benchmark, and contribute to this project.

If you love low-level systems engineering and uncompromising performance, feel free to reach out at [fernando.mancuso@blockmaker.net](mailto:fernando.mancuso@blockmaker.net).
