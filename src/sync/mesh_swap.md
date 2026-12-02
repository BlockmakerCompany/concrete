# `mesh_swap.asm` — ABI Contract

- **Subsystem:** `src/sync` | **Type:** Syscall-IO | **Test:** N/A (Integration)
- **Purpose:** Hot-swap the active peer table from the discovery staging
  buffer: drop our own address (cached fast-path, else zero-packet candidate
  probe via `mesh_selfip_check`) and loopback targets, compact the survivors
  into `peer_table` and publish the new `peer_count`.

## Interface (System V AMD64 ABI)
- **Inputs:** `EDI` = parsed peer count from `dns_parse_mesh_peers` (0..64).
- **Outputs:** None (void); `peer_table`/`peer_count` updated.
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15` (loop state lives there so the probe
  call is non-destructive).
- **Alignment:** 5 pushes make `RSP % 16 == 0` at helper calls.

## Behavior
- Runs on the single-threaded epoll loop: the swap is atomic for readers.
- Logs `Concrete: MESH peers: <n>` when `CONCRETE_LOG >= 2`.

## Call Example
```nasm
mov edi, eax             ; parsed count from dns_parse_mesh_peers
call mesh_peer_swap      ; clobbers: RAX, RCX, RDX, RSI, RDI, R8-R11
```
