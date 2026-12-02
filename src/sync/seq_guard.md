# `seq_guard.asm` — ABI Contract

- **Subsystem:** `src/sync` | **Type:** Pure | **Test:** `seq_guard_test.c`
- **Purpose:** Lock-free Last-Write-Wins (LWW) sequence guard. Validates an
  incoming Wire Protocol v2 frame against a per-block 64-bit sequence table
  using an atomic `lock cmpxchg` CAS loop, so delayed, duplicated, or
  out-of-order UDP packets are rejected in registers before any SHM write.

## Interface (System V AMD64 ABI)
- **Inputs:**
  - `RDI`: Pointer to the sequence table (64 qwords, zero-initialized `.bss`).
  - `RSI`: Pointer to the 80-byte Wire Protocol v2 frame (reads `block_id`
    at `[RSI + FRAME_OFF_BLOCK]` and `seq_id` at `[RSI + FRAME_OFF_SEQ]`).
- **Outputs:**
  - `EAX`: `SEQ_GUARD_OK` (0) if `seq_id` was atomically committed;
    `SEQ_GUARD_STALE` (-1) if `seq_id <= table[block_id]`;
    `SEQ_GUARD_ERR_BLOCK` (-2) if `block_id > BLOCK_LAST`.
- **Clobbers:** `EAX, EDX, FLAGS`
- **Preserved:** `RBX, RBP, RSI, RDI, R12-R15`
- **Alignment:** Leaf function; no stack usage, no alignment requirement.

## Globals Exported
- `block_seq_table`: `resq 64` (`align 64`, zero-filled `.bss`), 512 bytes.

## Call Example
```nasm
mov rdi, block_seq_table ; sequence table (.bss)
mov rsi, rx_buffer       ; 80-byte v2 frame
call seq_guard_commit    ; clobbers: EAX, EDX, FLAGS
test eax, eax
jnz .drop_packet         ; stale or out-of-bounds frame
```
