# `mesh_selfip.asm` — ABI Contract

- **Subsystem:** `src/sync` | **Type:** Syscall-IO | **Test:** N/A (Integration)
- **Purpose:** Zero-packet self-address detection. `mesh_selfip_probe` learns
  the egress IPv4 via connect/getsockname toward the resolver (skipped when
  the resolver is loopback, e.g. Docker's 127.0.0.11). `mesh_selfip_check`
  authoritatively tests one discovery candidate: connect UDP toward the
  candidate's own ip:port — if the local endpoint equals the candidate, it
  is us; the match is cached in `self_ip_be`.

## Interface (System V AMD64 ABI)
- **`mesh_selfip_probe`:** `RDI` = resolver `sockaddr_in*` -> `EAX` = egress
  IPv4 network order (0 if unknown), cached in `self_ip_be`.
- **`mesh_selfip_check`:** `RDI` = staging entry ptr (16B `sockaddr_in`) ->
  `EAX` = 1 if self, 0 otherwise (errors are never negative).
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** raw syscalls only (kernel destroys RCX/R11); no constraint.

## Globals Exported
- `self_ip_be` (`resd 1`; 0 = unknown).

## Call Example
```nasm
mov rdi, mesh_dns_addr
call mesh_selfip_probe     ; EAX = ip_be | 0
lea rdi, [rbp + rax]       ; staging entry
call mesh_selfip_check     ; EAX = 1 self, 0 keep
```
