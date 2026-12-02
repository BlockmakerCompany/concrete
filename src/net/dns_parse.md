# `dns_parse.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Pure` | **Test:** `dns_parse_test.c`
- **Purpose:** Validates a DNS response (transaction id, QR bit, rcode), walks the question section and resource records via `dns_skip_name`, and returns the first A/IN address. CNAME and other records are skipped; truncated or mismatched replies yield `0`.

## Interface (System V AMD64)
- **Inputs:**
  - `RDI`: response buffer pointer
  - `RSI`: response length in bytes
  - `EDX`: expected 16-bit transaction id
- **Outputs:**
  - `EAX`: IPv4 in network byte order, or `0` on any failure
- **Clobbers:** `RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS`
- **Preserved:** `RBX, RBP, R12-R15`
- **Alignment:** requires 16-byte aligned `RSP` at entry (one `push rbx`)

## Behavior Notes
- Header 16-bit fields (`id`, flags, counts, RR type/class/length) are byte-swapped from the wire.
- Rejects `rcode != 0` (NXDOMAIN/SERVFAIL), `ANCOUNT == 0`, non-4-byte RDATA and `0.0.0.0`.

## Call Example
```nasm
lea rdi, [dns_rbuf]        ; reply image
mov esi, eax               ; reply length
mov edx, r15d              ; expected txid
call dns_parse_response    ; eax = IPv4 or 0
```
