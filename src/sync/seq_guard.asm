; ==============================================================================
; FILE: seq_guard.asm
; MODULE: seq_guard_commit
; MODULE TYPE: Pure
; SUBSYSTEM: src/sync
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Lock-free Last-Write-Wins (LWW) sequence guard. Validates an incoming
;   Wire Protocol v2 frame against the per-block sequence table with an
;   atomic `lock cmpxchg`, so out-of-order or duplicated UDP packets are
;   rejected in CPU registers before touching Shared Memory.
;
; INPUTS:
;   - RDI: Pointer to the 512-byte block sequence table (64 qwords, .bss).
;   - RSI: Pointer to the 80-byte Wire Protocol v2 frame in the RX buffer.
;
; OUTPUTS & FLAGS:
;   - EAX: SEQ_GUARD_OK (0) committed, SEQ_GUARD_STALE (-1) incoming_seq
;          <= current_seq, SEQ_GUARD_ERR_BLOCK (-2) block_id > BLOCK_LAST.
;   - FLAGS: Clobbered.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - EAX, EDX, FLAGS
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX (pushed/restored around the CAS loop), RBP, R12-R15
;
; STACK & DEPENDENCIES:
;   - Alignment: Leaf function; no calls, no stack frame required.
;   - Externs: None
; ==============================================================================

%include "concrete.inc"

section .text
    global seq_guard_commit
    global block_seq_table

section .bss
    ; 64 blocks x 8 bytes = 512 bytes (exactly 8 cache lines). The kernel
    ; zero-fills .bss, so a fresh boot starts every block at sequence 0.
    alignb 64
block_seq_table resq BLOCK_COUNT

section .text

; -----------------------------------------------------------------------------
; seq_guard_commit: Atomically swap incoming_seq into the table only when it
; is strictly fresher than the stored sequence for that block.
; -----------------------------------------------------------------------------
seq_guard_commit:
    push rbx

    ; Zero-extend block_id and enforce the 0..63 register-level bound
    movzx ebx, byte [rsi + FRAME_OFF_BLOCK]
    cmp ebx, BLOCK_LAST
    ja .reject_bounds

    ; Load the incoming 64-bit sequence once; it never changes afterwards
    mov rdx, [rsi + FRAME_OFF_SEQ]

.cas_retry:
    ; Snapshot the current sequence; RAX is also the cmpxchg comparand
    mov rax, [rdi + rbx*8]
    cmp rdx, rax
    jbe .reject_stale               ; incoming <= current: delayed/duplicate

    ; Atomic swap: if [table] still equals our snapshot, store incoming_seq.
    ; On a lost race ZF=0 and RAX holds the fresher value; re-evaluate.
    lock cmpxchg [rdi + rbx*8], rdx
    jnz .cas_retry

    xor eax, eax                    ; committed: frame is the cluster-freshest
    pop rbx
    ret

.reject_stale:
    mov eax, SEQ_GUARD_STALE
    pop rbx
    ret

.reject_bounds:
    mov eax, SEQ_GUARD_ERR_BLOCK
    pop rbx
    ret
