# `mesh_relay.asm` — ABI Contract

- **Subsystem:** `src/sync` | **Type:** Syscall-IO | **Test:** N/A (Integration)
- **Purpose:** TTL-gated fan-out of committed primary frames. Mutates the
  frame's TTL byte 1 -> 0 in place (single-hop loop guard) and transmits the
  exact 80-byte frame to every peer in `peer_table` with non-blocking
  `sys_sendto(MSG_DONTWAIT)`; TX backpressure only bumps `mesh_tx_drops` and
  never stalls the ingestion loop.

## Interface (System V AMD64 ABI)
- **Inputs:** `RSI` = pointer to the 80-byte v2 frame (seq already stamped,
  local commit already done).
- **Outputs:** None (void).
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** syscalls only (kernel destroys RCX/R11); no constraint.

## Globals Exported
- `mesh_tx_drops` (`resq 1`): non-fatal TX drop counter (EAGAIN/ENETUNREACH).

## Behavior
- `ttl == 0`: return immediately — replicas are never re-relayed (no storms).
- `peer_count == 0`: return in 2 instructions (standalone fast path).
- One `sys_sendto(fd_remote, frame, 80, MSG_DONTWAIT, peer[i], 16)` per peer.

## Call Example
```nasm
mov rsi, rx_buffer       ; 80-byte committed frame
call mesh_relay_frame    ; clobbers: RAX, RCX, RDX, RSI, RDI, R8-R11
```
