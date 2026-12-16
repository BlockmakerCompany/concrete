# CONCRETE_INTEGRATION_AUDIT

**Target:** `blockmaker/concrete` @ commit `ece0624` (Concrete v2.0.0, pure x86_64 NASM)
**Purpose:** Code-verified facts for the La Roca Micro-PubSub v1.6.0 ↔ Concrete bidirectional bridge ADR.
**Method:** Static inspection of `src/`, `src/sync/`, `src/net/`, `tests/`, `scripts/`, plus read-only dynamic probes run through the repository's own harness (`tests/harness.py`) on ports `18097..18099`. No production code was modified; probe scripts live in `/tmp/opencode/`. Every claim below is anchored to file:line; README statements are only reported as *claims*, never as facts.

---

## 1. Executive Summary

| # | Assumption | Verdict | Required Action |
|---|---|---|---|
| A1 | Concrete drops frames whose `Flags` (offset 06, 2B) != `0x0000` | **Invalid** | None needed: `Flags` is never read on RX. Do not expect a drop. |
| A2 | `FLAG_ORIGIN_PUBSUB` (bit 0) can act as an anti-echo guard inside Concrete | **Invalid** | Concrete ignores the field entirely (RX, relay, TX). Echo suppression must live in La Roca (TTL/seq dedupe) or be added to Concrete. |
| A3 | `mesh_relay` preserves `Flags` and `Sequence ID` when forwarding `TTL 1→0` | **Valid** | None. Relay mutates only byte 4 in place and re-sends the same 80-byte buffer. |
| A4 | Both UDP sockets (`CONCRETE_PORT`, `PORT+1`) expect the 80-byte Wire v2 frame | **Invalid** | Only `CONCRETE_PORT` parses frames. `PORT+1` is a content-agnostic wake-up datagram. |
| A5 | `PORT+1` forces `TTL=1` / bypasses `seq_guard` | **Partial** | It ignores the incoming datagram completely, reads the SHM dirty bitmap, and *emits* fresh `TTL=1, seq=0` frames through the same `seq_clock`/`seq_guard`. No input frame is ever guarded. |
| A6 | The local IPC port is independently configurable | **Invalid** | `PORT+1` is hardcoded (`inc rax`). Only `CONCRETE_PORT` exists. Add `CONCRETE_LOCAL_PORT` if separation is needed. |
| A7 | La Roca can keep UDP `:8081` gossip while Concrete uses default `:8080` | **Invalid** | Real bind collision (`127.0.0.1:8081` vs `0.0.0.0:8081`); no `SO_REUSEADDR` in the core. Change one side's port. |
| A8 | Mesh peers may listen on heterogeneous UDP ports | **Invalid** | `peer_table` entries all carry `CONCRETE_PORT`; only `sin_addr` varies. |
| A9 | A local La Roca subscriber on the same IP (`127.0.0.1` or Pod IP) but port `:8082` can receive relays via config/env alone | **Invalid** | Self-filter is IP-only and loopback is always dropped. Needs a new feature (static extra peer / local-sub port). |
| A10 | Concrete notifies a local consumer when a block changes (`eventfd`, unix socket, signal, SHM metadata) | **Invalid** | SHM is passive. Only app→engine notification exists (dirty bitmap + UDP wake on `PORT+1`). |
| A11 | `/dev/shm/concrete.data` is exactly 4096 B = 64 × 64 B with no metadata | **Partial** | Size is exactly 4096 and the seq table is private `.bss`, but legacy offsets `0..15` alias Block 0 (`OFFSET_DIRTY=8` is actively used by the `PORT+1` path). |
| A12 | `block_seq_table` (512 B) lives strictly outside SHM | **Valid** | It is `resq 64` in `.bss` (`align 64`) in `src/sync/seq_guard.asm`. |
| A13 | An external `mmap` reader can observe a torn 64-byte payload | **Valid** | No cross-process seqlock/version exists. Readers must double-read/checksum or Concrete must publish a version page. |
| A14 | La Roca may stamp its own counter (`1,2,3…`) while mesh producers use `seq=0` (ns auto-stamp) | **Invalid** | Mixing breaks LWW: a small counter behind a ns stamp is permanently `STALE`; a ns auto-stamp bypasses the horizon and jumps over counters. |
| A15 | `seq_id=0` from La Roca is auto-stamped | **Partial** | Only with `TTL=1`. `TTL=0 + seq=0` returns `SEQ_CLOCK_INVALID (-3)` and is dropped. |
| A16 | `CONCRETE_MAX_SEQ_JUMP` protects the cluster from mixed clock domains | **Partial** | It only rejects *forward* jumps on *explicit-seq* frames. It neither rejects backward counters nor applies to auto-stamped frames. |

