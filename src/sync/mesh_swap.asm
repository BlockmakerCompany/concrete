; ==============================================================================
; FILE: mesh_swap.asm
; MODULE: mesh_peer_swap
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: src/sync (Story 2.3, Epic 2) | x86_64 NASM | System V AMD64 ABI
; ==============================================================================
; PURPOSE: Hot-swap the active peer table from the discovery staging buffer:
;   drop our own address (cached fast-path, else zero-packet candidate probe)
;   and loopback targets, compact the survivors into peer_table and publish
;   the new peer_count. Runs on the single-threaded epoll loop: no contention.
; INPUTS: EDI = parsed peer count from dns_parse_mesh_peers (0..64).
; OUTPUTS: None (void); peer_table/peer_count updated. FLAGS clobbered.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11. PRESERVED: RBX, RBP, R12-R15
;   (loop state lives there so the self-IP probe call is non-destructive).
; STACK: 5 pushes make RSP % 16 == 0 at the probe/log helper calls.
; EXTERNS: peer_staging_buf (net), mesh_selfip_check + self_ip_be
;   (mesh_selfip), peer_table + peer_count (mesh_discovery),
;   current_log_level/_print_str/_print_dec (utils).
; ==============================================================================
%include "concrete.inc"

extern peer_staging_buf
extern mesh_selfip_check
extern self_ip_be
extern peer_table
extern peer_count
extern current_log_level
extern _print_str
extern _print_dec

%define LOOPBACK_BE    0x0100007F

section .data
msg_peers db "Concrete: MESH peers: ", 0
msg_nl    db 10, 0

section .text
global mesh_peer_swap

; ---- mesh_peer_swap ----------------------------------------------------------
mesh_peer_swap:
    push rbx
    push rbp
    push r12
    push r13
    push r14                    ; 5 pushes: RSP % 16 == 0 at helper calls
    mov r13d, edi               ; parsed peer total
    mov rbp, peer_staging_buf
    mov r15, peer_table
    xor r12d, r12d              ; dst index (compacted table)
    xor r14d, r14d              ; src index
.filter_loop:
    cmp r14d, r13d
    jae .swap_done
    mov eax, r14d
    shl eax, 4                  ; src offset (16-byte entries)
    lea rbx, [rbp + rax]        ; entry pointer (survives helper calls)
    mov r8d, [rbx + 4]          ; candidate sin_addr
    mov r9d, [self_ip_be]
    test r9d, r9d
    jz .probe_check             ; no cached self IP yet: probe the candidate
    cmp r8d, r9d
    je .skip_peer
    jmp .check_loopback
.probe_check:
    mov rdi, rbx
    call mesh_selfip_check      ; caches self_ip_be on the first match
    test eax, eax
    jnz .skip_peer
    mov r8d, [rbx + 4]          ; reload: the probe clobbered caller-saved
.check_loopback:
    cmp r8d, LOOPBACK_BE
    je .skip_peer
    mov r11d, r12d
    shl r11d, 4                 ; dst offset
    mov r10, [rbx]              ; entry qword 0 (AF + port + IP)
    mov rsi, [rbx + 8]          ; entry qword 1 (sin_zero)
    mov [r15 + r11], r10
    mov [r15 + r11 + 8], rsi
    inc r12d
.skip_peer:
    inc r14d
    jmp .filter_loop
.swap_done:
    mov [peer_count], r12       ; publish (single-writer loop)
    cmp qword [current_log_level], 2
    jl .exit
    push rax                    ; pad for the log helper calls
    mov rsi, msg_peers
    call _print_str
    mov rdi, r12
    call _print_dec
    mov rsi, msg_nl
    call _print_str
    pop rax
.exit:
    pop r14
    pop r13
    pop r12
    pop rbp
    pop rbx
    ret
