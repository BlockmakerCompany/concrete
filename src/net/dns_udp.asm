; ==============================================================================
; FILE: dns_udp.asm
; MODULE: dns_udp_exchange — transient UDP query/response exchange
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Open a transient AF_INET/SOCK_DGRAM socket, send one pre-built query to the
;   nameserver on port 53, block on recvfrom bounded by SO_RCVTIMEO, then close
;   the socket. Boot phase only: never reachable from the epoll hot path.
;
; INPUTS:
;   - RDI: query buffer pointer
;   - ESI: query length
;   - EDX: nameserver IPv4 in network byte order
;   - RCX: response buffer pointer
;   - R8D: response buffer capacity
;
; OUTPUTS & FLAGS:
;   - EAX: reply length in bytes (>= 1), or 0 on transport failure/timeout
;   - FLAGS: undefined (clobbered)
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11 (syscall destroys RCX/R11)
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12, R13, R14, R15 (saved in the prologue)
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL (5 pushes in the prologue)
;   - Externs: None (raw syscalls)
; ==============================================================================
%include "config.inc"
default rel

%define DNS_PORT_BE      0x3500         ; htons(53) as stored in sin_port
%define DNS_TIMEOUT_SEC  2
%define DNS_TIMEOUT_USEC 0

section .rodata
align 8
dns_timeout:
    dq DNS_TIMEOUT_SEC
    dq DNS_TIMEOUT_USEC

section .bss
alignb 8
dns_ns_sockaddr: resb SA_SIZE

section .text
global dns_udp_exchange

; ---- dns_udp_exchange --------------------------------------------------------
dns_udp_exchange:
    push    rbx
    push    r12
    push    r13
    push    r14
    push    r15
    mov     r12, rdi                    ; query buffer
    mov     r13d, esi                   ; query length
    mov     r14, rcx                    ; response buffer
    mov     r15d, r8d                   ; response capacity
    mov     word [dns_ns_sockaddr + SA_FAMILY_OFF], AF_INET
    mov     word [dns_ns_sockaddr + SA_PORT_OFF], DNS_PORT_BE
    mov     dword [dns_ns_sockaddr + SA_ADDR_OFF], edx
    mov     dword [dns_ns_sockaddr + SA_ADDR_OFF + 4], 0
    mov     eax, SYS_socket
    mov     edi, AF_INET
    mov     esi, SOCK_DGRAM
    xor     edx, edx                    ; protocol 0 (UDP for SOCK_DGRAM)
    syscall
    test    eax, eax
    js      .fail
    mov     ebx, eax                    ; fd
    mov     eax, SYS_setsockopt
    mov     edi, ebx
    mov     esi, SOL_SOCKET
    mov     edx, SO_RCVTIMEO
    lea     r10, [dns_timeout]
    mov     r8d, TIMEVAL_SIZE
    syscall
    mov     eax, SYS_sendto
    mov     edi, ebx
    mov     rsi, r12
    mov     edx, r13d
    xor     r10d, r10d                  ; flags = 0
    lea     r8, [dns_ns_sockaddr]
    mov     r9d, SA_SIZE
    syscall
    cmp     eax, r13d
    jne     .close_fail                 ; short write or syscall error
    mov     eax, SYS_recvfrom
    mov     edi, ebx
    mov     rsi, r14
    mov     edx, r15d
    xor     r10d, r10d                  ; flags = 0
    xor     r8d, r8d                    ; src_addr = NULL
    xor     r9d, r9d                    ; addrlen = NULL
    syscall
    test    eax, eax
    jle     .close_fail                 ; timeout (EAGAIN) or empty datagram
    mov     r12d, eax                   ; reply length
    mov     eax, SYS_close
    mov     edi, ebx
    syscall
    mov     eax, r12d
    jmp     .out
.close_fail:
    mov     eax, SYS_close
    mov     edi, ebx
    syscall
.fail:
    xor     eax, eax
.out:
    pop     r15
    pop     r14
    pop     r13
    pop     r12
    pop     rbx
    ret