---

## 2. Detailed Code Findings

### 2.0 Wire Protocol v2 layout (shared reference)

`src/concrete.inc:63-72`:

```nasm
; --- Wire Protocol v2 Frame (80 bytes, cache-aligned) ---
%define FRAME_SIZE          80
%define FRAME_MAGIC         0x434E4F43  ; LE dword of wire bytes "CONC"
%define FRAME_OFF_TTL       4           ; 1B: hop flag (0=replica, 1=primary)
%define FRAME_OFF_BLOCK     5           ; 1B: block_id (0..63)
%define FRAME_OFF_FLAGS     6           ; 2B: reserved (0x0000)
%define FRAME_OFF_SEQ       8           ; 8B: 64-bit monotonic sequence id
%define FRAME_OFF_PAYLOAD   16          ; 64B: raw application data
%define TTL_REPLICA         0           ; Internal replica: local SHM write only
%define TTL_PRIMARY         1           ; Primary ingress: eligible for fan-out
```

---

### 2.1 Q1.1 — Ingress Guillotine: is `Flags` checked?

**Answer: No. Bytes `06..07` are never read anywhere in the engine.**

The complete RX validator is `src/concrete_sync.asm:97-124`:

```nasm
sync_handle_remote:
    mov rdi, [fd_remote]
    mov rsi, rx_buffer
    mov rdx, 1024
    call net_recv_udp

    ; VALIDATION 1: exact Wire Protocol v2 frame size
    cmp rax, FRAME_SIZE
    jne .invalid

    ; VALIDATION 2: v2 magic dword ("CONC")
    mov eax, [rx_buffer]
    cmp eax, FRAME_MAGIC
    jne .invalid

    ; VALIDATION 3: TTL hop-flag bound (0=replica, 1=primary, >1 hostile)
    cmp byte [rx_buffer + FRAME_OFF_TTL], TTL_PRIMARY
    ja .invalid
```

The fourth check is the block-id bound inside `seq_guard_commit` (`src/sync/seq_guard.asm:56-59`):

```nasm
    ; Zero-extend block_id and enforce the 0..63 register-level bound
    movzx ebx, byte [rsi + FRAME_OFF_BLOCK]
    cmp ebx, BLOCK_LAST
    ja .reject_bounds
```

A repository-wide search for `FRAME_OFF_FLAGS` finds exactly three references, and **all of them are TX-side writes of zero**:

| File:line | Context |
|---|---|
| `src/concrete.inc:68` | Definition only |
| `src/concrete_sync.asm:52` | `mov word [tx_buffer + FRAME_OFF_FLAGS], 0` (local re-broadcast TX) |
| `src/concrete_trigger.asm:44` | `mov word [tx_buffer + FRAME_OFF_FLAGS], 0` (trigger CLI TX) |

There is no `cmp`, `test`, `movzx`, or `mov` that reads `[rx_buffer + 6]` or `[rsi + 6]`.

**Test suite check (`tests/unit/test_frame_v2_bounds.py:22-27`):** the hostile corpus is size/magic/TTL/block only — there is **no** non-zero-Flags case:

```python
attacks = [
    ("legacy 72-byte frame", b"CONCRETE" + bytes(8) + b"X" * 56),  # 72 bytes
    ("oversized 81-byte frame", build_frame(BLOCK, seq=1) + b"\x00"),
    ("ttl=2 frame", build_frame(BLOCK, seq=2, ttl=2, payload=b"EVIL")),
    ("block_id=64 frame", build_frame(64, seq=3, payload=b"OOB")),
]
```

The harness does support a `flags` parameter (`tests/harness.py:24,32`: `struct.pack("<BBHQ", ttl, block, flags, seq)`), but no test in the repository passes a non-zero value.

**Dynamic confirmation** (`/tmp/opencode/flags_probe.py`, engine on `:18099`):

```text
flags=0x0001 -> block3=b'FLAGS_0001\x00\x00'
flags=0xffff -> block3=b'FLAGS_ffff\x00\x00'
```

Both frames were committed to SHM. `README.md:135` ("Any variation results in an immediate packet drop") and `README.md:142` ("Flags 2 Bytes Reserved (0x0000)") describe intent, not enforced behavior.

**Verdict:** Sending `0x0001` will **not** be dropped. But Concrete also never *acts* on it: it is not an anti-echo guard. A frame relayed back to La Roca still carries the flag; only TTL and La Roca-side sequence dedupe prevent a loop.

---

### 2.2 Q1.2 — Relay Preservation (`mesh_relay`)

