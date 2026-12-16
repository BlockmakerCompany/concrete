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
- `ep_event`, `ep_events` (16 B each) — epoll event scratch;
  `rx_buffer` (1024 B), `tx_buffer` (80 B) — frame scratch (`.bss`).

## Dispatch
- `epoll_data.u64` tags: 1 = IPC trigger `fd_local` (`sync_handle_local`),
  2 = DATA_UDP `fd_remote` (`sync_handle_remote`), 3 = DNS timer tick,
  4 = DNS UDP reply.
- Standalone mode registers exactly tags 1/2 — zero mesh syscalls.
