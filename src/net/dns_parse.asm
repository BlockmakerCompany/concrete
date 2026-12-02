; ==============================================================================
; FILE: dns_parse.asm
; MODULE: dns_parse_response — RFC 1035 answer-section A-record extraction
; MODULE TYPE: Pure
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Validate a DNS response header (id, QR bit, rcode), walk past the question
;   section and every resource record, and return the first A/IN address.
;
; INPUTS:
;   - RDI: response buffer pointer
;   - RSI: response length in bytes
;   - EDX: expected 16-bit transaction id
;
; OUTPUTS & FLAGS:
;   - EAX: IPv4 in network byte order, or 0 on any malformed/mismatched reply
;   - FLAGS: undefined (clobbered)
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12, R13, R14, R15
;
; STACK & DEPENDENCIES:
;   - Alignment: RSP 16-byte aligned at entry (one push before CALL)
;   - Externs: dns_skip_name (Pure name walker)
; ==============================================================================
%include "config.inc"
default rel

%define DNS_HDR_LEN       12
%define DNS_MIN_LEN       (DNS_HDR_LEN + 5)
%define DNS_ID_OFF        0
%define DNS_FLAGS_OFF     2
%define DNS_QDCOUNT_OFF   4
%define DNS_ANCOUNT_OFF   6
%define DNS_TAIL_LEN      4            ; QTYPE + QCLASS (question trailer)
%define DNS_FLAGS_QR      0x8000
%define DNS_FLAGS_RCODE   0x000F
%define DNS_TYPE_A        1
%define DNS_CLASS_IN      1
%define DNS_IP_LEN        4
%define DNS_RR_FIXED_LEN  10           ; TYPE(2)+CLASS(2)+TTL(4)+RDLENGTH(2)
%define DNS_RDLEN_OFF     8

section .text
global dns_parse_response

; ---- dns_parse_response ------------------------------------------------------
dns_parse_response:
    mov     r11, rdi                    ; stable base pointer for header fields
    cmp     rsi, DNS_MIN_LEN
    jb      .fail
    movzx   eax, word [r11 + DNS_ID_OFF]
    rol     ax, 8                       ; network -> host byte order
    cmp     ax, dx
    jne     .fail                       ; stale or spoofed transaction id
    movzx   eax, word [r11 + DNS_FLAGS_OFF]
    rol     ax, 8
    test    eax, DNS_FLAGS_QR
    jz      .fail                       ; QR=0 is a query, not a response
    and     eax, DNS_FLAGS_RCODE
    jnz     .fail                       ; NXDOMAIN / SERVFAIL / REFUSED
    push    rbx                         ; keeps RSP aligned for dns_skip_name
    lea     r8, [r11 + rsi]             ; end pointer (exclusive)
    movzx   r9d, word [r11 + DNS_QDCOUNT_OFF]
    rol     r9w, 8
    lea     r10, [r11 + DNS_HDR_LEN]    ; cursor
    test    r9d, r9d
    jz      .answers
.question_loop:
    mov     rdi, r10
    mov     rsi, r8
    call    dns_skip_name
    test    rax, rax
    jz      .fail_pop
    lea     r10, [rax + DNS_TAIL_LEN]   ; QTYPE + QCLASS
    cmp     r10, r8
    ja      .fail_pop
    dec     r9d
    jnz     .question_loop
.answers:
    movzx   r9d, word [r11 + DNS_ANCOUNT_OFF]
    rol     r9w, 8
    test    r9d, r9d
    jz      .fail_pop                   ; no answer records
.answer_loop:
    mov     rdi, r10
    mov     rsi, r8
    call    dns_skip_name
    test    rax, rax
    jz      .fail_pop
    lea     r10, [rax + DNS_RR_FIXED_LEN]
    cmp     r10, r8
    ja      .fail_pop
    movzx   edx, word [rax + 0]
    rol     dx, 8
    cmp     dx, DNS_TYPE_A
    jne     .next_rr
    movzx   edx, word [rax + 2]
    rol     dx, 8
    cmp     dx, DNS_CLASS_IN
    jne     .next_rr
    movzx   edx, word [rax + DNS_RDLEN_OFF]
    rol     dx, 8
    cmp     dx, DNS_IP_LEN
    jne     .next_rr
    lea     rdx, [rax + DNS_RR_FIXED_LEN]
    lea     rcx, [rdx + DNS_IP_LEN]
    cmp     rcx, r8
    ja      .fail_pop                   ; truncated RDATA
    mov     eax, [rdx]                  ; wire-order bytes -> sin_addr dword
    test    eax, eax
    jz      .fail_pop                   ; 0.0.0.0 is not a usable target
    pop     rbx
    ret
.next_rr:
    movzx   edx, word [rax + DNS_RDLEN_OFF]
    rol     dx, 8
    lea     r10, [r10 + rdx]            ; skip this RRDATA payload
    cmp     r10, r8
    ja      .fail_pop
    dec     r9d
    jnz     .answer_loop
.fail_pop:
    pop     rbx
.fail:
    xor     eax, eax
    ret

; The bounded name walker is composed here so this module stays independently
; assemblable (single-unit include, no cross-object `extern`).
%include "net/dns_name_skip.asm"
