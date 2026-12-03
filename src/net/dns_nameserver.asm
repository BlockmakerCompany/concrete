; ==============================================================================
; FILE: dns_nameserver.asm
; MODULE: dns_nameserver_load — /etc/resolv.conf loader (open/read/close)
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Read /etc/resolv.conf once into a static scratchpad and cache the primary
;   IPv4 nameserver in .bss so every boot-time query reuses it.
;
; INPUTS:
;   - None
;
; OUTPUTS & FLAGS:
;   - EAX: nameserver IPv4 in network byte order, or 0 on read/parse failure
;   - FLAGS: undefined (clobbered)
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11 (syscall destroys RCX/R11)
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12, R13, R14, R15
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL (one push + call)
;   - Externs: resolv_conf_nameserver (Pure parser)
; ==============================================================================
%include "config.inc"
default rel

extern resolv_conf_nameserver

%define DNS_NS_BUF_SIZE 4096

section .rodata
resolv_path: db "/etc/resolv.conf", 0

section .bss
alignb 8
dns_ns_ip:      resd 1
dns_ns_loaded:  resq 1
dns_ns_buf:     resb DNS_NS_BUF_SIZE

section .text
global dns_nameserver_load
global dns_ns_ip

; ---- dns_nameserver_load -----------------------------------------------------
dns_nameserver_load:
    cmp     qword [dns_ns_loaded], 0
    jne     .cached
    push    rbx                         ; keeps RSP 16-byte aligned for the call
    mov     eax, SYS_open
    lea     rdi, [resolv_path]
    xor     esi, esi                    ; O_RDONLY
    xor     edx, edx                    ; mode unused without O_CREAT
    syscall
    test    eax, eax
    js      .fail
    mov     ebx, eax                    ; fd
    mov     eax, SYS_read
    mov     edi, ebx
    lea     rsi, [dns_ns_buf]
    mov     edx, DNS_NS_BUF_SIZE
    syscall
    mov     r9, rax                     ; bytes read (R9 survives syscall)
    mov     eax, SYS_close
    mov     edi, ebx
    syscall
    test    r9, r9
    jle     .fail
    lea     rdi, [dns_ns_buf]
    mov     rsi, r9
    call    resolv_conf_nameserver
    test    eax, eax
    jz      .fail
    mov     [dns_ns_ip], eax
    mov     qword [dns_ns_loaded], 1
    pop     rbx
    ret
.cached:
    mov     eax, [dns_ns_ip]
    ret
.fail:
    xor     eax, eax
    pop     rbx
    ret
