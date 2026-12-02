# `dns_udp.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Syscall-IO` | **Test:** `N/A (Integration)`
- **Purpose:** Performs one transient UDP exchange with the nameserver: `socket(AF_INET, SOCK_DGRAM)`, `sendto` port 53, blocking `recvfrom` bounded by `SO_RCVTIMEO`, then `close`. Boot phase only; never reachable from the epoll hot path.

## Interface (System V AMD64)
- **Inputs:**
  - `RDI`: query buffer pointer
  - `ESI`: query length
  - `EDX`: nameserver IPv4 in network byte order
  - `RCX`: response buffer pointer
  - `R8D`: response buffer capacity
- **Outputs:**
  - `EAX`: reply length (`>= 1`), or `0` on error/timeout
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS` (syscall destroys `RCX/R11`)
- **Preserved:** `RBX, RBP, R12-R15` (saved in the prologue)
- **Alignment:** requires 16-byte aligned `RSP` at entry (five pushes)

## Behavior Notes
- Timeout is 2 s (`dns_timeout` timeval in `.rodata`); `EAGAIN` maps to `0`.
- A short `sendto` count is treated as failure and the socket is closed.

## Call Example
```nasm
lea rdi, [dns_qbuf]        ; query
mov esi, eax               ; query length
mov edx, r14d              ; nameserver IPv4
lea rcx, [dns_rbuf]        ; reply buffer
mov r8d, 512               ; reply capacity
call dns_udp_exchange      ; eax = reply length or 0
```
