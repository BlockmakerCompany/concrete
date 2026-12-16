# `concrete_sync.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Orchestrator (calls sync/* modules)
- **Purpose:** Wire Protocol v2 RX/TX routers. Validates incoming 80-byte
  frames in registers (size/magic/ttl/block), funnels them through
  `seq_clock_resolve` → `seq_guard_commit` (CAS LWW) → SHM write, then hands
  committed primary frames to `mesh_relay_frame` for fan-out.

## Interface (System V AMD64 ABI)
- **`sync_handle_remote(rdi=bytes, rsi=src*)`** — RX path (tag 2: `fd_remote`).
  - Inputs: `RDI` = datagram length; `RSI` = `rx_buffer` (80-byte frame).
  - Output: `RAX` = 0 (applied) or negative (dropped: -1 size/magic/bounds,
    guard returns -1/-2/-3/-4). Caller returns to the epoll loop.
  - Clobbers: `RAX, RBX, RCX, RDX, RSI, RDI, R8-R15, FLAGS`.
- **`sync_handle_local()`** — TX path (dirty-bitmap broadcast, tag 1:
  `fd_local` wake-up on `127.0.0.1:PORT+1`). Builds ttl=1/seq_id=0 v2
  frames from dirty blocks, stamps them via the HLC, commits locally and
  relays to the mesh.
  - Inputs: None. Outputs: None. Same clobber set as above.

## Data Flow
1. Register guillotine: `len == 80`, magic `0x434E4F43`, `ttl <= 1`,
   `block_id <= 63` — zero memory writes on rejection. `Flags` is reserved
   and not validated; relay preserves it verbatim.
2. `seq_clock_resolve(table, frame)` — auto-stamp / horizon (see sidecar).
3. On `SEQ_GUARD_OK`: `rep movsb` 64 B payload → `shm_ptr + block<<6`.
4. `mesh_relay_frame(frame)` — ttl 1→0 in place + `MSG_DONTWAIT` fan-out
   (no-op when `peer_count == 0` or ttl already 0).

## Notes
- Single-threaded: no locking beyond `lock cmpxchg` inside the guard.
- The legacy 8081 trigger path reuses the same stamping so producers
  (`concrete_trigger`) work unmodified across both entrypoints.
