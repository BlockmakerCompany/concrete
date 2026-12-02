; ==============================================================================
; FILE: dns_name_skip.asm
; MODULE: dns_skip_name — bounded DNS name walker (labels / compression ptr)
; MODULE TYPE: Pure
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Walk one DNS-encoded name and return the byte after it, honouring
;   length-prefixed labels and 2-byte compression pointers. Every step is
;   bounds-checked so a hostile packet can never read past the buffer.
;
; INPUTS:
;   - RDI: name start pointer
;   - RSI: end pointer (exclusive)
;
; OUTPUTS & FLAGS:
;   - RAX: first byte after the name, or 0 when the name is malformed
;   - FLAGS: undefined (clobbered)
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12, R13, R14, R15, RDI, RSI, R8-R11
;
; STACK & DEPENDENCIES:
;   - Alignment: leaf, no stack use, no external calls
;   - Externs: None
; ==============================================================================
%include "config.inc"
default rel

%define DNS_NAME_PTR_MASK 0xC0
%define DNS_LABEL_MAX     63

section .text
global dns_skip_name

; ---- dns_skip_name -----------------------------------------------------------
dns_skip_name:
    mov     rax, rdi
.loop:
    cmp     rax, rsi
    jae     .fail                       ; truncated name
    movzx   ecx, byte [rax]
    test    cl, cl
    jz      .root
    mov     edx, ecx
    and     edx, DNS_NAME_PTR_MASK
    cmp     edx, DNS_NAME_PTR_MASK
    je      .ptr
    cmp     ecx, DNS_LABEL_MAX
    ja      .fail                       ; reserved / invalid label length
    lea     rax, [rax + rcx + 1]        ; length byte + payload
    cmp     rax, rsi
    ja      .fail
    jmp     .loop
.ptr:
    lea     rdx, [rax + 2]              ; compression pointer: 2 bytes, no chase
    cmp     rdx, rsi
    ja      .fail
    mov     rax, rdx
    ret
.root:
    inc     rax                         ; zero length byte closes the name
    ret
.fail:
    xor     eax, eax
    ret
