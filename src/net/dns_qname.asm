; ==============================================================================
; FILE: dns_qname.asm
; MODULE: dns_build_query — RFC 1035 Type A query assembly
; MODULE TYPE: Pure
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Format a complete RFC 1035 UDP DNS query (header + length-prefixed QNAME +
;   QTYPE A + QCLASS IN) directly into a caller-provided scratchpad.
;
; INPUTS:
;   - RDI: destination buffer
;   - ESI: destination capacity in bytes
;   - RDX: hostname pointer (dotted labels, e.g. "my.custom.kv")
;   - RCX: hostname length
;   - R8D: 16-bit transaction id
;
; OUTPUTS & FLAGS:
;   - EAX: total query length in bytes, or -1 on encoding/bounds failure
;   - FLAGS: undefined (clobbered)
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12, R13, R14, R15
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf, no stack use, no external calls
;   - Externs: None
; ==============================================================================
%include "config.inc"
default rel

%define DNS_HDR_LEN       12
%define DNS_QDCOUNT_OFF   4
%define DNS_FLAGS_RD_WIRE 0x0001         ; htons(0x0100): RD=1 on the wire
%define DNS_ONE_WIRE      0x0100         ; htons(1): QDCOUNT/QTYPE/QCLASS
%define DNS_LABEL_MAX     63
%define DNS_NAME_MAX      255
%define DNS_TYPE_A        1
%define DNS_CLASS_IN      1
%define DNS_TAIL_LEN      4
%define DNS_MIN_CAPACITY  (DNS_HDR_LEN + 5)
%define CHAR_DOT          '.'

section .text
global dns_build_query

; ---- dns_build_query ---------------------------------------------------------
dns_build_query:
    cmp     esi, DNS_MIN_CAPACITY
    jb      .fail
    test    rcx, rcx
    jz      .fail                       ; empty hostname is not resolvable
    mov     eax, r8d
    rol     ax, 8                       ; transaction id in network byte order
    mov     word [rdi + 0], ax
    mov     word [rdi + 2], DNS_FLAGS_RD_WIRE
    mov     word [rdi + DNS_QDCOUNT_OFF], DNS_ONE_WIRE
    mov     dword [rdi + 6], 0          ; ANCOUNT + NSCOUNT
    mov     word [rdi + 10], 0          ; ARCOUNT
    mov     r9, DNS_HDR_LEN             ; output cursor
    xor     r10, r10                    ; input cursor
.label_start:
    cmp     r10, rcx
    jae     .terminate                  ; trailing dot / exhausted input
    mov     r11, r9                     ; remember the length-byte position
    inc     r9
    xor     r8d, r8d                    ; label length accumulator
.copy_char:
    cmp     r10, rcx
    jae     .close_label
    movzx   eax, byte [rdx + r10]
    cmp     al, CHAR_DOT
    je      .dot
    test    al, al
    jz      .close_label
    cmp     r8d, DNS_LABEL_MAX
    jae     .fail                       ; label longer than 63 bytes
    cmp     r9, DNS_NAME_MAX
    jae     .fail                       ; encoded name longer than 255 bytes
    cmp     r9, rsi
    jae     .fail                       ; destination scratchpad exhausted
    mov     byte [rdi + r9], al
    inc     r9
    inc     r8d
    inc     r10
    jmp     .copy_char
.dot:
    inc     r10
.close_label:
    test    r8d, r8d
    jz      .fail                       ; empty label (e.g. "a..b")
    mov     byte [rdi + r11], r8b       ; length-prefix byte
    jmp     .label_start
.terminate:
    cmp     r9, DNS_NAME_MAX
    jae     .fail
    lea     rax, [r9 + 1 + DNS_TAIL_LEN]  ; root byte + QTYPE + QCLASS
    cmp     rax, rsi
    ja      .fail
    mov     byte [rdi + r9], 0          ; root label closes the QNAME
    inc     r9
    mov     word [rdi + r9], DNS_ONE_WIRE
    mov     word [rdi + r9 + 2], DNS_ONE_WIRE
    add     r9, DNS_TAIL_LEN
    mov     eax, r9d
    ret
.fail:
    mov     eax, -1
    ret
