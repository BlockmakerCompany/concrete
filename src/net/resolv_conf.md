# `resolv_conf.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Pure` | **Test:** `resolv_conf_test.c`
- **Purpose:** Scans a raw `/etc/resolv.conf` image and returns the first usable IPv4 `nameserver`, already converted to network byte order. IPv6 entries, comments and malformed quads are skipped without faulting.

## Interface (System V AMD64)
- **Inputs:**
  - `RDI`: buffer pointer (NUL terminator not required)
  - `RSI`: buffer length in bytes
- **Outputs:**
  - `EAX`: IPv4 in network byte order, or `0` when absent/invalid
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** leaf; no stack use, no external calls

## Behavior Notes
- A line is a candidate only when `nameserver` starts the line after blanks.
- `0.0.0.0` is rejected; a failed candidate continues on the next line.

## Call Example
```nasm
lea rdi, [dns_ns_buf]      ; file image
mov rsi, r9                ; bytes read
call resolv_conf_nameserver ; eax = network-order IPv4 or 0
```
