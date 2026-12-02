# `seq_clock.asm` — ABI Contract

- **Subsystem:** `src/sync` | **Type:** Syscall-IO | **Test:** N/A (Integration)
- **Purpose:** Local sequence generator for primary ingress frames. Auto-stamps
  `ttl=1, seq_id=0` frames with a strictly monotonic `CLOCK_MONOTONIC`
  nanosecond timestamp (HLC clamp against the block's current sequence) and
  enforces the `CONCRETE_MAX_SEQ_JUMP` anti-replay horizon on explicit
  sequences, so poisoned future stamps cannot freeze a block. Delegates the
  atomic commit to `seq_guard_commit`.

## Interface (System V AMD64 ABI)
- **`seq_clock_init`**
  - Inputs: `RDI` = configured horizon (ns) or `0` for the 60s default.
  - Outputs: None (writes `.bss` `max_seq_jump`). Clobbers: `RDI`. Preserved: all else.
- **`seq_clock_resolve`**
  - Inputs: `RDI` = sequence table (64 qwords); `RSI` = 80-byte v2 frame.
  - Outputs: `EAX` = `SEQ_GUARD_OK` (0, committed), `SEQ_GUARD_STALE` (-1),
    `SEQ_GUARD_ERR_BLOCK` (-2), `SEQ_CLOCK_INVALID` (-3, ttl=0 & seq=0),
    `SEQ_CLOCK_HORIZON` (-4, jump > `max_seq_jump`).
  - Clobbers: `EAX, EDX, ECX, R10, R11, FLAGS` (plus guard's clobbers).
  - Preserved: `RBX, RBP, RSI, RDI, R12-R15`.
  - Alignment: requires `RSP % 16 == 0` before call (makes one external call).
- **Behavior:**
  - `seq_id == 0 && ttl == 1`: stamp `clock_gettime(CLOCK_MONOTONIC)` ns
    in-place at `[frame+8]`; if it is `<= current_seq`, clamp to `current+1`.
  - `seq_id == 0 && ttl != 1`: reject (`SEQ_CLOCK_INVALID`).
  - `seq_id > 0` with `current_seq == 0`: pass through (baseline init).
  - `seq_id > 0` with `current_seq > 0`: reject if `seq <= current` or
    `seq - current > max_seq_jump`; else commit via CAS guard.

## Globals Exported
- `ts_buf` (`resq 2`, `align 16`), `max_seq_jump` (`resq 1`).

## Call Example
```nasm
mov rdi, block_seq_table ; sequence table (.bss)
mov rsi, rx_buffer       ; 80-byte v2 frame
call seq_clock_resolve   ; clobbers: EAX, EDX, ECX, R10, R11, FLAGS
test eax, eax
jnz .drop_packet
```
