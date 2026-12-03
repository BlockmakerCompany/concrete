; ==============================================================================
; FILE: dns_boot.asm
; MODULE: dns_boot_resolve — boot-time service-discovery gate
; MODULE TYPE: Orchestration
; SUBSYSTEM: /src/net (Story 1.5, Epic 1)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Resolve every configured ROCK_*_HOST at boot, cache the raw IPv4 in .bss
;   for the IPC clients, and hard-fail (stderr + exit 1) before any TCP socket
;   is created when service discovery is broken.
;
; INPUTS:
;   - None (reads cfg_kv_host / cfg_ps_host / cfg_rules_host from env_scan)
;
; OUTPUTS & FLAGS:
;   - dns_kv_ip / dns_ps_ip / dns_rules_ip: network-order IPv4 caches
;   - Returns only on success; on failure writes stderr and exits(1)
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - RAX, RCX, RDX, RSI, RDI, R8, R9, R10, R11 (syscall destroys RCX/R11)
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, R12, R13, R14, R15
;
; STACK & DEPENDENCIES:
;   - Alignment: 16-byte aligned RSP before CALL (one push in the prologue)
;   - Externs: dns_resolve_cfg, cfg_*_host_ptr/len (env_loader)
; ==============================================================================
%include "config.inc"
default rel

section .rodata
err_dns:
    db "ERROR: DNS Resolution failed", 0x0A
err_dns_len equ $ - err_dns

section .bss
alignb 4
dns_kv_ip:    resd 1                    ; cached Micro-KV target IPv4
dns_ps_ip:    resd 1                    ; cached Micro-PubSub target IPv4
dns_rules_ip: resd 1                    ; cached Rules Engine target IPv4

section .text
global dns_boot_resolve
global dns_kv_ip
global dns_ps_ip
global dns_rules_ip

; ---- dns_boot_resolve --------------------------------------------------------
dns_boot_resolve:
    push    rbx                         ; keeps RSP 16-byte aligned for calls
    mov     rdi, [cfg_kv_host_ptr]
    mov     rsi, [cfg_kv_host_len]
    call    dns_resolve_cfg
    test    eax, eax
    jz      .fatal
    mov     [dns_kv_ip], eax

    mov     rdi, [cfg_ps_host_ptr]
    mov     rsi, [cfg_ps_host_len]
    call    dns_resolve_cfg
    test    eax, eax
    jz      .fatal
    mov     [dns_ps_ip], eax

    mov     rdi, [cfg_rules_host_ptr]
    mov     rsi, [cfg_rules_host_len]
    call    dns_resolve_cfg
    test    eax, eax
    jz      .fatal
    mov     [dns_rules_ip], eax

    pop     rbx
    ret

.fatal:
    ; Refuse to boot with broken service discovery (Story 1.5 AC 4).
    mov     eax, SYS_write
    mov     edi, STDERR
    lea     rsi, [err_dns]
    mov     edx, err_dns_len
    syscall
    mov     eax, SYS_exit
    mov     edi, 1
    syscall
