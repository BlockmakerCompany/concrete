; ==============================================================================
; FILE: seq_clock.asm
; MODULE: seq_clock_init / seq_clock_resolve
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: src/sync
; ARCH / DIALECT: x86_64 NASM
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE:
;   Local sequence generator for primary ingress frames. Auto-stamps
;   (ttl=1, seq_id=0) frames with a strictly monotonic CLOCK_MONOTONIC
;   nanosecond timestamp via a Hybrid Logical Clock clamp, and rejects
;   explicit sequences that jump beyond the anti-replay horizon, so a
;   poisoned future stamp can never permanently freeze a block.
;
; INPUTS (seq_clock_resolve):
;   - RDI: Pointer to the 512-byte block sequence table (64 qwords).
;   - RSI: Pointer to the 80-byte Wire Protocol v2 frame.
;
; OUTPUTS & FLAGS:
;   - EAX: SEQ_GUARD_OK committed; SEQ_GUARD_STALE seq <= current;
;          SEQ_GUARD_ERR_BLOCK block_id > BLOCK_LAST; SEQ_CLOCK_INVALID
;          ttl=0 with seq=0; SEQ_CLOCK_HORIZON jump beyond max_seq_jump.
;   - FLAGS: Clobbered.
;
; CLOBBERS (Caller-Saved & Syscall-Destroyed):
;   - EAX, EDX, ECX, R10, R11, FLAGS (plus seq_guard_commit's clobbers)
;
; PRESERVED (Callee-Saved Maintained):
;   - RBX, RBP, RSI, RDI, R12-R15
;
; STACK & DEPENDENCIES:
;   - Alignment: requires RSP % 16 == 0 before the call (one external call).
;   - Externs: seq_guard_commit (src/sync/seq_guard.asm)
; ==============================================================================

%include "concrete.inc"

extern seq_guard_commit

section .text
    global seq_clock_init
    global seq_clock_resolve
    global max_seq_jump
    global ts_buf

section .bss
    alignb 16
ts_buf:             resq 2  ; struct timespec: tv_sec, tv_nsec
max_seq_jump:       resq 1  ; anti-replay horizon in nanoseconds

section .text

; -----------------------------------------------------------------------------
; seq_clock_init: Configure the horizon; RDI = 0 selects the 60s default.
; -----------------------------------------------------------------------------
seq_clock_init:
    test rdi, rdi
    jz .default
    mov [max_seq_jump], rdi
    ret
.default:
    mov rax, DEFAULT_MAX_SEQ_JUMP   ; 60e9 exceeds imm32: load via register
    mov [max_seq_jump], rax
    ret

; -----------------------------------------------------------------------------
; seq_clock_resolve: Stamp or horizon-validate the frame, then CAS-commit it.
; -----------------------------------------------------------------------------
seq_clock_resolve:
    ; Explicit producer sequence: zero extra syscalls on this path
    mov rdx, [rsi + FRAME_OFF_SEQ]
    test rdx, rdx
    jnz .validate_horizon

    ; Auto-stamp mode is only legal for primary (ttl == 1) frames
    cmp byte [rsi + FRAME_OFF_TTL], TTL_PRIMARY
    jne .reject_invalid

    ; clock_gettime(CLOCK_MONOTONIC): raw syscall so the kernel (not vDSO)
    ; answers, keeping the audit trail visible to strace
    push rdi
    push rsi
    mov rax, SYS_CLOCK_GETTIME
    mov edi, CLOCK_MONOTONIC
    lea rsi, [abs ts_buf]
    syscall
    pop rsi
    pop rdi

    ; RDX = tv_sec * 1e9 + tv_nsec (nanoseconds since boot)
    mov rdx, [abs ts_buf]
    imul rdx, rdx, NSEC_PER_SEC
    add rdx, [abs ts_buf + 8]

    ; Hybrid Logical Clock clamp: never regress against our own block state
    movzx ecx, byte [rsi + FRAME_OFF_BLOCK]
    mov r10, [rdi + rcx*8]
    cmp rdx, r10
    ja .write_stamp
    lea rdx, [r10 + 1]

.write_stamp:
    ; Stamp in-place so the local commit and the future mesh relay carry the
    ; exact same cluster-orderable sequence
    mov [rsi + FRAME_OFF_SEQ], rdx
    jmp .commit

.validate_horizon:
    ; current == 0 is a fresh block: any explicit sequence sets the baseline
    movzx ecx, byte [rsi + FRAME_OFF_BLOCK]
    mov r10, [rdi + rcx*8]
    test r10, r10
    jz .commit

    ; Reject incoming <= current early (the CAS guard would too)
    mov rax, rdx
    sub rax, r10
    jbe .reject_stale

    ; Poison/future-skew guillotine: delta beyond the horizon is dropped
    mov r11, [abs max_seq_jump]
    cmp rax, r11
    ja .reject_horizon

.commit:
    ; Args already match the guard contract (table=RDI, frame=RSI)
    push rbx
    call seq_guard_commit
    pop rbx
    ret

.reject_stale:
    mov eax, SEQ_GUARD_STALE
    ret

.reject_invalid:
    mov eax, SEQ_CLOCK_INVALID
    ret

.reject_horizon:
    mov eax, SEQ_CLOCK_HORIZON
    ret
