# `dns_qname.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Pure` | **Test:** `dns_qname_test.c`
- **Purpose:** Formats a complete RFC 1035 Type A query (header, length-prefixed QNAME, QTYPE A, QCLASS IN) into a caller scratchpad. Labels split on `.` only; `-` is a legal label character. Trailing dots are accepted; empty labels, labels over 63 bytes and names over 255 bytes are rejected.

## Interface (System V AMD64)
- **Inputs:**
  - `RDI`: destination buffer
  - `ESI`: destination capacity in bytes
  - `RDX`: hostname pointer
  - `RCX`: hostname length
  - `R8D`: 16-bit transaction id
- **Outputs:**
  - `EAX`: total query length, or `-1` on encoding/bounds failure
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** leaf; no stack use, no external calls

## Wire Format
- 16-bit header fields are written network-order (`ID`, flags `0x0100`, QDCOUNT).
- QNAME example: `my.custom.kv` → `\x02my\x06custom\x02kv\x00`.

## Call Example
```nasm
lea rdi, [dns_qbuf]        ; scratchpad
mov esi, 512               ; capacity
mov rdx, r12               ; hostname
mov rcx, r13               ; length
mov r8d, r15d              ; txid
call dns_build_query       ; eax = query length or -1
```