**Answer: the exact 80-byte buffer is forwarded; only the TTL byte is mutated.**

`src/sync/mesh_relay.asm:34-63`:

```nasm
mesh_relay_frame:
    push r12

    ; Replicas (ttl=0) terminate here: exactly one hop per mutation, ever
    cmp byte [rsi + FRAME_OFF_TTL], TTL_PRIMARY
    jne .done

    ; Standalone / empty mesh: exit without touching the TX path
    mov r12, [peer_count]
    test r12, r12
    jz .done

    ; Mutate TTL 1 -> 0 in place so every peer receives a replica frame
    mov byte [rsi + FRAME_OFF_TTL], TTL_REPLICA
    mov r8, peer_table

.relay_loop:
    mov rax, SYS_SENDTO
    mov rdi, [fd_remote]                ; send from the bound ingestion socket
    mov edx, FRAME_SIZE
    mov r10d, MSG_DONTWAIT              ; backpressure returns EAGAIN, never sleeps
    mov r9d, 16                         ; sizeof(struct sockaddr_in)
    syscall
```

- The frame pointer is `RSI`; `sendto(fd, buf=RSI, len=80, MSG_DONTWAIT, peer, 16)` sends the whole buffer.
- The only store into the frame in this module is `mov byte [rsi + FRAME_OFF_TTL], TTL_REPLICA` (line 47). There is no write to offsets 6–7 or 8–15.
- `Sequence ID` is already final before relay: `src/concrete_sync.asm:54-71` zeroes it, and `seq_clock_resolve` stamps it **in place** (`src/sync/seq_clock.asm:103-106`: `mov [rsi + FRAME_OFF_SEQ], rdx`) before `mesh_relay_frame` is called (`src/concrete_sync.asm:76-77` and `138-139`).
- The TTL mutation happens **before** the send loop, so every peer receives `TTL=0` with identical Flags and Seq.

`tests/unit/test_mesh_relay_ttl.py:62-89` asserts convergence of a primary frame and non-re-relay of replicas through real Docker mesh nodes, but does not inspect Flags bytes.

**Verdict:** Valid. Flags `06..07` and Seq `08..15` survive relay byte-for-byte; TTL is the only mutated byte.

---

### 2.3 Q2.1 — Dual UDP sockets: behavioral difference in the epoll loop

**Setup.** `src/concrete_main.asm:27-32` fixes the pairing:

```nasm
    ; {fd-variable pointer, dispatch tag} pairs for epoll registration
    align 8
    sock_table dq fd_local, TAG_LOCAL, fd_remote, TAG_REMOTE
    sock_table_end equ $ - sock_table
    bind_table dq addr_local, fd_local, addr_remote, fd_remote
    bind_table_end equ $ - bind_table
```

Tags (`src/concrete.inc:35-38`):

```nasm
%define TAG_LOCAL       1       ; fd_local: IPC trigger wake-ups
%define TAG_REMOTE      2       ; fd_remote: cluster ingestion (hot path)
```

Addresses (`src/concrete_env.asm:76-100`): `addr_remote` = `0.0.0.0:CONCRETE_PORT` (lines 83-86), `addr_local` = `127.0.0.1:CONCRETE_PORT+1` (lines 97-100). Dispatch (`src/concrete_main.asm:122-137`) routes tag 1 → `sync_handle_local`, tag 2 → `sync_handle_remote`.

| Aspect | `CONCRETE_PORT` (`fd_remote`, tag 2) | `CONCRETE_PORT+1` (`fd_local`, tag 1) |
|---|---|---|
| Bind address | `0.0.0.0` | `127.0.0.1` only |
| Datagram expected | exactly 80 B Wire v2 (`cmp rax, FRAME_SIZE`) | **any** size ≤ 1024 B; content discarded |
| Magic/TTL/block checks | Yes | None (no frame is parsed) |
| `seq_guard` on input | Yes | N/A — no input sequence |
| SHM effect | writes `block<<6` after CAS | reads/clears dirty bitmap at SHM offset 8, then re-broadcasts dirty blocks |
| Emitted TTL | incoming 0/1 preserved for local write | always `TTL_PRIMARY (1)` for each dirty block |
| Relay | `ttl=1` frames fan out | every rebuilt frame fans out |

The local handler `src/concrete_sync.asm:28-91` proves the datagram is a pure wake-up: `net_recv_udp` reads up to 1024 bytes into `rx_buffer` (lines 30-33) and the buffer is never inspected; the handler immediately reads `[shm_ptr + OFFSET_DIRTY]` (lines 36-37), and for every set bit builds a fresh frame with `TTL_PRIMARY`, `FLAGS=0`, `SEQ=0` (lines 49-55), copies the SHM payload (lines 57-65), and calls `seq_clock_resolve` + `mesh_relay_frame` (lines 69-77).

