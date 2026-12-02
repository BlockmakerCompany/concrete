# `dns_resolve.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Syscall-IO` | **Test:** `N/A (Integration)`
- **Purpose:** Boot-time hostname → IPv4 resolution. `dns_resolve_cfg` short-circuits dotted-quad literals through `parse_ipv4`; `dns_resolve_host` builds a query, exchanges it over UDP with the cached nameserver and parses the A record.

## Interface (System V AMD64)
- **Inputs:**
  - `RDI`: hostname / literal pointer
  - `RSI`: hostname / literal length
- **Outputs:**
  - `EAX`: IPv4 in network byte order, or `0` on any failure
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS` (syscall destroys `RCX/R11`)
- **Preserved:** `RBX, RBP, R12-R15` (saved in `dns_resolve_host`)
- **Alignment:** requires 16-byte aligned `RSP` at entry (four pushes + 8-byte pad)

## Dependencies
- `dns_nameserver_load`, `dns_build_query`, `dns_udp_exchange`, `dns_parse_response`
- `parse_ipv4` (literal fast path, `src/clients/kv/kv_addr.asm`)
- `.bss`: `dns_qbuf`, `dns_rbuf` (512 B each)

## Call Example
```nasm
mov rdi, [cfg_kv_host_ptr]
mov rsi, [cfg_kv_host_len]
call dns_resolve_cfg       ; eax = IPv4 or 0; literal hosts do no I/O
```
