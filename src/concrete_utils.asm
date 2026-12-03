; src/concrete_utils.asm - Utilities and Logging Engine
section .text
    global _print_str
    global _atoi
    global _print_dec
    global _die
    global _log_info
    global _log_debug

; External variable defined in concrete_env.asm
extern current_log_level

; -----------------------------------------------------------------------------
; _log_info: Prints only if CONCRETE_LOG >= 1
; -----------------------------------------------------------------------------
_log_info:
    cmp qword [current_log_level], 1
    jl .exit
    call _print_str
.exit:
    ret

; -----------------------------------------------------------------------------
; _log_debug: Prints only if CONCRETE_LOG >= 2
; -----------------------------------------------------------------------------
_log_debug:
    cmp qword [current_log_level], 2
    jl .exit
    call _print_str
.exit:
    ret

; -----------------------------------------------------------------------------
; _print_str: Prints a NULL-terminated string
; -----------------------------------------------------------------------------
_print_str:
    push rax
    push rdi
    push rdx
    push rsi
    mov rdx, 0
.l: cmp byte [rsi+rdx], 0
    je .d
    inc rdx
    jmp .l
.d: mov rax, 1          ; sys_write
    mov rdi, 1          ; stdout
    syscall
    pop rsi
    pop rdx
    pop rdi
    pop rax
    ret

; -----------------------------------------------------------------------------
; _print_dec: Prints an unsigned 64-bit integer in decimal (RDI = value)
; -----------------------------------------------------------------------------
_print_dec:
    push rax
    push rcx
    push rdx
    push rsi                ; 5 pushes: RSP % 16 == 0 at the _print_str call
    push rdi
    mov rax, rdi
    lea rsi, [dec_buf + 20]
    mov byte [rsi], 0       ; NUL terminator
    mov rcx, 10
.split_loop:
    xor edx, edx
    div rcx                 ; RDX = remainder digit, RAX = quotient
    add dl, '0'
    dec rsi
    mov [rsi], dl
    test rax, rax
    jnz .split_loop
    call _print_str
    pop rdi
    pop rsi
    pop rdx
    pop rcx
    pop rax
    ret

section .bss
dec_buf resb 21          ; max 20 digits + NUL

section .text

; -----------------------------------------------------------------------------
; _die: Print a message (RSI=ptr, RDX=len) to STDERR and exit(1). No return.
; -----------------------------------------------------------------------------
_die:
    mov rax, 1          ; sys_write
    mov rdi, 2          ; stderr
    syscall
    mov rax, 60         ; sys_exit
    mov rdi, 1
    syscall

; -----------------------------------------------------------------------------
; _atoi: String to Integer
; -----------------------------------------------------------------------------
_atoi:
    xor rax, rax
.loop:
    movzx rcx, byte [rsi]
    test rcx, rcx
    jz .done
    cmp rcx, '0'
    jb .done
    cmp rcx, '9'
    ja .done
    sub rcx, '0'
    imul rax, 10
    add rax, rcx
    inc rsi
    jmp .loop
.done:
    ret