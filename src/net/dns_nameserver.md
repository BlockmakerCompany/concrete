# `dns_nameserver.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Syscall-IO` | **Test:** `N/A (Integration)`
- **Purpose:** Opens `/etc/resolv.conf` once, reads it into a static 4 KB scratchpad, parses the primary IPv4 nameserver and caches it in `.bss`. Subsequent calls return the cached value with zero syscalls.

## Interface (System V AMD64)
- **Inputs:** None
- **Outputs:**
  - `EAX`: nameserver IPv4 in network byte order, or `0` on read/parse failure
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS` (syscall destroys `RCX/R11`)
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** requires 16-byte aligned `RSP` at entry (one `push rbx`)

## Dependencies
- Syscalls: `SYS_open`, `SYS_read`, `SYS_close`
- `resolv_conf_nameserver` (Pure parser)
- `.bss`: `dns_ns_ip`, `dns_ns_loaded`, `dns_ns_buf`

## Call Example
```nasm
call dns_nameserver_load   ; eax = network-order IPv4 or 0
test eax, eax
jz   dns_fail
```
