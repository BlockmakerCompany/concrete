; src/concrete_trigger.asm - Utility to trigger synchronization (Wire v2)
%include "concrete.inc"

extern net_create_udp
extern net_send_udp
extern _atoi            ; We use the _atoi that already lives in utils

; Export this so concrete_utils.o doesn't complain during compilation
global current_log_level
global _start

section .data
    addr_core:
        dw 2            ; AF_INET
        dw 0x901F       ; Port 8080 (Big Endian)
        dd 0x0100007F   ; 127.0.0.1
        dq 0

    current_log_level dq 2          ; Fake a log level for utils

section .bss
    tx_buffer   resb FRAME_SIZE     ; [MAGIC:4 | TTL:1 | ID:1 | FLAGS:2 | SEQ:8 | DATA:64]
    fd_sock     resq 1

section .text

DEFAULT ABS          ; Static non-PIE binary: absolute addressing is intended

_start:
    pop rax             ; argc
    cmp rax, 3
    jl .exit_error

    pop rax             ; Skip program name (argv[0])

    ; --- 1. Read and process ID (argv[1]) ---
    pop rsi             ; rsi = string ID
    call _atoi          ; rax = numeric ID

    ; --- 2. Assemble v2 Frame ---
    mov dword [tx_buffer], FRAME_MAGIC
    mov byte [tx_buffer + FRAME_OFF_TTL], TTL_PRIMARY
    mov byte [abs tx_buffer + FRAME_OFF_BLOCK], al
    mov word [tx_buffer + FRAME_OFF_FLAGS], 0
    ; seq_id = 0: the engine auto-stamps the monotonic sequence (seq_clock)
    mov qword [tx_buffer + FRAME_OFF_SEQ], 0

    ; --- 3. Copy Payload at offset 16 ---
    pop rsi             ; rsi = pointer to MESSAGE (argv[2])
    mov rdi, tx_buffer + FRAME_OFF_PAYLOAD
    mov rcx, BLOCK_SIZE
.copy_msg:
    lodsb
    stosb
    test al, al         ; Reached the end of the string (NULL)?
    jz .fill_zeros
    loop .copy_msg
    jmp .send

.fill_zeros:
    ; Fill the rest of the 64 bytes with 0 to avoid garbage in RAM
    dec rcx             ; Discount the null byte we already copied
    jz .send
    xor al, al
    rep stosb

.send:
    ; --- 4. Send packet ---
    call net_create_udp
    mov [fd_sock], rax

    mov rdi, rax        ; fd
    mov rsi, tx_buffer  ; buffer (80 bytes)
    mov rdx, FRAME_SIZE ; length
    mov rcx, addr_core  ; destination
    call net_send_udp

.exit_ok:
    mov rax, SYS_EXIT
    xor rdi, rdi
    syscall

.exit_error:
    mov rax, SYS_EXIT
    mov rdi, 1
    syscall
