# `concrete_net.asm` — ABI Contract
- **Subsystem:** `src` (root) | **Type:** Syscall-IO (socket layer)
- **Purpose:** Thin wrappers over the raw socket syscalls (41/44/45/49/50/52)
  used by boot and the epoll hot path. No buffering, no retries, no libc.

## Interface (System V AMD64 ABI)
- **`net_create_udp()`**
  - Inputs: None. Output: `RAX` = fd or negative errno.
  - Syscalls: `socket(AF_INET, SOCK_DGRAM|SOCK_NONBLOCK|SOCK_CLOEXEC, 0)`.
  - Clobbers: `RAX, RCX, R11`. Preserved: `RBX, RBP, RSI, RDI, R12-R15`.
- **`net_bind_udp(rdi=fd, rsi=addr*)`**
  - Inputs: `RDI` = socket fd; `RSI` = 16-byte `sockaddr_in`.
  - Output: `RAX` = 0 or negative errno. Syscalls: `bind` (49).
  - Clobbers: `RAX, RCX, R11`.
- **`net_send_udp(rdi=fd, rsi=buf*, rdx=len, rcx=dest*)`**
  - Inputs: `RDI` = fd; `RSI` = buffer; `RDX` = length; `RCX` = `sockaddr_in*`.
  - Output: `RAX` = bytes sent or negative errno. Syscalls: `sendto` (44)
    with `R10` = flags (0), `R8` = dest, `R9` = 16.
  - Clobbers: `RAX, RCX, RDX, R10, R8, R9, R11`.
- **`net_recv_udp(rdi=fd, rsi=buf*, rdx=maxlen)`**
  - Output: `RAX` = bytes read or `-EAGAIN` when the queue is empty.
  - Syscalls: `recvfrom` (45) with null address args on the hot path.
  - Clobbers: `RAX, RCX, R11`.

## Notes
- All wrappers are stateless; `.bss` addresses (`addr_local`, …) come from
  `concrete_env.asm`. Non-blocking by construction — the epoll loop depends
  on it (zero `EWOULDBLOCK` sleeps).
- Callers must preserve their own callee-saved registers; these wrappers
  only preserve the ABI-mandatory set.
