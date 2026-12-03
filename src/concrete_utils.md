# `concrete_utils.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Shared helpers
- **Purpose:** Cross-module utility routines shared by the core and the
  trigger binary: decimal printing, fatal-error exit, frame helpers.

## Interface (System V AMD64 ABI)
- **`_print_dec(rdi=value)`**
  - Inputs: `RDI` = unsigned 64-bit integer.
  - Outputs: None (writes ASCII decimal to STDOUT via `sys_write`).
  - Clobbers: `RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11, FLAGS`.
  - Preserved: `RBX, RBP, R12-R15`. Stack-aligned callee (uses frame).
- **`_die(rsi=msg*, rdx=len)`**
  - Inputs: `RSI` = message pointer; `RDX` = message length.
  - Behavior: `sys_write` to STDERR then `sys_exit(1)`. **No return.**
  - Clobbers: all registers (terminates the process).

## Globals Defined
- Decimal conversion scratch in `.bss` (fixed 20-byte buffer, no heap).

## Notes
- Both helpers are hot-path-safe in the cold sense only: `_print_dec` is
  used at boot (`Concrete: MESH peers: <n>` debug line) and `_die` on
  fatal boot errors — neither runs per packet.
- Log line assembly (`current_log_level` gating) happens at call sites;
  these routines are unconditional writers.
- No reentrancy requirements: single-threaded engine, boot/crash contexts.
