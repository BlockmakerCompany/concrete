# 🏗 Concrete Architecture Deep-Dive

> Concrete v2.0.0 — a Distributed Shared Memory (DSM) engine written in pure
> x86_64 Assembly (NASM, System V AMD64 ABI, static ELF, zero `libc`).
> Every claim in this document maps to a named `.asm` module with a ≤35-line
> ABI sidecar contract in `src/`.

---

## 1. Design Principles

| Principle | Enforcement |
|---|---|
| **Zero heap at runtime** | No `sys_brk`/`sys_mmap`-alloc after boot; all state lives in statically sized `.bss` slabs (kernel zero-fill) |
| **Deterministic hot path** | Down to 1–2 syscalls per packet on the replica/explicit-seq ingestion path (`epoll_wait`, amortized over a burst, + `recvfrom`); auto-stamp adds `clock_gettime`, primary mesh ingress adds one non-blocking `sendto` per peer |
| **Lock-free concurrency** | Single-threaded `epoll` loop + hardware atomics (`lock cmpxchg`, `lock xadd`, `lock inc`) — no `futex`, no mutexes |
| **Register-level bounds** | Size, magic, TTL and block-id validation happens in CPU registers before any memory write |
| **Zero-blocking networking** | Every socket is `O_NONBLOCK`; mesh fan-out uses `MSG_DONTWAIT`; backpressure is a counter increment, never a sleep |

---

## 2. Wire Protocol v2 (80 bytes, cache-aligned)

```text
offset  size  field        notes
------  ----  -----------  ------------------------------------------------
0x00    4B    magic        "CONC" — wire bytes 43 4F 4E 43, LE dword
                          0x434E4F43 (register compare; not 0x434F4E43)
0x04    1B    ttl          1 = primary ingress (fan-out eligible)
                           0 = internal replica (local SHM write only, never re-relayed)
0x05    1B    block_id     0..63 ( > 63 guillotined in registers)
0x06    2B    flags        reserved (0x0000 recommended); ignored on RX,
                          preserved verbatim across TTL 1 -> 0 relay
0x08    8B    seq_id       64-bit LE Hybrid Logical Clock stamp.
                           0 on a ttl=1 frame => engine auto-stamps.
0x10    64B   payload      copied verbatim to SHM offset block_id << 6
```

The 80-byte frame spans 1¼ cache lines. The RX buffer is 64-byte aligned, so
the payload at `+0x10` is 16-byte aligned (it crosses a cache-line boundary at
payload byte 48); the destination SHM slot (`block_id << 6`) is 64-byte aligned,
so ERMS `rep movsb` writes exactly one cache line in `/dev/shm/concrete.data`.

---

## 3. Packet Flow (Ingress → SHM → Mesh)

```text
                UDP datagram (:8080)
                       │
                       ▼
        ┌─────────────────────────────────┐
        │  epoll_wait (level-triggered)   │  tags: 1=LOCAL trigger 2=REMOTE mesh
        │                                 │        3=DNS timer    4=DNS UDP
        └───────────────┬─────────────────┘
                        ▼
        ┌──────────────────────────────────────┐
        │ recvfrom → rx_buffer (.bss, 1024B)   │   syscall #45
        └───────────────┬──────────────────────┘
                        ▼
        ┌─────────────────────────────────┐
        │ REGISTER GUILLOTINE             │   size==80? magic==CONC?
        │ (concrete_sync.asm)             │   ttl<=1? block_id<=63?
        └───────────────┬─────────────────┘
                        ▼
        ┌─────────────────────────────────┐
        │ seq_clock_resolve               │   ttl=1 & seq=0 → auto-stamp:
        │ (src/sync/seq_clock.asm)        │     clock_gettime(CLOCK_MONOTONIC)
        │                                 │     HLC clamp: new = max(now, cur+1)
        │  horizon guard: seq > cur+      │   explicit seq: 0 extra syscalls
        │  MAX_SEQ_JUMP → drop            │
        └───────────────┬─────────────────┘
                        ▼
        ┌─────────────────────────────────┐
        │ seq_guard_commit                │   lock cmpxchg [table[b*8]], seq
        │ (src/sync/seq_guard.asm)        │   CAS retry on lost race
        │                                 │   stale (seq<=cur) → drop, no write
        └───────────────┬─────────────────┘
                        ▼
        ┌─────────────────────────────────┐
        │ rep movsb 64B                   │   /dev/shm/concrete.data
        │ → SHM offset block_id << 6      │   (mmap'd at boot, concrete_shm.asm)
        └───────────────┬─────────────────┘
                        ▼
        ┌─────────────────────────────────┐
        │ mesh_relay_frame                │   ttl==0 → return (loop guard)
        │ (src/sync/mesh_relay.asm)       │   ttl==1 → byte[4]=0 in place,
        │                                 │   sendto(fd, 80, MSG_DONTWAIT)
        │  -EAGAIN/-ENETUNREACH →         │   to each peer_table[i] (16B
        │    lock inc mesh_tx_drops       │   sockaddr_in); never blocks
        └─────────────────────────────────┘
```

