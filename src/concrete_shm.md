# `concrete_shm.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Syscall-IO (boot-time)
- **Purpose:** Creates/truncates the 4096-byte POSIX shared-memory file and
  maps it `MAP_SHARED` for zero-copy block writes (`rep movsb` at
  `block_id << 6`).

## Interface (System V AMD64 ABI)
- **`shm_init()`**
  - Inputs: None (reads `shm_path_ptr` from `concrete_env.asm`).
  - Outputs: `RAX` = 0 on success, negative errno on failure (caller dies).
  - Globals written: `shm_ptr` (mapped slab base, defined in `concrete_main`).
  - Clobbers: `RAX, RCX, RDX, RSI, RDI, R8, R11, FLAGS`.
  - Preserved: `RBX, RBP, R12-R15`.
- **Syscalls:** `open`/`openat` (`O_RDWR|O_CREAT`), `ftruncate` to 4096,
  `mmap(addr=0, 4096, PROT_READ|PROT_WRITE, MAP_SHARED, fd, 0)`, `close`.
- **Failure mode:** any negative syscall return is propagated; boot dies via
  `_die` with a STDERR message (no partial mapping).

## Notes
- The slab is the *only* persistent runtime state; consumers map it
  `O_RDONLY, PROT_READ, MAP_SHARED` (see `examples/consumers/`).
- 4096 bytes = 64 × 64-byte blocks; layout documented in
  `docs/ARCHITECTURE.md` §5.
- Boot-time only: after `shm_init` returns, no SHM syscalls run on the hot
  path (writes are plain stores via `rep movsb`).
