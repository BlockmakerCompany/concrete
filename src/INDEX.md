# Subsystem Router: `/src`

## Directory Topology
| Directory | Responsibility | Status |
|-----------|----------------|--------|
| `src/net/` | Boot-time DNS service discovery (ported from la-roca-identity). Boot phase only; never on the epoll hot path. | Ported (Epic 2 wiring pending) |
| `src/sync/` | LWW ordering: Wire Protocol v2 sequence guard, per-block CAS table. | Active (Story 1.1) |
| `src/*.asm` (top level) | Engine entry point, environment, sockets, SHM, sync handlers, signals, utils, trigger tool. v1.0.0 baseline modules. | Active |

## Shared Definitions
- `src/concrete.inc` — engine syscalls, Wire Protocol v2 frame layout, block
  geometry, seq guard return codes.
- `src/config.inc` — shared syscall/ABI constants for `src/net` modules
  (la-roca-identity parity).

## Top-Level Module Registry (baseline v1.0.0)
| Module | Role |
|--------|------|
| `concrete_main.asm` | `_start`, resource init, master `epoll` loop + dispatcher. |
| `concrete_env.asm` | `CONCRETE_PORT` / `CONCRETE_SHM` / `CONCRETE_LOG` parsing, sockaddr setup. |
| `concrete_signals.asm` | SIGTERM/SIGINT graceful shutdown (`SA_RESTORER` trampoline). |
| `concrete_net.asm` | UDP socket create/bind/send/recv wrappers. |
| `concrete_shm.asm` | `/dev/shm/concrete.data` create/ftruncate/mmap. |
| `concrete_sync.asm` | RX: v2 validation + `seq_guard_commit` + SHM commit. TX: dirty-bitmap broadcast as v2 primary frames. |
| `concrete_utils.asm` | Logging levels, `_print_str`, `_atoi`. |
| `concrete_trigger.asm` | CLI producer emitting 80-byte v2 frames (`ttl=1`, `seq=0`). |

## Quick Routing ("Which directory do I open?")
- **Frame ordering / stale packet rejection?** -> `src/sync/`
- **DNS peer discovery?** -> `src/net/` (Epic 2)
- **Ingestion loop, sockets, SHM, logging?** -> top-level baseline modules.