### 3.1 Ordering invariant

Every block has one 64-bit sequence slot (`block_seq_table`, 64 × 8 B =
512 B = 8 cache lines, `.bss align 64`). A write is accepted **iff**
`incoming > current`; an explicit non-zero sequence must additionally satisfy
`incoming <= current + CONCRETE_MAX_SEQ_JUMP` **when `current > 0`** (default
60 s in nanoseconds; a fresh block accepts any explicit sequence as baseline).
Auto-stamped frames (`seq_id = 0`, `TTL = 1`) are HLC-clamped to
`max(now, current + 1)` and bypass the horizon check. The CAS retry loop:

```nasm
.cas_retry:
    cmp rdx, rax                                 ; incoming vs current
    jbe .drop_packet                             ; stale / duplicate
    lock cmpxchg [block_seq_table + rbx*8], rdx  ; atomic swap
    jnz .cas_retry                               ; lost race → re-check RAX
```

This yields cluster-wide **Last-Write-Wins**: delayed, duplicated or
poisoned packets can never regress shared state, and no single `seq_id`
can freeze a block forever (horizon guillotine).

### 3.2 Hybrid Logical Clock (HLC)

`seq_id` for auto-stamped frames is `(monotonic_ns << 0) | forward clamp`:
the raw `CLOCK_MONOTONIC` nanoseconds are raised to `current + 1` when the
block already holds a fresher sequence (NTP slew, peer-forwarded state).
Producers need no central coordinator; explicit non-zero `seq_id` values
pass through with zero extra syscalls.

---

## 4. Mesh Discovery State Machine (RFC 1035 over epoll)

```text
boot: CONCRETE_MESH_HOST set?
  │ no                    │ yes
  ▼                       ▼
standalone mode       dns_nameserver_load  ← /etc/resolv.conf (once)
(2 fds, 0 DNS work)        │
                           ▼
                    mesh_selfip_check ← connect(getsockname) probe;
                    loopback verdicts discarded (Docker 127.0.0.11 trap)
                           │
                           ▼
        ┌───────────────────────────────────────┐
        │ epoll descriptors (single loop):      │
        │  tag 1  fd_local     IPC trigger RX   │  127.0.0.1:PORT+1 (dirty map)
        │  tag 2  fd_remote    DATA_UDP  RX    │  0.0.0.0:PORT (Wire v2)
        │  tag 3  dns_timer_fd TIMER      RX    │  timerfd interval (5s def.)
        │  tag 4  dns_fd       DNS_UDP    RX    │  SOCK_NONBLOCK
        └───────────────────────────────────────┘

timer tick (tag 3):
  read(expiry counter) → getrandom(TXID,2) → dns_build_query(host) →
  sendto(dns_fd, MSG_DONTWAIT)                       ; never blocks

dns reply (tag 4):
  recvfrom → dns_parse_mesh_peers(buf,len,txid,&staging,port_be)
  │ malformed / TXID mismatch → keep previous table (never zero peers)
  ▼
  mesh_peer_swap:
    for each A record: self/loopback filter (authoritative connect-probe)
    → compact → publish peer_table + peer_count atomically-in-effect
      (same epoll thread ⇒ zero contention with relay)
```

