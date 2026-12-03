# `concrete_trigger.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Standalone binary (`_start`, no libc)
- **Purpose:** Producer CLI that injects a Wire Protocol v2 primary frame
  into the local engine — via the SHM dirty bit (UDP 8081 wake-up) and/or a
  direct UDP datagram — so external state can be written without the mesh.

## Interface (System V AMD64 ABI — process entry)
- **`_start`**
  - Inputs: stack `argc/argv`; usage `concrete_trigger <block_id 0..63> "<message>"`.
  - Behavior: builds the 80-byte frame (`magic CONC`, `ttl=1`,
    `block_id`, `flags=0`, `seq_id=0` → engine auto-stamp, payload padded
    with NULs to 64) and sends it to `127.0.0.1:CONCRETE_PORT` (default 8080).
  - Outputs: process exit code `0` on success, `1` on bad usage or sendto
    failure (STDERR message).
  - Clobbers: everything (process exit).

## Syscalls
- `socket`/`sendto`/`close` (41/44/57) — one datagram, no retries.
- `write` (1) for usage/error messages to STDERR.

## Notes
- `current_log_level` is exported (symbol parity with `concrete_core`) so
  both objects link against the same utils without duplicate definitions.
- Frame layout is byte-compatible with `examples/send_frame.py`; the engine
  treats the frame exactly like any external primary ingress packet
  (guillotine → HLC stamp → CAS commit → mesh fan-out).
- Exit path uses a raw `exit` syscall — no destructors, no atexit.
