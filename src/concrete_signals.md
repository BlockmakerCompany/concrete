# `concrete_signals.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Syscall-IO (boot + signal context)
- **Purpose:** Registers SIGTERM/SIGINT handlers for graceful shutdown.
  Sets `SA_RESTORER` with an `rt_sigreturn` trampoline — without it the
  kernel trampoline is NULL and signal delivery ends in SIGSEGV (exit 139).

## Interface (System V AMD64 ABI)
- **`init_signals()`**
  - Inputs: None. Outputs: `RAX` = 0 or negative errno (`rt_sigaction`).
  - Clobbers: `RAX, RCX, RDX, RSI, RDI, R8, R10, R11, FLAGS`.
  - Preserved: `RBX, RBP, R12-R15`.
- **`sig_restorer`** — trampoline the kernel jumps to on handler return;
  executes `rt_sigreturn` (syscall 15). Never called from user code.
- **`sig_handler(rdi=sig, rsi=info*, rdx=ucontext*)`** — kernel ABI (not
  SysV): sets the shutdown flag (atomic `lock or`) so the main loop exits
  cleanly; does not touch the signal stack beyond that.

## Syscalls
- `rt_sigaction` (13) with `SA_RESTORER (0x04000000)` flag and the
  trampoline address in the 8th restorer slot of `struct kernel_sigaction`.
- `rt_sigreturn` (15) — invoked only by the kernel via `sig_restorer`.

## Notes
- Signal-safe: the handler only flips an atomic flag; all real teardown
  (close, unmap, exit 0) happens on the main thread after `epoll_wait`
  wakes up.
- Boot-time registration only; zero cost on the packet hot path.
