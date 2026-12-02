# `dns_boot.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Orchestration` | **Test:** `N/A (Integration)`
- **Purpose:** Boot-time service-discovery gate. Resolves `ROCK_KV_HOST`, `ROCK_PUBSUB_HOST` and `ROCK_RULES_HOST` once, caches each raw IPv4 in `.bss`, and hard-fails (`ERROR: DNS Resolution failed`, `exit(1)`) before any TCP socket exists.

## Interface (System V AMD64)
- **Inputs:** None (reads `cfg_*_host_ptr/len` from `env_scan`)
- **Outputs:**
  - `.bss`: `dns_kv_ip`, `dns_ps_ip`, `dns_rules_ip` (network-order IPv4)
  - Returns only on success; otherwise writes `STDERR` and exits `1`
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS` (syscall destroys `RCX/R11`)
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** requires 16-byte aligned `RSP` at entry (one `push rbx`)

## Contract
- `main.asm` MUST call `dns_boot_resolve` after `env_scan` and before creating
  any socket. IPC clients read the cached `dns_*_ip` dwords, never re-resolve.

## Call Example
```nasm
call env_scan
call dns_boot_resolve      ; noreturn on failure (broken discovery)
; ... clients use [dns_kv_ip] / [dns_ps_ip] / [dns_rules_ip]
```
