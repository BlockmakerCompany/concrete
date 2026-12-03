# `concrete_env.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Boot-time (Syscall-IO)
- **Purpose:** Parses `CONCRETE_*` environment variables at boot and caches
  runtime configuration into `.bss` globals: port base, SHM path, log level,
  anti-replay horizon and mesh opt-in (`CONCRETE_MESH_HOST`).

## Interface (System V AMD64 ABI)
- **`init_env(rdi=envp)`**
  - Inputs: `RDI` = environment pointer array (`char **envp`).
  - Outputs: None; populates the exported globals below.
  - Clobbers: `RAX, RBX, RCX, RDX, RSI, RDI, R8-R15, FLAGS`.
  - Syscalls: none directly (pure envp scan).
- **`_get_env(rdi=key, rsi=envp)`**
  - Inputs: `RDI` = NUL-terminated key; `RSI` = `envp[]` base.
  - Outputs: `RAX` = pointer to value string or `0` if absent.
  - Clobbers: `RAX, RCX, RDX, RSI, RDI, FLAGS`. Preserved: `RBX, RBP, R12-R15`.
  - Leaf-adjacent: no stack frame, safe under `RSP % 16 == 0` or not.

## Globals Exported
- `addr_local`, `addr_remote`, `addr_dest` — prebuilt `sockaddr_in` for the
  UDP listener (`PORT`), local IPC (`PORT+1`) and legacy loopback target.
- `shm_path_ptr` — SHM file path (`CONCRETE_SHM` or `/dev/shm/concrete.data`).
- `current_log_level` — `CONCRETE_LOG` (0 silent / 1 info / 2 debug).
- `mesh_host_ptr`, `mesh_enabled` — Headless service name + opt-in flag.

## Parsed Variables
`CONCRETE_PORT` (8080), `CONCRETE_SHM`, `CONCRETE_LOG` (1),
`CONCRETE_MAX_SEQ_JUMP` (60000000000), `CONCRETE_MESH_HOST` (unset),
`CONCRETE_DNS_INTERVAL` (5). Empty string ≡ unset for the mesh host.
