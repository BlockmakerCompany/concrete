# Subsystem: `/src/sync`

## 1. Boundaries & Shared Definitions (`.inc`)
- **Owns:** Lock-free Last-Write-Wins (LWW) ordering for Wire Protocol v2
  frames: per-block 64-bit sequence table, atomic `lock cmpxchg` commit guard,
  and (future) auto-stamping + mesh relay helpers.
- **Anti-Scope:** Never performs syscalls, socket I/O, or SHM writes; consumes
  frames prepared by the caller and only mutates its own sequence table.
- **Shared `.inc`:** `../concrete.inc` (`FRAME_*`, `BLOCK_*`, `SEQ_GUARD_*`).

## 2. Public Entry Points vs. Internal Flow
- **External API:** `seq_guard_commit`, `seq_clock_init` + `seq_clock_resolve`,
  plus the `.bss` table `block_seq_table`.
- **Internal Call Chain:** caller validates frame header (size, magic, ttl)
  then `seq_clock_resolve` -> (`clock_gettime` | horizon check) ->
  `seq_guard_commit` CAS retry loop.

## 3. Module Registry
| Module (`.asm`) | Type | Test | Signature (`Inputs -> Outputs`) | Exact Behavior & Edge Cases |
|-----------------|------|------|---------------------------------|-----------------------------|
| `seq_guard.asm` | Pure | `seq_guard_test.c` | `(RDI=table, RSI=frame) -> EAX=0\|-1\|-2` | CAS loop accepts strictly fresher seq; `-1` stale/duplicate (`seq <= current`), `-2` `block_id > 63`; exports `block_seq_table` (`resq 64`, `align 64`). |
| `seq_clock.asm` | Syscall-IO | N/A (Integration) | `(RDI=table, RSI=frame) -> EAX=0\|-1\|-2\|-3\|-4` | Auto-stamps `ttl=1,seq=0` via `CLOCK_MONOTONIC` + HLC clamp (`<= current` -> `current+1`); horizon `CONCRETE_MAX_SEQ_JUMP` (default 60s) rejects poisoned future stamps; `-3` ttl=0&seq=0, `-4` jump too big; delegates commit to `seq_guard_commit`. |

## 4. Quick Routing ("Which file do I open?")
- **Need to gate a v2 frame by freshness before an SHM write?** -> `seq_guard.md`
- **Need to auto-stamp a primary frame or enforce the poison horizon?** -> `seq_clock.md`
- **Need to understand seq table layout/caching?** -> `seq_guard.md` (Globals)
