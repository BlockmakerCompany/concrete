# Subsystem: `/src/sync`

## 1. Boundaries & Shared Definitions (`.inc`)
- **Owns:** Lock-free Last-Write-Wins (LWW) ordering for Wire Protocol v2
  frames (per-block 64-bit sequence table, atomic `lock cmpxchg` commit) and
  the runtime mesh plane: timerfd-driven DNS refresh, self-IP filtering and
  the active peer table consumed by the Story 3.1 relay.
- **Anti-Scope:** Never parses application payloads nor performs SHM writes;
  socket helpers here never block (`MSG_DONTWAIT` everywhere).
- **Shared `.inc`:** `../concrete.inc` (`FRAME_*`, `BLOCK_*`, `SEQ_*`,
  `SYS_*`, `TAG_*`, mesh constants).

## 2. Public Entry Points vs. Internal Flow
- **External API:** `seq_guard_commit`, `seq_clock_init` + `seq_clock_resolve`,
  `mesh_discovery_init`, `mesh_timer_tick` + `mesh_dns_reply`,
  `mesh_peer_swap`, plus the `.bss` tables `block_seq_table`/`peer_table`.
- **Internal Call Chain:** epoll tags 3/4 -> `mesh_timer_tick` ->
  `dns_build_query` -> `sendto`; TAG_DNS_UDP -> `mesh_dns_reply` ->
  `dns_parse_mesh_peers` -> `mesh_peer_swap` -> `mesh_selfip_check`.

## 3. Module Registry
| Module (`.asm`) | Type | Test | Signature (`Inputs -> Outputs`) | Exact Behavior & Edge Cases |
|-----------------|------|------|---------------------------------|-----------------------------|
| `seq_guard.asm` | Pure | `seq_guard_test.c` | `(RDI=table, RSI=frame) -> EAX=0\|-1\|-2` | CAS loop accepts strictly fresher seq; `-1` stale/duplicate (`seq <= current`), `-2` `block_id > 63`; exports `block_seq_table` (`resq 64`, `align 64`). |
| `seq_clock.asm` | Syscall-IO | N/A (Integration) | `(RDI=table, RSI=frame) -> EAX=0\|-1\|-2\|-3\|-4` | Auto-stamps `ttl=1,seq=0` via `CLOCK_MONOTONIC` + HLC clamp (`<= current` -> `current+1`); horizon `CONCRETE_MAX_SEQ_JUMP` (default 60s) rejects poisoned future stamps; `-3` ttl=0&seq=0, `-4` jump too big; delegates commit to `seq_guard_commit`. |
| `mesh_discovery.asm` | Orchestration | N/A (Integration) | `(RDI=envp, RSI=epoll_fd) -> EAX=0\|-1` | Boots dns_fd + timerfd (CONCRETE_DNS_INTERVAL, 1ms first fire), resolver sockaddr, self-IP probe delegation, host-length cache; fatal on socket/timerfd/epoll errors. |
| `mesh_refresh.asm` | Syscall-IO | N/A (Integration) | `() -> void` | Tick: drain expiry + getrandom TXID + `dns_build_query` + non-blocking sendto. Reply: recvfrom + parse + delegate swap; -1/timeout keeps the old table. |
| `mesh_selfip.asm` | Syscall-IO | N/A (Integration) | `probe(RDI=resolver_sa) -> EAX=ip\|0`; `check(RDI=entry) -> EAX=1\|0` | Zero-packet connect/getsockname detection; loopback resolver answers are not cached; check caches the first authoritative match; errors return 0 (never -errno). |
| `mesh_swap.asm` | Syscall-IO | N/A (Integration) | `(EDI=count) -> void` | Filters self (cached or probe) + loopback from staging, compacts into `peer_table`, publishes `peer_count`; logs at LOG>=2. |

## 4. Quick Routing ("Which file do I open?")
- **Need to gate a v2 frame by freshness before an SHM write?** -> `seq_guard.md`
- **Need to auto-stamp a primary frame or enforce the poison horizon?** -> `seq_clock.md`
- **Need to boot the DNS refresh plane (sockets, timerfd, tags)?** -> `mesh_discovery.md`
- **Need the tick/reply runtime behavior?** -> `mesh_refresh.md`
- **Need self-IP detection semantics?** -> `mesh_selfip.md`
- **Need the peer table swap rules?** -> `mesh_swap.md`
