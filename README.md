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
* [🎯 The Problem & Solution](#-the-problem-the-runtime-tax-in-high-frequency-systems)
* [⚡ Performance Metrics](#-performance-metrics)
* [🏗 System Architecture](#-system-architecture)
* [🛠 Technical Specifications](#-technical-specifications--protocol)
* [🚀 Quick Start](#-quick-start-pre-built-image)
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

Concrete provides a **Zero-Copy Data Plane** written in x86_64 Assembly. It exposes two deliberately different interfaces, and conflating them is the most common integration mistake:

### 0. The Architectural Boundary: SHM for Services, UDP for the Mesh

| Plane | Transport | Endpoint | Intended users |
| :--- | :--- | :--- | :--- |
| **Application plane** | POSIX SHM + `mmap` | `/dev/shm/concrete.data` (4096 B) | Local co-located microservices, sidecars and Pod containers (`--ipc=shareable` / shared `emptyDir` memory volume). **Canonical API.** |
| **Local wake-up** | UDP, content-agnostic | `127.0.0.1:(CONCRETE_PORT + 1)` | Local producers telling the engine "dirty blocks are ready". Not a data path. |
| **Mesh / wire plane** | UDP, Wire Protocol v2 (80 B) | `0.0.0.0:CONCRETE_PORT` | Concrete-to-Concrete mesh replication, plus external sensors / diagnostic wire tools when SHM sharing is impossible. |

**Local services never serialize JSON/HTTP and never craft 80-byte Wire Protocol v2 frames to talk to Concrete on the same host.** They map 4 KB of shared memory and read or write 64-byte blocks directly.

### 1. Application Plane: Local Consumers (`PROT_READ`, `MAP_SHARED`)

Your high-level application (Go, C++, Rust, Python...) opens `/dev/shm/concrete.data`, maps it read-only and reads the latest 64-byte block at `block_id * 64` (`block_id << 6`). **Zero syscalls after `mmap`, zero network calls, no locks.**

```go
// Go consumer: map the 4 KB slab read-only and read Block 7
file, _ := os.OpenFile("/dev/shm/concrete.data", os.O_RDONLY, 0666)
data, _ := mmap.Map(file, mmap.RDONLY, 0)

// Block 7 lives at byte offset 7 * 64 = 0x1C0. Use Blocks 1..63 for application
// data: Block 0 holds engine control metadata (see Memory Layout).
latestValue := data[7*64 : 7*64+64]
```

SHM is **passive memory**: the kernel pushes nothing and the engine sends no signals. Consumers read on demand or poll the slab (an L1-cached load loop is enough); see [Concurrency & Atomicity Notes for SHM Readers](#concurrency--atomicity-notes-for-shm-readers) before consuming multi-field payloads.

### 2. Application Plane: Local Producers (`PROT_READ | PROT_WRITE` + wake-up on `PORT + 1`)

A co-located producer writes into the same slab and then pokes the engine's loopback socket:

1. **Write the full 64-byte payload** at `shm_base + (block_id << 6)`, zero-padded, with `block_id` in `1..63`.
2. **Publish the dirty bit** `1 << block_id` in the 64-bit bitmap at `OFFSET_DIRTY` (byte offset `8`) with release semantics, so the payload store is ordered before the bit.
3. **Send a 1-byte, content-agnostic UDP datagram** to `127.0.0.1:(CONCRETE_PORT + 1)`. The syscall itself is a full barrier.

Concrete wakes up, drains the dirty bitmap, auto-stamps the monotonic HLC sequence, updates its internal sequence guard and fans out 80-byte Wire Protocol v2 frames (`TTL=1`) to the mesh. The wake-up datagram itself is discarded: only the SHM bitmap and the SHM payload matter.

```c
/* Local SHM producer (C): write Block 7, mark it dirty, wake the engine. */
#include <sys/mman.h>
#include <sys/socket.h>
#include <netinet/in.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

int main(void) {
    int fd = open("/dev/shm/concrete.data", O_RDWR);
    uint8_t *shm = mmap(NULL, 4096, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    uint64_t *dirty = (uint64_t *)(shm + 8);      /* OFFSET_DIRTY */
    const unsigned block = 7;                     /* Blocks 1..63 */

    uint8_t payload[64] = {0};                    /* zero-pad the whole block */
    memcpy(payload, "HELLO_CONCRETE", 14);
    memcpy(shm + (block << 6), payload, 64);

    /* Release: the 64-byte payload is visible before the dirty bit */
    __atomic_fetch_or(dirty, 1ULL << block, __ATOMIC_RELEASE);

    int s = socket(AF_INET, SOCK_DGRAM, 0);
    struct sockaddr_in w = { .sin_family = AF_INET,
                             .sin_port = htons(8081),          /* PORT + 1 */
                             .sin_addr.s_addr = htonl(0x7F000001) };
    sendto(s, "!", 1, 0, (struct sockaddr *)&w, sizeof w);
    close(s);
    return 0;
}
```

The engine clears the whole 64-bit bitmap after scanning it, so a producer racing that clear can lose its bit: re-assert the bit if the update must be relayed.

### 3. Mesh / Wire Plane: UDP `CONCRETE_PORT` (Wire Protocol v2)

The 80-byte frame is the **inter-node** transport, not the local service API. It is what `CONCRETE_PORT` parses, what `mesh_relay` forwards, and what external sensors / test harnesses use when direct SHM sharing is impossible:

* **Magic (4 bytes):** `CONC` — wire bytes `43 4F 4E 43`; as an x86_64 little-endian dword: `0x434E4F43`. Instant register-level validation.
* **TTL (1 byte):** Hop flag. `1` = primary ingress (eligible for mesh fan-out), `0` = internal replica.
* **Block ID (1 byte):** Target Block (0-63). Values above 63 are guillotined.
* **Flags (2 bytes):** Reserved (`0x0000` recommended). Ignored on RX, preserved verbatim across relay.
* **Sequence ID (8 bytes):** 64-bit monotonic stamp. `0` = auto-stamp by the engine's Hybrid Logical Clock (only valid with `TTL=1`).
* **Payload (64 bytes):** Raw binary data.

### 4. The Internal Processing (Assembly Core)
The Core uses `epoll` in level-triggered mode. When a Wire v2 packet arrives on `CONCRETE_PORT`:
1.  **Direct Read:** `recvfrom` moves data directly into the Core's `.bss` buffer.
2.  **Instant Validation:** Assembly `cmp` instructions validate size (`== 80`), magic, TTL (`0|1`), and block bounds in CPU cycles, not milliseconds.
3.  **Lock-Free Ordering:** A `lock cmpxchg` CAS loop (`seq_guard`) rejects stale, duplicated, or poisoned sequence numbers *in registers* — Last-Write-Wins without a single lock.
4.  **Auto-Stamp:** Primary frames sent with `seq_id = 0` receive a strictly monotonic `CLOCK_MONOTONIC` timestamp with an HLC forward clamp (`seq_clock`). The anti-replay horizon applies only to explicit non-zero sequences.
5.  **Zero-Copy Write:** The payload is moved directly into **Shared Memory (SHM)** at the calculated offset (`block_id << 6`).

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
* **Binary Size:** ~13KB stripped (~29KB with DWARF debug info as built by `make`; static executable, no `libc`).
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
| **Binary Size** | >50MB (Env) | >5MB | **~13KB** |

---

## 🏗 System Architecture

### Data Flow: Application Plane vs. Mesh Plane

```text
 LOCAL SERVICES (same host / Pod / IPC namespace)            REMOTE MESH PEERS
 ┌─────────────────────────────────┐                       ┌──────────────────────┐
 │ consumer   mmap(PROT_READ)      │                       │  Concrete node       │
 │ producer   mmap(PROT_RW)        │                       │  Wire Protocol v2    │
 └───────────────┬─────────────────┘                       └───────────┬──────────┘
                 │ read / write 64-byte blocks                          │ 80-byte frames
                 ▼                                                     ▼
   /dev/shm/concrete.data  ◄──── rep movsb ────  [ Concrete Core ] ◄──── UDP
   Block 0    engine control metadata            epoll_wait()          0.0.0.0:CONCRETE_PORT
   Block 1-63 application data                        ▲
                 │                                    │ 1-byte wake-up (content ignored)
                 └────────── OFFSET_DIRTY (byte 8) ───┘ 127.0.0.1:(CONCRETE_PORT + 1)
```

### Dual UDP Socket Semantics

Concrete binds exactly two UDP sockets, and they are **not** interchangeable:

| Socket | Bind address | Tag | Purpose | Parses Wire v2? |
| :--- | :--- | :--- | :--- | :--- |
| **Mesh ingestion** | `0.0.0.0:CONCRETE_PORT` (default `8080`) | `TAG_REMOTE = 2` | Concrete↔Concrete replication; external sensors / wire tools | **Yes** — strict 80-byte `"CONC"` frames |
| **Local wake-up** | `127.0.0.1:(CONCRETE_PORT + 1)` (default `8081`) | `TAG_LOCAL = 1` | Loopback IPC: "scan `OFFSET_DIRTY` and broadcast dirty blocks" | **No** — payload drained and discarded |

`sync_handle_local` (tag 1) never parses the datagram: it reads the dirty bitmap from SHM and emits fresh `TTL=1, seq=0` frames through the same HLC/sequence guard before relaying. `sync_handle_remote` (tag 2) is the only path that validates and applies Wire Protocol v2 frames.

**Port planning:** `CONCRETE_PORT + 1` is derived automatically (`base_port + 1`) and is **not** independently configurable. When co-locating Concrete next to services that already use `:8080` or `:8081` (e.g. La Roca PubSub gossip), choose a non-overlapping pair such as `CONCRETE_PORT=9090` (binds `9090` and `9091`).

---

## 🛠 Technical Specifications & Protocol

### The 80-Byte Wire Protocol v2 Packet (Mesh Plane)

This is the format parsed **only** on `0.0.0.0:CONCRETE_PORT`. The RX guillotine enforces exactly four invariants: **frame size `== 80`**, **Magic `"CONC"`**, **TTL `0` or `1`**, and **Block ID `0..63`**. Anything violating them is dropped in registers before any SHM write. `Flags` is not validated.

| Offset | Field | Size | Description |
| :--- | :--- | :--- | :--- |
| **00** | **Magic** | 4 Bytes | `"CONC"` — wire bytes `43 4F 4E 43`; x86_64 LE dword `0x434E4F43` (not `0x434F4E43`). |
| **04** | **TTL** | 1 Byte | Hop flag: `0x01` primary ingress, `0x00` internal replica. `> 1` rejected. Mutated `1 → 0` in place by `mesh_relay`. |
| **05** | **Block ID** | 1 Byte | Target block. Range 0-63 (`> 63` rejected). |
| **06** | **Flags** | 2 Bytes | Reserved; `0x0000` recommended for forward compatibility. **Ignored on RX**; preserved verbatim across relay. |
| **08** | **Sequence ID** | 8 Bytes | 64-bit unsigned stamp (little-endian). `0` = engine auto-stamps (only when `TTL == 1`). |
| **16** | **Payload** | 64 Bytes | Raw data written to SHM at `block_id * 64`. |

#### Sequence Domain Invariants (`seq_clock` + `seq_guard`)

* **Auto-stamp is TTL=1 only:** `seq_id == 0` with `TTL == 1` is stamped with `CLOCK_MONOTONIC` nanoseconds, clamped forward to `max(now, current + 1)`. `TTL == 0` with `seq_id == 0` is rejected as invalid (`-3`), never written.
* **Horizon is explicit-seq only:** `CONCRETE_MAX_SEQ_JUMP` (default `60_000_000_000` ns) rejects explicit non-zero sequences more than the horizon ahead of the block's current sequence (`-4`). On a fresh block (`current == 0`) any explicit sequence sets the baseline. Auto-stamped frames bypass the horizon check because the HLC clamp already keeps them monotonic.
* **Never mix sequence domains:** raw counters (`1, 2, 3…`) and nanosecond auto-stamps are mutually exclusive on a block. A raw counter behind a `~10^15` ns stamp is rejected as `STALE` until it exceeds the stamp; a nanosecond auto-stamp arriving after a small counter jumps over it. Either every producer sends `seq_id = 0, TTL = 1`, or all share one strictly increasing clock domain.
* **Per-block LWW:** the 64-bit sequence table lives in Concrete's private `.bss` (512 B, 8 cache lines) and is updated exclusively via `lock cmpxchg`. Packets with `seq_id <= current` (delayed/duplicate) are dropped before touching SHM.

### Memory Layout

`/dev/shm/concrete.data` is a fixed **4096-byte** slab (64 blocks × 64 bytes, cache-line aligned). `CONCRETE_SHM` can relocate the path.

```text
0x0000 [ Block 0  64B ]  RESERVED for engine control metadata
        0x0000..0x0003   OFFSET_SEM    legacy reserved (unused)
        0x0008..0x000F   OFFSET_DIRTY  64-bit dirty-block bitmap (PORT + 1 path)
0x0040 [ Block 1  64B ]  ┐
0x0080 [ Block 2  64B ]  │
...                     │ application data: Blocks 1..63
0x01C0 [ Block 7  64B ]  │ (byte offset = block_id << 6)
...                     │
0x0FC0 [ Block 63 64B ]  ┘
```

**CRITICAL:** Block 0 aliases the engine's control metadata. Bytes `8..15` are the dirty bitmap read and cleared by the `PORT + 1` handler. Writing arbitrary payload to Block 0 clobbers `OFFSET_DIRTY`, and a wake-up zeroes bytes `8..15` of Block 0. **Application data MUST use Blocks 1..63 (`0x0040..0x0FC0`).** The engine does not enforce this reservation; it is an integration contract.

The 512-byte `block_seq_table` (64 × 8 B) lives strictly in Concrete's private `.bss` (`align 64`) and is **not** inside the SHM file, so external readers cannot observe the engine's sequence state.

### Concurrency & Atomicity Notes for SHM Readers

* Concrete commits each 64-byte payload with `rep movsb` followed by `mfence`, **without** an in-SHM cross-process SeqLock. The sequence CAS happens in private `.bss` **before** the payload copy, so it cannot serve as a reader-visible version.
* x86_64 only guarantees hardware atomicity for naturally aligned accesses up to 8 bytes (16 bytes with SSE). A concurrent `PROT_READ` consumer of a full 64-byte payload can observe a torn mix of old and new bytes.
* If strict snapshot consistency matters, either:
  * **Stabilized double-read:** read the 64 bytes, execute a load fence (`lfence` / `atomic_thread_fence(acquire)`), read again and compare; retry until both reads are identical, or
  * **Self-validating payload:** embed an application-level checksum or epoch/generation counter inside the 64-byte struct and reject mismatches.
* Naturally aligned single 8-byte fields are safe to read atomically.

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

# Run the core agent (share its IPC namespace so local services can mmap /dev/shm)
docker run -d \
  --name concrete-core \
  -p 8080:8080/udp \
  --ipc="shareable" \
  blockmaker/concrete:latest
```

> `-p 8080` exposes the **mesh/wire plane**. Co-located services in the same IPC namespace use `/dev/shm/concrete.data` instead (see §1–2 of the Solution above).

### Wire-tool smoke test (diagnostic, not the local API)

`send_frame.py` crafts a raw 80-byte Wire Protocol v2 frame and injects it on `CONCRETE_PORT`, exactly like an external sensor. Use it to verify the mesh/wire path:

```bash
# External wire producer: Block 7 via UDP :8080
python3 examples/send_frame.py 127.0.0.1 8080 7 "HELLO_CONCRETE"
```

### Production path for co-located services

Map the slab and read or write blocks directly — no UDP frame assembly:

* **Consumer:** `mmap(PROT_READ, MAP_SHARED)` and read `block_id << 6` (Go snippet above).
* **Producer:** publish the dirty bit at offset 8 (release), then send a 1-byte wake-up to `127.0.0.1:(CONCRETE_PORT + 1)` (C snippet above).

### Single-node sidecar (Docker Compose)

```bash
cd examples/docker-standalone && docker compose up -d
python3 ../send_frame.py 127.0.0.1 8080 7 "HELLO_CONCRETE"   # wire injection (diagnostic)
docker compose logs -f consumer      # -> BLOCK 7 = HELLO_CONCRETE
```

### 3-node DSM mesh (autonomous DNS discovery)

```bash
cd examples/docker-mesh && docker compose up -d
python3 ../send_frame.py 127.0.0.1 18080 7 "MESH_EXAMPLE"    # wire injection into the mesh entrypoint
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

### 3. Manual Memory Injection (Wire Tool)

`concrete_trigger` is a diagnostic **wire** producer: it assembles an 80-byte Wire Protocol v2 frame (`TTL=1`, `seq=0` → auto-stamp) and sends it to `127.0.0.1:8080`. It does **not** use the `PORT+1` dirty-bitmap wake-up.

```bash
# Usage: ./bin/concrete_trigger <ID> "<MESSAGE>"
./bin/concrete_trigger 7 "PROT_V2_ACTIVE"
```

For the local SHM producer path (write block → set dirty bit → wake `PORT+1`), use the C snippet in §2 of the Solution.

---

## ⚙️ Configuration

Concrete is highly customizable through Environment Variables. This makes it a perfect fit for Docker and Kubernetes deployments.

| Variable | Default | Description |
| :--- | :--- | :--- |
| `CONCRETE_PORT` | `8080` | Base UDP port. Binds `0.0.0.0:PORT` for Wire Protocol v2 mesh ingestion (`TAG_REMOTE`) and `127.0.0.1:PORT+1` for the content-agnostic dirty-bitmap wake-up (`TAG_LOCAL`). `PORT+1` is derived (`base + 1`) and not independently configurable. Co-locating with services on `:8080`/`:8081`? Use a free pair, e.g. `CONCRETE_PORT=9090` (binds `9090`/`9091`). |
| `CONCRETE_SHM` | `/dev/shm/concrete.data` | Absolute path to the POSIX Shared Memory file — the canonical local API for co-located consumers and producers. |
| `CONCRETE_LOG` | `1` | Verbosity level. `0` = Silent (Max Performance), `1` = Info (Startup/Shutdown), `2` = Debug (Trace every delta/merge + mesh discovery). |
| `CONCRETE_MAX_SEQ_JUMP` | `60000000000` | Forward-jump poison horizon (ns) for **explicit non-zero** `seq_id` frames. Auto-stamped (`seq_id=0, TTL=1`) frames bypass it. Never mix raw counters with ns auto-stamps on one block. |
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
docker compose up tester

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

### 5. Examples & Kubernetes Validation
```bash
./tests/e2e/test_examples_smoke.sh   # T4.1.1 boots both example stacks + 500ms consumer assertions
./tests/k8s/test_helm_mesh.sh        # T4.2.1 helm lint --strict + template; E2E if a cluster is reachable
```

### 6. Security Audit (Protocol Fuzzing)
This test spawns an isolated Docker container and attacks the UDP socket with malformed, truncated, and out-of-bounds packets to verify the x86_64 Core's resilience.
```bash
sh scripts/security_fuzz.sh
```

### 7. High-Frequency Benchmarking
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
  * `src/net/`: Non-blocking RFC 1035 DNS resolver & nameserver loader (Epic 2).
* `examples/`: turnkey stacks — `docker-standalone/` (sidecar IPC), `docker-mesh/` (3-node DNS mesh), polyglot zero-copy SHM consumers (`go/`, `rust/`, `python/`), `send_frame.py` diagnostic wire producer.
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