**Dynamic confirmation:** arbitrary garbage (`b"NOT-A-WIRE-V2-FRAME"`, `b"X"*5`) sent to `PORT+1` changed SHM by **false** (dirty bitmap was zero) and did not crash the engine.

**Documentation drift (code is authoritative):** `src/concrete.inc:35-38` says tag 1 = local, tag 2 = remote, matching `concrete_main.asm`. `docs/ARCHITECTURE.md:133-136`, `src/concrete_main.md:26-27` and `src/concrete_sync.md:9,14` claim the reverse (tag 1 = DATA_UDP/RX, tag 2 = trigger). Also `src/concrete_trigger.md:4` claims the trigger uses the 8081 dirty-bit wake-up, but `src/concrete_trigger.asm:13-17` hardcodes `127.0.0.1:8080` and never touches the dirty bitmap.

**Verdict:** Only `CONCRETE_PORT` speaks Wire Protocol v2. `PORT+1` is an unauthenticated, content-agnostic "re-broadcast all dirty blocks" trigger. It does not force TTL on an incoming packet (there is no incoming packet semantics); it emits TTL=1 frames.

---

### 2.4 Q2.2 — Port collision risk

`CONCRETE_PORT` is the **only** port variable. `src/concrete_env.asm:64-100`:

```nasm
    ; 3. Search for CONCRETE_PORT
    mov rdi, env_port_key
    mov rsi, r9
    call _get_env
    test rax, rax
    jz .default_port
    mov rsi, rax
    call _atoi
    jmp .apply_port
.default_port:
    mov rax, 8080

.apply_port:
    ; RAX contains the base port (e.g., 8080) in Little Endian format

    ; 1. Configure Remote and Destination ports (Cluster)
    mov rcx, rax                    ; Make a copy of the base port
    xchg cl, ch                     ; Convert to Network Byte Order (Big Endian)
    ...
    ; 2. Configure Local port (Base port + 1)
    inc rax                         ; RAX is now 8081
    xchg al, ah                     ; Convert to Network Byte Order (Big Endian)
```

- `PORT+1` is **hardcoded** (`inc rax`); there is no environment variable for it (`src/concrete_env.asm:12-18` lists every `CONCRETE_*` key).
- No `SO_REUSEADDR`/`SO_REUSEPORT` is set on either core socket. The only `setsockopt` in the tree is `SO_RCVTIMEO` on the transient DNS resolver socket (`src/net/dns_udp.asm:78-84`).
- Bind results are **not checked** in `src/concrete_main.asm:64-75` (`call net_bind_udp` is followed directly by the next loop iteration), so an `EADDRINUSE` leaves the fd unbound but still registered in epoll.
- Arithmetic caveat: `inc rax` + `xchg al, ah` is only correct for ports whose low byte is not `0xFF` and `port <= 65534`. It is correct for `8080 → 8081`.

**Verdict:** If La Roca binds UDP `:8081` (even on `0.0.0.0` while Concrete binds `127.0.0.1:8081`), one of the two binds fails. Since Concrete ignores the failure, the symptom is silent: no local trigger traffic, while La Roca may fail loudly. Pick a base port that does not collide (e.g. `CONCRETE_PORT=9000` → local `9001`) or move La Roca's gossip port.

---

### 2.5 Q3.1 — Peer table and port rigidity

**Answer: all peers share `CONCRETE_PORT`; entries are IPv4 `sockaddr_in` and only `sin_addr` varies.**

`src/sync/mesh_discovery.asm:27-30`:

```nasm
section .bss
alignb 64
peer_table:      resb 1024  ; 64 x 16-byte sockaddr_in active peer targets
peer_count:      resq 1     ; active replica count (single-writer epoll loop)
```

The DNS reply path passes the **ingestion port** into the parser (`src/sync/mesh_refresh.asm:108-111`):

```nasm
    mov rdi, dns_rx_buf
    movzx edx, word [active_txid]       ; TXID we sent this cycle
    mov rcx, peer_staging_buf
    movzx r8d, word [addr_remote + 2]   ; CONCRETE_PORT big-endian
    call dns_parse_mesh_peers
```

The parser writes that same port into every A record (`src/net/dns_mesh_parse.asm:108-116`):

