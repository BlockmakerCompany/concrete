# `concrete_main.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Process orchestrator (`_start`)
- **Purpose:** Boot sequence owner and global state owner: parses env, maps
  SHM, binds sockets, gates DNS mesh boot, registers epoll descriptors and
  runs the level-triggered `epoll_wait` dispatch loop until SIGTERM.

## Interface (System V AMD64 ABI — process entry)
- **`_start`**
  - Inputs: stack `argc/argv/envp` (kernel ABI).
  - Sequence: `init_env` → `init_signals` → `shm_init` → UDP sockets
    (`net_create_udp` + `net_bind_udp` for PORT and PORT+1) →
    mesh gate: `CONCRETE_MESH_HOST` set → `dns_nameserver_load` (fatal on
    failure) + mesh epoll registration (tags 3/4) →
    fd/tag registration table loop (tags 1/2) → `.epoll_loop`.
  - Outputs: exit `0` on graceful SIGTERM/SIGINT, `1` on fatal boot error
    (message via STDERR `_die`).
  - Clobbers: everything (process lifetime).

## Globals Exported (shared state)
- `shm_ptr` — mapped slab base. `fd_local` (PORT+1 IPC), `fd_remote`
  (PORT UDP), `fd_epoll` — descriptor trio.
- `ep_event`, `ep_events[4]` — epoll event scratch; `rx_buffer`, `tx_buffer`
  — 80-byte frame scratch (`.bss`, align 64).

## Dispatch
- `epoll_data.u64` tags: 1 = DATA_UDP (`sync_handle_remote`), 2 = IPC
  trigger (`sync_handle_local`), 3 = DNS_UDP reply, 4 = DNS_TIMER tick.
- Standalone mode registers exactly tags 1/2 — zero mesh syscalls.
