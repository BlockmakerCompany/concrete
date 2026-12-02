; ==============================================================================
; FILE: mesh_selfip.asm
; MODULE: mesh_selfip_probe / mesh_selfip_check
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: src/sync (Story 2.3, Epic 2) | x86_64 NASM | System V AMD64 ABI
; ==============================================================================
; PURPOSE: Determine this Pod's egress IPv4 WITHOUT sending a packet.
;   probe: connect a transient UDP socket toward the resolver; the kernel
;   routing table fills sin_addr via getsockname (skipped when it lands on
;   loopback, e.g. Docker's embedded 127.0.0.11 resolver).
;   check: authoritative per-candidate test — connect UDP toward the
;   candidate's own ip:port; if the local endpoint equals the candidate, it
;   is us. Works no matter where the resolver lives.
; INPUTS (probe): RDI=resolver sockaddr_in*. INPUTS (check): RDI=staging
;   entry ptr (16B sockaddr_in; sin_port +2, sin_addr +4).
; OUTPUTS (probe): EAX=egress IPv4 network order (0 if unknown), cached in
;   self_ip_be. OUTPUTS (check): EAX=1 if the entry is our own address.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11. PRESERVED: RBX, RBP, R12-R15.
; STACK: raw syscalls only (kernel destroys only RCX/R11); no alignment need.
; EXTERNS: None.
; ==============================================================================
%include "concrete.inc"

%define LOOPBACK_FIRST_BYTE 127

section .bss
alignb 4
self_ip_be: resd 1        ; our egress IPv4 (network order); 0 = unknown
chk_addr:   resb 16       ; connect-target scratch sockaddr
chk_out:    resb 16       ; getsockname scratch sockaddr
chk_len:    resq 1        ; getsockname addrlen in/out

section .text
global mesh_selfip_probe
global mesh_selfip_check
global self_ip_be

; ---- mesh_selfip_probe: egress IP toward the resolver ------------------------
mesh_selfip_probe:
    mov dword [self_ip_be], 0               ; unknown until proven otherwise
    mov r10, rdi                            ; resolver sockaddr (syscall-safe)
    mov rax, SYS_SOCKET
    mov rdi, AF_INET
    mov rsi, SOCK_DGRAM
    xor edx, edx
    syscall
    test rax, rax
    js .done
    mov rdi, rax                            ; probe fd

    mov rax, SYS_CONNECT
    mov rsi, r10
    mov rdx, 16
    syscall
    test rax, rax
    js .close

    ; Kernel routing selects the egress interface for the resolver's subnet
    mov qword [chk_len], 16
    mov rax, SYS_GETSOCKNAME
    mov rsi, chk_out
    mov rdx, chk_len
    syscall
    test rax, rax
    js .close

    mov eax, [chk_out + 4]                  ; sin_addr of the egress interface
    cmp byte [chk_out + 4], LOOPBACK_FIRST_BYTE
    je .close                               ; loopback resolver: no cache; the
                                            ; swap probes candidates instead
    mov [self_ip_be], eax
.close:
    mov rax, SYS_CLOSE                      ; rdi still holds the probe fd
    syscall
    mov eax, [self_ip_be]
.done:
    ret

; ---- mesh_selfip_check: is this discovery candidate our own address? ---------
mesh_selfip_check:
    ; Snapshot the candidate into chk_addr before any register is destroyed
    mov word [chk_addr], AF_INET
    mov ax, [rdi + 2]                       ; candidate sin_port (network)
    mov [chk_addr + 2], ax
    mov eax, [rdi + 4]                      ; candidate sin_addr
    mov r10d, eax
    mov [chk_addr + 4], eax
    mov qword [chk_addr + 8], 0

    mov eax, [self_ip_be]
    test eax, eax
    jz .probe_route                         ; no cached self IP: probe it
    cmp eax, r10d
    jne .negative
    mov eax, 1
    ret
.probe_route:
    ; Transient UDP socket toward candidate ip:port (connect sends nothing)
    mov rax, SYS_SOCKET
    mov rdi, AF_INET
    mov rsi, SOCK_DGRAM
    xor edx, edx
    syscall
    test rax, rax
    js .negative
    mov r8, rax                             ; probe fd

    mov rax, SYS_CONNECT
    mov rdi, r8
    mov rsi, chk_addr
    mov rdx, 16
    syscall
    test rax, rax
    js .close_zero

    mov qword [chk_len], 16
    mov rax, SYS_GETSOCKNAME
    mov rdi, r8
    mov rsi, chk_out
    mov rdx, chk_len
    syscall
    test rax, rax
    js .close_zero

    mov eax, [chk_out + 4]                  ; local endpoint for this route
    cmp eax, r10d
    jne .close_zero                         ; another node: keep the candidate
    mov [self_ip_be], eax                   ; cache: later candidates fast-path
    mov eax, 1
    jmp .close_check
.negative:
    xor eax, eax
    ret
.close_zero:
    xor r9d, r9d                            ; errors are "not self", never -errno
    jmp .close_common
.close_check:
    mov r9d, eax                            ; verdict survives SYS_CLOSE
.close_common:
    mov rax, SYS_CLOSE
    mov rdi, r8
    syscall
    mov eax, r9d
    ret