```nasm
    mov rdx, r12
    shl rdx, 4                      ; peer_index * sizeof(sockaddr_in)
    mov word [rbx + rdx], AF_INET_WIRE
    mov [rbx + rdx + 2], r15w       ; sin_port (big-endian)
    mov [rbx + rdx + 4], eax        ; sin_addr
    mov qword [rbx + rdx + 8], 0    ; sin_zero
    inc r12d
```

`mesh_peer_swap` compacts 16-byte entries verbatim (`src/sync/mesh_swap.asm:74-80`), and `mesh_relay` walks them in 16-byte strides (`src/sync/mesh_relay.asm:48,61`). There is no per-entry port override, no IPv6 (`AF_INET` only), and no static target list.

**Verdict:** Assumption of a uniform UDP port holds. A bridge peer must listen on `CONCRETE_PORT` to receive relay traffic.

---

### 2.6 Q3.2 — Self-IP filtering and local subscriber feasibility

`mesh_peer_swap` drops candidates by **IP only**, then drops loopback (`src/sync/mesh_swap.asm:52-73`):

```nasm
.filter_loop:
    cmp r14d, r13d
    jae .swap_done
    mov eax, r14d
    shl eax, 4                  ; src offset (16-byte entries)
    lea rbx, [rbp + rax]        ; entry pointer (survives helper calls)
    mov r8d, [rbx + 4]          ; candidate sin_addr
    mov r9d, [self_ip_be]
    test r9d, r9d
    jz .probe_check             ; no cached self IP yet: probe the candidate
    cmp r8d, r9d
    je .skip_peer
    jmp .check_loopback
...
.check_loopback:
    cmp r8d, LOOPBACK_BE
    je .skip_peer
```

The authoritative probe also compares only IPs (`src/sync/mesh_selfip.asm:79-96` and `125-129`):

```nasm
mesh_selfip_check:
    ; Snapshot the candidate into chk_addr before any register is destroyed
    mov word [chk_addr], AF_INET
    mov ax, [rdi + 2]                       ; candidate sin_port (network)
    mov [chk_addr + 2], ax
    mov eax, [rdi + 4]                      ; candidate sin_addr
    mov r10d, eax
...
    mov eax, [chk_out + 4]                  ; local endpoint for this route
    cmp eax, r10d
    jne .close_zero                         ; another node: keep the candidate
```

`sin_port` is copied into the connect target but never compared. Consequently:

- La Roca at `127.0.0.1:8082` → dropped by the loopback filter.
- La Roca at the same Pod IP `:8082` → dropped as "self".
- La Roca at a **distinct** IP listening on `CONCRETE_PORT` and present as an `A` record of `CONCRETE_MESH_HOST` → **can receive relayed frames today** with zero Concrete changes (it simply looks like another node).
- Any other port/target combination → **not possible via config**. The only knobs are `CONCRETE_PORT`, `CONCRETE_MESH_HOST`, `CONCRETE_DNS_INTERVAL`, `CONCRETE_SHM`, `CONCRETE_LOG`, `CONCRETE_MAX_SEQ_JUMP` (`src/concrete_env.asm:12-18`).

**Verdict:** IP-only self filtering + uniform port means a same-IP or loopback subscriber is unreachable. A new feature (`CONCRETE_LOCAL_SUB_PORT` or `CONCRETE_EXTRA_PEERS=ip:port`) is required for the intended State-to-Stream ingress.

---

### 2.7 Q3.3 — Alternative local notification on block change

**Answer: none. The SHM slab is passive memory; the only local IPC is app→engine.**

- No `eventfd`, `inotify`, `signalfd`, `memfd`, unix socket or futex anywhere in `src/` (repo-wide grep; the only `futex` mention is documentation in `docs/ARCHITECTURE.md:16` and `ROADMAP.md:44`).
- Signals are shutdown-only: `SIGTERM`/`SIGINT` registered in `src/concrete_signals.asm:27-48`, handler exits the process (`63-72`).
- The engine only touches SHM through `shm_ptr`: `src/concrete_sync.asm:36` (read dirty bitmap), `86` (clear dirty bitmap), `128-129` (payload write). It never signals a consumer.
- Shipped consumers poll: `examples/consumers/python/reader.py:75-82` sleeps and compares all 64 blocks.
- The dirty bitmap is a **producer** mechanism: an application sets bits at SHM offset 8, then pokes UDP `PORT+1`; the engine scans and clears them. Nothing sets a bit on a remote write.

**Verdict:** La Roca would have to poll (4 KB every interval), or Concrete must grow a notification/version facility.

---

### 2.8 Q4.1 — Exact SHM geometry

**Size.** `SHM_SIZE = 4096` (`src/concrete.inc:47`), truncated and mapped at boot (`src/concrete_main.asm:59-62` → `src/concrete_shm.asm:27-55`):

