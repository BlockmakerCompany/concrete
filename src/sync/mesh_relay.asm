; ==============================================================================
; FILE: mesh_relay.asm
; MODULE: mesh_relay_frame
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: src/sync (Story 3.1, Epic 3) | x86_64 NASM | System V AMD64 ABI
; ==============================================================================
; PURPOSE: TTL-gated fan-out of committed primary frames. The TTL byte is
;   mutated 1 -> 0 in place (single-hop loop guard) and the exact 80-byte
;   frame is transmitted to every peer_table entry with non-blocking
;   sys_sendto; socket backpressure only increments mesh_tx_drops.
; INPUTS: RSI = pointer to the 80-byte v2 frame (seq stamped, local commit
;   already done by the caller).
; OUTPUTS: None (void). FLAGS clobbered.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS (syscall destroys RCX/R11)
; PRESERVED: RBX, RBP, R12-R15
; STACK: raw syscalls only; no alignment constraint.
; EXTERNS: peer_table + peer_count (mesh_discovery), fd_remote (concrete_main).
; ==============================================================================
%include "concrete.inc"

extern peer_table
extern peer_count
extern fd_remote

section .bss
alignb 8
mesh_tx_drops: resq 1    ; non-fatal TX drop counter (EAGAIN / ENETUNREACH)

section .text
global mesh_relay_frame
global mesh_tx_drops

; ---- mesh_relay_frame --------------------------------------------------------
mesh_relay_frame:
    push r12

    ; Replicas (ttl=0) terminate here: exactly one hop per mutation, ever
    cmp byte [rsi + FRAME_OFF_TTL], TTL_PRIMARY
    jne .done

    ; Standalone / empty mesh: exit without touching the TX path
    mov r12, [peer_count]
    test r12, r12
    jz .done

    ; Mutate TTL 1 -> 0 in place so every peer receives a replica frame
    mov byte [rsi + FRAME_OFF_TTL], TTL_REPLICA
    mov r8, peer_table

.relay_loop:
    mov rax, SYS_SENDTO
    mov rdi, [fd_remote]                ; send from the bound ingestion socket
    mov edx, FRAME_SIZE
    mov r10d, MSG_DONTWAIT              ; backpressure returns EAGAIN, never sleeps
    mov r9d, 16                         ; sizeof(struct sockaddr_in)
    syscall
    test rax, rax
    jns .relay_next
    lock inc qword [mesh_tx_drops]      ; non-fatal: continue with next peer
.relay_next:
    add r8, 16
    dec r12
    jnz .relay_loop
.done:
    pop r12
    ret
