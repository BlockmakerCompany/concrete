# `mesh_discovery.asm` — ABI Contract

- **Subsystem:** `src/sync` | **Type:** Orchestration | **Test:** N/A (Integration)
- **Purpose:** Boot the mesh discovery plane: non-blocking CoreDNS UDP socket +
  kernel interval `timerfd` (both registered in the master epoll), resolver
  sockaddr build, self-IP probe delegation and the active peer table.

## Interface (System V AMD64 ABI)
- **Inputs:** `RDI` = `envp[]` base (parses `CONCRETE_DNS_INTERVAL`, default
  5s); `RSI` = master epoll fd.
- **Outputs:** `EAX` = 0 ok, -1 on socket/timerfd/epoll failure.
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** `RSP % 16 == 0` before the call (helper calls inside).

## Globals Exported
- `peer_table` (`resb 1024`, `align 64`), `peer_count` (`resq 1`),
  `dns_fd`, `dns_timer_fd`, `active_txid`, `mesh_host_len`, `mesh_dns_addr`.

## Behavior
- Timer: `TFD_NONBLOCK|TFD_CLOEXEC`, interval `dns_interval_s`, first fire 1ms.
- Failure of the self-IP probe is tolerated (filter falls back to the
  per-candidate probe in `mesh_swap`); socket/timerfd/epoll failures are fatal.

## Call Example
```nasm
lea rdi, [envp]          ; envp[] base
mov rsi, [fd_epoll]      ; master epoll
call mesh_discovery_init ; clobbers: RAX, RCX, RDX, RSI, RDI, R8-R11
test eax, eax
js .fatal
```
