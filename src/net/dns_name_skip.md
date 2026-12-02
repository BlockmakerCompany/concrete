# `dns_name_skip.asm` — ABI Contract

- **Subsystem:** `src/net` | **Type:** `Pure` | **Test:** `dns_name_skip_test.c`
- **Purpose:** Walks one DNS-encoded name (labels and 2-byte compression pointers) and returns the byte after it. Every step is bounds-checked, so hostile packets cannot read past the buffer. Composed inside `dns_parse.asm`.

## Interface (System V AMD64)
- **Inputs:**
  - `RDI`: name start pointer
  - `RSI`: end pointer (exclusive)
- **Outputs:**
  - `RAX`: first byte after the name, or `0` when malformed/truncated
- **Clobbers:** `RAX, RCX, RDX`
- **Preserved:** `RDI, RSI, R8-R15`
- **Alignment:** leaf; no stack use, no external calls

## Behavior Notes
- `0x00` closes the name and consumes one byte.
- `0xC0`-masked length bytes are consumed as a 2-byte pointer (never chased).
- Length bytes `0x40..0xBF` are invalid and fail.

## Call Example
```nasm
mov rdi, r10               ; cursor at the name
mov rsi, r8                ; buffer end
call dns_skip_name         ; rax = next field or 0
```
