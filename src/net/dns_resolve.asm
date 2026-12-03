; ==============================================================================
; FILE: dns_resolve.asm
; MODULE: dns_resolve_host / dns_resolve_cfg — boot-time DNS orchestration
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Resolve one hostname into a raw IPv4 at boot: build the RFC 1035 query,
;   exchange it with the cached nameserver over UDP, and parse the A record.
;   dns_resolve_cfg short-circuits dotted-quad literals without any I/O.
;
; INPUTS:
;   - RDI: hostname / literal pointer
;   - RSI: hostname / literal length
;
; OUTPUTS & FLAGS:
;   - EAX: IPv4 in network byte order, or 0 on transport/parse failure
;   - FLAGS: undefined (clobbered)
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11 (syscall destroys RCX/R11)
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12, R13, R14, R15 (saved in the prologue)
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL (4 pushes + 8-byte pad)
;   - Externs: dns_nameserver_load, dns_build_query, dns_udp_exchange,
;              dns_parse_response, parse_ipv4
; ==============================================================================
%include "config.inc"
default rel

%define DNS_BUF_SIZE 512                ; classic UDP DNS payload ceiling

section .bss
alignb 8
dns_qbuf: resb DNS_BUF_SIZE
dns_rbuf: resb DNS_BUF_SIZE

section .text
global dns_resolve_host
global dns_resolve_cfg

; ---- dns_resolve_cfg ---------------------------------------------------------
; RDI = host pointer, RSI = length -> EAX = network-order IPv4 or 0.
; A pure dotted-quad literal skips DNS entirely (the common local/dev case).
dns_resolve_cfg:
    test    rsi, rsi
    jz      .bad
    xor     r8, r8
.scan:
    cmp     r8, rsi
    jae     .literal
    movzx   eax, byte [rdi + r8]
    cmp     al, '.'
    je      .next
    cmp     al, '0'
    jb      .hostname
    cmp     al, '9'
    ja      .hostname
.next:
    inc     r8
    jmp     .scan
.literal:
    mov     rcx, rsi                    ; parse_ipv4 wants RSI=ptr, RCX=len
    mov     rsi, rdi
    jmp     parse_ipv4
.hostname:
    jmp     dns_resolve_host
.bad:
    xor     eax, eax
    ret

; ---- dns_resolve_host --------------------------------------------------------
dns_resolve_host:
    push    r12
    push    r13
    push    r14
    push    r15
    sub     rsp, 8                      ; keep RSP 16-byte aligned for calls
    mov     r12, rdi                    ; hostname pointer
    mov     r13, rsi                    ; hostname length
    call    dns_nameserver_load
    test    eax, eax
    jz      .fail
    mov     r14d, eax                   ; nameserver IPv4
    ; transaction id: seconds XOR host length (low 16 bits)
    mov     eax, SYS_time
    xor     edi, edi                    ; tloc = NULL
    syscall
    xor     eax, r13d
    movzx   r15d, ax
    lea     rdi, [dns_qbuf]
    mov     esi, DNS_BUF_SIZE
    mov     rdx, r12
    mov     rcx, r13
    mov     r8d, r15d
    call    dns_build_query
    test    eax, eax
    js      .fail
    lea     rdi, [dns_qbuf]
    mov     esi, eax                    ; query length
    mov     edx, r14d                   ; nameserver IPv4
    lea     rcx, [dns_rbuf]
    mov     r8d, DNS_BUF_SIZE
    call    dns_udp_exchange
    test    eax, eax
    jz      .fail
    lea     rdi, [dns_rbuf]
    mov     esi, eax                    ; response length
    mov     edx, r15d                   ; expected transaction id
    call    dns_parse_response
    jmp     .out
.fail:
    xor     eax, eax
.out:
    add     rsp, 8
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    ret
