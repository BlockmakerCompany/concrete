; ==============================================================================
; FILE: resolv_conf.asm
; MODULE: resolv_conf_nameserver — primary IPv4 nameserver extraction
; MODULE TYPE: Pure
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Scan a raw /etc/resolv.conf image and return the first usable IPv4
;   `nameserver` entry already converted to network byte order.
;
; INPUTS:
;   - RDI: buffer pointer (NUL terminator not required)
;   - RSI: buffer length in bytes
;
; OUTPUTS & FLAGS:
;   - EAX: IPv4 in network byte order, or 0 when absent / not an IPv4 quad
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

%define KW_LEN            10
%define OCTETS_MAX        4
%define OCTET_MAX         255
%define CHAR_TAB          9
%define CHAR_SPACE        ' '
%define CHAR_DOT          '.'
%define CHAR_NEWLINE      10
%define DIGIT_0           '0'
%define DIGIT_9           '9'

section .rodata
ns_keyword: db "nameserver"

section .text
global resolv_conf_nameserver

; ---- resolv_conf_nameserver --------------------------------------------------
resolv_conf_nameserver:
    xor     r8, r8                      ; cursor over the file image
.line_start:
    cmp     r8, rsi
    jae     .absent
    movzx   ecx, byte [rdi + r8]        ; first non-blank byte of the line
    cmp     cl, CHAR_SPACE
    je      .skip_blank
    cmp     cl, CHAR_TAB
    je      .skip_blank
    jmp     .match_keyword
.skip_blank:
    inc     r8
    jmp     .line_start
.match_keyword:
    lea     r9, [r8 + KW_LEN]
    cmp     r9, rsi
    ja      .next_line                  ; line shorter than the keyword
    xor     r10d, r10d
.kw_loop:
    cmp     r10d, KW_LEN
    jae     .kw_ok
    lea     rax, [ns_keyword]
    movzx   edx, byte [rax + r10]
    lea     rax, [rdi + r8]
    cmp     dl, byte [rax + r10]
    jne     .next_line
    inc     r10d
    jmp     .kw_loop
.kw_ok:
    cmp     r9, rsi
    jae     .absent
    movzx   ecx, byte [rdi + r9]        ; keyword must be followed by blanks
    cmp     cl, CHAR_SPACE
    je      .skip_sep
    cmp     cl, CHAR_TAB
    jne     .next_line
.skip_sep:
    inc     r9
    cmp     r9, rsi
    jae     .absent
    movzx   ecx, byte [rdi + r9]
    cmp     cl, CHAR_SPACE
    je      .skip_sep
    cmp     cl, CHAR_TAB
    je      .skip_sep
    ; r9 = first byte of the candidate address token
    mov     r8, r9
    xor     eax, eax                    ; accumulated network-order value
    xor     r10d, r10d                  ; current octet accumulator
    xor     r11d, r11d                  ; octets completed
.octet_loop:
    cmp     r8, rsi
    jae     .octet_flush
    movzx   ecx, byte [rdi + r8]
    cmp     cl, CHAR_DOT
    je      .octet_dot
    sub     ecx, DIGIT_0
    cmp     ecx, (DIGIT_9 - DIGIT_0)
    ja      .octet_flush                ; token ended (blank, ':', '#', ...)
    imul    r10d, r10d, 10
    add     r10d, ecx
    cmp     r10d, OCTET_MAX
    ja      .next_line
    inc     r8
    jmp     .octet_loop
.octet_dot:
    shl     eax, 8
    or      eax, r10d
    xor     r10d, r10d
    inc     r11d
    cmp     r11d, (OCTETS_MAX - 1)
    ja      .next_line
    inc     r8
    jmp     .octet_loop
.octet_flush:
    shl     eax, 8
    or      eax, r10d                   ; last octet
    cmp     r11d, (OCTETS_MAX - 1)
    jne     .next_line                  ; not a four-octet dotted quad (IPv6?)
    bswap   eax
    test    eax, eax
    jz      .next_line                  ; 0.0.0.0 is not a usable nameserver
    ret
.next_line:
    ; advance past the current newline (or the end of the buffer)
    cmp     r8, rsi
    jae     .absent
    movzx   ecx, byte [rdi + r8]
    inc     r8
    cmp     cl, CHAR_NEWLINE
    jne     .next_line
    jmp     .line_start
.absent:
    xor     eax, eax
    ret