Peers converge to the identical byte state because every relayed frame
carries the sender's committed `seq_id`; replicas run the same CAS gate
before touching SHM, so replaying an old state is a no-op.

---

## 5. Memory Map

```text
/dev/shm/concrete.data  (4096 bytes, mmap MAP_SHARED at boot)

0x0000  Block 0    64B   ── engine control metadata (RESERVED):
                           0x0000..0x0003  OFFSET_SEM    (legacy, unused)
                           0x0008..0x000F  OFFSET_DIRTY  (64-bit dirty map,
                                                         PORT+1 wake-up)
0x0040  Block 1    64B   ┐
  ...                    │  application data: Blocks 1..63
0x0FC0  Block 63   64B   ┘  application slot = block_id << 6

.bss (kernel zero-filled, zero heap):
  rx_buffer        1024B  align 64     single RX datagram scratch
  tx_buffer          80B  align 64     assembled Wire v2 frame
  block_seq_table   512B  align 64     64 × u64 per-block sequence slots
  dns_ns_ip / dns_qbuf / peer_staging_buf ...   RFC 1035 stack (src/net/)
  peer_table        1024B align 64     64 × 16B sockaddr_in active peers
  mesh_tx_drops       8B  align 8      non-fatal backpressure counter
```

Consumers (Go/Rust/Python/…) map the same file `O_RDONLY, PROT_READ,
MAP_SHARED` — the kernel enforces the isolation between the Assembly data
plane and business logic; there are no locks to acquire and no file
writes from the reader side. The slab carries no cross-process SeqLock (the
sequence table is private `.bss`), so a 64-byte payload read can tear: use a
stabilized double-read or a checksum/epoch inside the payload when snapshot
consistency matters. Naturally aligned 8-byte fields are safe.

---

## 6. Module Map (24 modules, all with ≤35-line ABI sidecars)

| Path | Role |
|---|---|
| `src/concrete_main.asm` | Boot sequence, epoll registration, `_start` |
| `src/concrete_sync.asm` | Wire v2 RX/TX handlers: validation, SHM commit, dirty-bitmap broadcast |
| `src/concrete_net.asm` | UDP + trigger sockets, epoll loop, dispatch tags |
| `src/concrete_shm.asm` | `/dev/shm` mmap at boot |
| `src/concrete_env.asm` | `CONCRETE_*` env parsing |
| `src/concrete_signals.asm` | `SA_RESTORER` + rt_sigreturn trampoline, graceful shutdown |
| `src/concrete_utils.asm` | `_die`, `_print_dec`, shared helpers |
| `src/concrete_trigger.asm` | Diagnostic Wire v2 producer CLI (separate binary) |
| `src/sync/seq_guard.asm` | CAS LWW commit (pure) |
| `src/sync/seq_clock.asm` | HLC auto-stamp + horizon (Syscall-IO) |
| `src/sync/mesh_relay.asm` | TTL-gated `MSG_DONTWAIT` fan-out |
| `src/sync/mesh_discovery.asm` | DNS/timerfd epoll registration, env wiring |
| `src/sync/mesh_refresh.asm` | Tick TXID + query build + reply parse |
| `src/sync/mesh_selfip.asm` | Zero-packet self-IP verdict |
| `src/sync/mesh_swap.asm` | Filter + compact + publish peer table |
| `src/net/dns_nameserver.asm` | `/etc/resolv.conf` loader (cached) |
| `src/net/dns_name_skip.asm` | Bounded RFC 1035 name walker (leaf) |
| `src/net/dns_mesh_parse.asm` | Multi-A-record extractor + query staging |
| `src/net/dns_qname.asm` | Wire query builder |
| `src/net/resolv_conf.asm` | resolv.conf parser (pure) |
| `src/net/dns_boot.asm`, `dns_udp.asm`, `dns_resolve.asm`, `dns_parse.asm` | Ported la-roca-identity DNS stack |

Build: `make` → static ELF `bin/concrete_core` (~13 KB stripped, ~29 KB with
DWARF debug info) +
`bin/concrete_trigger` (diagnostic Wire v2 producer on `127.0.0.1:8080`, not
the `PORT+1` dirty-bitmap wake-up).
