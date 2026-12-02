# `mesh_refresh.asm` — ABI Contract

- **Subsystem:** `src/sync` | **Type:** Syscall-IO | **Test:** N/A (Integration)
- **Purpose:** Runtime mesh refresh. `mesh_timer_tick`: drain the timerfd
  expiry, roll a `getrandom` TXID, send a non-blocking Type-A query for
  `CONCRETE_MESH_HOST`. `mesh_dns_reply`: parse the reply and delegate the
  self-filter + hot-swap to `mesh_peer_swap`; timeouts and malformed replies
  always keep the previous table.

## Interface (System V AMD64 ABI)
- **Inputs:** None (void; operates on `mesh_discovery` .bss state).
- **Outputs:** None (void).
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** `RSP % 16 == 0` at both entry points (internal pads).

## Globals Owned
- `dns_rx_buf` (`resb 512`), `txid_buf`, `tfd_count` (all `.bss` internals).

## Behavior
- `sys_sendto`/`sys_recvfrom` always use `MSG_DONTWAIT`; `EAGAIN` and friends
  never stall the epoll loop. TXID is 16 bits from `sys_getrandom`.

## Call Example
```nasm
call mesh_timer_tick     ; on TAG_DNS_TIMER (clobbers RAX, RCX, RDX, RSI, RDI, R8-R11)
call mesh_dns_reply      ; on TAG_DNS_UDP
```
