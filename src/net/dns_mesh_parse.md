# `dns_mesh_parse.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** Pure | **Test:** `dns_mesh_parse_test.c`
- **Purpose:** Parse a DNS response behind a Kubernetes Headless Service and
  extract every `A/IN` record as a 16-byte `sockaddr_in` peer entry (skipping
  CNAME/AAAA/other types and `0.0.0.0`), capping at `MAX_MESH_PEERS` without
  overflowing `.bss`. Malformed/truncated/mismatched replies return `-1` so
  the caller keeps its previous valid peer table.

## Interface (System V AMD64 ABI)
- **Inputs:** `RDI`=response buffer, `RSI`=response len, `EDX`=expected 16-bit
  txid (host order), `RCX`=peer output buffer (64 x 16-byte slots), `R8D`=UDP
  port in network byte order (`sin_port`, e.g. `htons(8080)`).
- **Outputs:** `EAX` = peers written (`0..64`), or `-1` on malformed/error reply.
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** 3 pushes make `RSP` 16-byte aligned at each `dns_skip_name` call.

## Globals Exported
- `dns_qbuf` (`resb 512`, `align 16`): pre-built mesh query; only the 2-byte
  TXID mutates per refresh tick.
- `peer_staging_buf` (`resb 1024`, `align 64`): 64 x 16B discovery staging.

## Call Example
```nasm
mov rdi, dns_rx_buf       ; DNS response
mov rsi, rx_len
mov edx, txid_host
mov rcx, peer_staging_buf
mov r8d, 0x901F           ; htons(8080)
call dns_parse_mesh_peers ; clobbers: RAX, RCX, RDX, RSI, RDI, R8-R11
cmp eax, -1
je .keep_old_table
```