```nasm
    mov rax, SYS_FTRUNCATE  ; syscall 77
    mov rdi, rbx            ; fd
    mov rsi, r13            ; size
    syscall
...
    mov rax, SYS_MMAP       ; syscall 9
    xor rdi, rdi            ; addr = 0 (kernel decides)
    mov rsi, r13            ; size
    mov rdx, 3              ; PROT_READ | PROT_WRITE
    mov r10, 1              ; MAP_SHARED
    mov r8, rbx             ; fd
    xor r9, r9              ; offset = 0
```

The mapping is exactly 4096 B = `64 blocks × 64 B` (`src/concrete.inc:58-61`: `BLOCK_SIZE 64`, `BLOCK_COUNT 64`, `BLOCK_SHIFT 6`). `scripts/setup_shm.sh:5-6,24` uses the same 4096.

**Sequence table is private.** `src/sync/seq_guard.asm:41-45`:

```nasm
section .bss
    ; 64 blocks x 8 bytes = 512 bytes (exactly 8 cache lines). The kernel
    ; zero-fills .bss, so a fresh boot starts every block at sequence 0.
    alignb 64
block_seq_table resq BLOCK_COUNT
```

`nm -n bin/concrete_core` confirms it at `0x404780` in `.bss` (not in the mmap'd file). There is no header, footer, or sequence table in the SHM file.

**Caveat: Block 0 aliases a legacy 16-byte coordination prefix.** `src/concrete.inc:55-61`:

```nasm
; --- Shared Memory Offsets ---
%define OFFSET_SEM      0       ; 4 bytes
%define OFFSET_DIRTY    8       ; 8 bytes (64 bits for 64 blocks)
%define BLOCK_SIZE      64      ; Each block is 64 bytes long
```

`OFFSET_SEM` is dead (no code reference), but `OFFSET_DIRTY` is live in the `PORT+1` path (`src/concrete_sync.asm:36-37,84-87`):

```nasm
    mov r12, [abs shm_ptr]
    mov rbx, [r12 + OFFSET_DIRTY]
...
.clear_and_exit:
    ; Reset the bitmap globally
    mov qword [r12 + OFFSET_DIRTY], 0
    mfence
```

**Dynamic confirmation** (`/tmp/opencode/shm_alias_probe.py`):

```text
block0 after RX write:   b'0123456789ABCDEF'
block0 after dirty set:  b'01234567\x01\x00\x00\x00\x00\x00\x00\x00'
block0 after PORT+1:     b'01234567\x00\x00\x00\x00\x00\x00\x00\x00'
```

Writing the dirty bitmap overwrote Block 0 payload bytes 8–15; the engine then zeroed them. So Block 0 is *not* a clean payload slot whenever the local trigger path is used, and any remote write to Block 0 clobbers the dirty bitmap.

**Verdict:** 4096 B, 64 slots, no embedded sequence table — but the first 16 bytes are a shared legacy control prefix overlapping Block 0. Reserve Block 0 for the integration (or relocate the bitmap in a future change).

---

### 2.9 Q4.2 — Write atomicity and torn-read window

**Writer instructions** (`src/concrete_sync.asm:125-134`):

```nasm
    ; COMMIT: copy 64-byte payload into SHM slot (block_id * 64)
    movzx ecx, byte [rx_buffer + FRAME_OFF_BLOCK]
    shl rcx, BLOCK_SHIFT
    mov rdi, [shm_ptr]
    add rdi, rcx
    mov rsi, rx_buffer + FRAME_OFF_PAYLOAD
    mov rcx, BLOCK_SIZE
    cld
    rep movsb
    mfence
```

The local TX path uses the mirror copy `rep movsb` SHM→`tx_buffer` (`src/concrete_sync.asm:57-65`).

**No cross-process seqlock.** `block_seq_table` is per-process `.bss`; the external reader mapping the file cannot see it. Worse, the CAS commits the sequence **before** the payload copy (`seq_guard_commit` is called at `src/concrete_sync.asm:121`, copy at `125-134`), so even a reader with access to the table would observe "new sequence, old payload" inside the window. The `mfence` orders the writer's own stores; it does not make the copy atomic or visible to the reader as a unit.

**Alignment guarantees:**
- Destination: `mmap` is page-aligned and offset is `block_id << 6` → every 64-byte payload slot is 64-byte aligned (one cache line).
- Source: `rx_buffer` is at `0x404280` (64-aligned per `nm`; `.bss` has `sh_addralign 64` per `readelf`), so `rx_buffer+16` is 16-byte aligned.
- x86 guarantees atomicity only for naturally aligned stores up to 8 bytes (16 bytes with SSE). `rep movsb` of 64 bytes is **not** architecturally atomic; an external reader can see a mix of old and new bytes. There is no reader-side lock, version counter, or double-buffer.

**Verdict:** Torn reads are possible. A concurrent `PROT_READ, MAP_SHARED` consumer must validate (read twice, checksum, or an application-level epoch/generation inside the 64-byte payload). A version/seq page in a second SHM page would be the minimal engine-side fix.

---

### 2.10 Q5.1 — `seq_guard` / `seq_clock` interaction when mixing counters and ns stamps

`seq_clock_resolve` (`src/sync/seq_clock.asm:70-143`) has two distinct paths.

**Auto-stamp (`seq_id == 0`), lines 70-107:**

```nasm
    mov rdx, [rsi + FRAME_OFF_SEQ]
    test rdx, rdx
    jnz .validate_horizon

    ; Auto-stamp mode is only legal for primary (ttl == 1) frames
    cmp byte [rsi + FRAME_OFF_TTL], TTL_PRIMARY
    jne .reject_invalid
...
    mov rdx, [abs ts_buf]
    imul rdx, rdx, NSEC_PER_SEC
    add rdx, [abs ts_buf + 8]

    ; Hybrid Logical Clock clamp: never regress against our own block state
    movzx ecx, byte [rsi + FRAME_OFF_BLOCK]
    mov r10, [rdi + rcx*8]
    cmp rdx, r10
    ja .write_stamp
    lea rdx, [r10 + 1]
```

Note: after the clamp it jumps straight to `.commit` (line 107). **The horizon check is not applied on the auto-stamp path.**

**Explicit sequence, lines 109-124:**

```nasm
.validate_horizon:
    ; current == 0 is a fresh block: any explicit sequence sets the baseline
    movzx ecx, byte [rsi + FRAME_OFF_BLOCK]
    mov r10, [rdi + rcx*8]
    test r10, r10
    jz .commit

    ; Reject incoming <= current early (the CAS guard would too)
    mov rax, rdx
    sub rax, r10
    jbe .reject_stale

    ; Poison/future-skew guillotine: delta beyond the horizon is dropped
    mov r11, [abs max_seq_jump]
    cmp rax, r11
    ja .reject_horizon
```

`max_seq_jump` defaults to `DEFAULT_MAX_SEQ_JUMP = 60000000000` (`src/concrete.inc:82`), configurable via `CONCRETE_MAX_SEQ_JUMP` (`src/concrete_env.asm:102-114`). The final CAS is `src/sync/seq_guard.asm:64-73`:

```nasm
.cas_retry:
    ; Snapshot the current sequence; RAX is also the cmpxchg comparand
    mov rax, [rdi + rbx*8]
    cmp rdx, rax
    jbe .reject_stale               ; incoming <= current: delayed/duplicate
    lock cmpxchg [rdi + rbx*8], rdx
    jnz .cas_retry
```

**Consequences of mixing a raw counter with `CLOCK_MONOTONIC` ns producers:**

| Scenario | Result |
|---|---|
| Mesh auto-stamp first (`current ≈ 10^15`), then La Roca counter `1,2,3…` | `incoming - current` underflows → `jbe .reject_stale` → **permanently dropped** until the counter exceeds `10^15` |
| La Roca counter first (`current = 3`), then mesh auto-stamp (`now ≈ 10^15`) | Auto path has no horizon → commits `10^15`; the counter is then permanently stale |
| Counter ahead of current by more than 60 s (e.g. `current=5e9`, counter `1e11`) | `ja .reject_horizon` → **guillotined** (`SEQ_CLOCK_HORIZON -4`) |
| Counter behind current | `SEQ_GUARD_STALE -1` (not the horizon) |
| `seq=0, ttl=0` | `SEQ_CLOCK_INVALID -3` (`src/sync/seq_clock.asm:77-78`) |

**Dynamic confirmation** (`/tmp/opencode/seq_probe.py`, engine on `:18098`):

```text
A (auto then counter 100): b'AUTO_FIRST\x00\x00'          # counter rejected
B (counter then auto):     b'AUTO_AFTER\x00\x00'          # auto wins, no horizon
C (5 then 5+60e9+1):        b'BASE_5\x00\x00\x00\x00\x00\x00\x00\x00'  # horizon drop
C (5 then 5+60e9):          b'AT_HORIZON\x00\x00\x00\x00'             # boundary accepted
D (ttl=0 seq=0):           b'\x00\x00\x00\x00\x00\x00\x00\x00\x00'    # invalid drop
```

These match the repository tests: `tests/unit/test_poison_horizon.py:21-48`, `tests/unit/test_auto_stamp.py:48-60` (HLC forward clamp), `tests/unit/test_seq_ordering.py:19-37` (stale/duplicate rejection).

**Additional caveat:** auto-stamped sequences are `CLOCK_MONOTONIC` nanoseconds **since each host's boot**. Different hosts have different monotonic epochs, so cross-node LWW is only approximate; the HLC clamp makes each node monotonic, never globally comparable.

**Verdict:** Do not mix domains. Either La Roca always sends `seq=0, ttl=1` (engine stamps ns), or every producer in the mesh uses one shared, strictly-increasing domain (e.g. La Roca sends ns too). Raw `1,2,3…` counters are incompatible with auto-stamped peers.

---

## 3. Recommended Integration Contract

### 3.1 Works out-of-the-box (zero Concrete changes)

1. **Ingress La Roca → Concrete:** 80-byte Wire v2 frames to `CONCRETE_PORT` (`ttl=1`, `block_id 0..63`, `seq_id=0` for auto-stamp, `Flags` ignored but keep `0x0000` for forward compatibility). `ttl=0` frames are applied locally and never relayed.
2. **Egress Concrete → La Roca (read path):** `open("/dev/shm/concrete.data", O_RDONLY)` + `mmap(4096, PROT_READ, MAP_SHARED)`; the file is opened with mode `0666` (subject to umask, `src/concrete_shm.asm:31`) and survives the engine closing its fd. Avoid Block 0 while the dirty-bitmap path is in use.
3. **Egress Concrete → La Roca (relay path):** if La Roca has a **distinct IP**, listens on `CONCRETE_PORT`, and is published as an `A` record of `CONCRETE_MESH_HOST`, it receives every relayed frame (`TTL=0`, original `Flags`/`Sequence ID` preserved) with no changes. It will receive *all* relayed traffic, not a filtered subset.
4. **Loop prevention:** rely on Concrete's TTL (one hop) and La Roca's own `seq` dedupe. `Flags` provides no protection inside Concrete.

### 3.2 Minimal backwards-compatible changes for a clean bidirectional bridge

| Change | Why (code fact) | Backwards compatibility |
|---|---|---|
| `CONCRETE_LOCAL_PORT` env (default remains `CONCRETE_PORT+1`) | `src/concrete_env.asm:93-100` hardcodes `inc rax`; collides with La Roca `:8081` | Default unchanged; new var only overrides |
| `CONCRETE_EXTRA_PEERS=ip:port,…` (static targets appended to `peer_table`, exempt from the IP-only self filter) | `mesh_swap.asm:58-73` drops same-IP/loopback; `peer_table` only comes from DNS A records | Empty default = current behavior |
| Honor a relay-control flag, e.g. `FLAG_NO_RELAY=0x0001` checked in `mesh_relay_frame` | `Flags` are currently ignored (`src/sync/mesh_relay.asm:34-63`) | Existing frames use `0x0000`; no behavior change |
| Publish a per-block version/sequence page (second SHM page or a header page) **after** the payload copy | No cross-process seqlock; CAS precedes the `rep movsb` (`src/concrete_sync.asm:121-134`) | Readers of the first 4096 B are unaffected; old readers keep working (torn reads remain only for them) |
| Optional `eventfd`/unix-datagram notification on committed block change | `src/concrete_sync.asm` has no consumer notification; consumers poll (`reader.py:75-82`) | Opt-in fd; default none |
| Relocate or reserve `OFFSET_DIRTY` (e.g. reserve Block 0, or move the bitmap to the version page) | Block 0 payload aliases SHM offset 8 (`src/concrete.inc:56-57`, `src/concrete_sync.asm:36-37,86`) | Document Block 0 reserved first; env-gated relocation later |
| Document/require one sequence domain | Horizon applies only to explicit seq; auto path bypasses it (`seq_clock.asm:70-124`) | No code change required, but producers must comply |

### 3.3 Non-negotiable facts for the ADR

- `Flags` is dead space on RX today: it neither drops nor marks origin.
- `PORT+1` is not a second wire endpoint; it is an unauthenticated re-broadcast trigger reading a bitmap that aliases Block 0.
- Mesh targets are `IPv4:CONCRETE_PORT` only; a same-IP/different-port subscriber is filtered as "self".
- The SHM slab has no sequence table and no reader-visible version; torn 64-byte reads are possible.
- `seq_id` domains must not be mixed; `CONCRETE_MAX_SEQ_JUMP` is a forward-jump guard for explicit sequences only.
