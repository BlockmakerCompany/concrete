; src/concrete_env.asm - Environment Variable Configuration
%include "concrete.inc"

extern _atoi
extern seq_clock_init
global init_env
global _get_env
global addr_local, addr_remote, addr_dest
global shm_path_ptr, current_log_level
global mesh_host_ptr, mesh_enabled

section .data
    env_port_key db "CONCRETE_PORT", 0
    env_shm_key  db "CONCRETE_SHM", 0
    env_log_key  db "CONCRETE_LOG", 0
    env_jump_key db "CONCRETE_MAX_SEQ_JUMP", 0
    env_mesh_key db "CONCRETE_MESH_HOST", 0
    shm_default  db "/dev/shm/concrete.data", 0

section .bss
    ; Network structures (16 bytes each)
    addr_local   resb 16
    addr_remote  resb 16
    addr_dest    resb 16

    shm_path_ptr      resq 1
    current_log_level resq 1 ; 0=Silent, 1=Info, 2=Debug

    ; Mesh discovery (Epic 2): opt-in via CONCRETE_MESH_HOST
    mesh_host_ptr     resq 1 ; pointer to the headless service name
    mesh_enabled      resq 1 ; 0 = standalone v1 mode, 1 = mesh mode

section .text

init_env:
    ; RBP was preserved in _start and points to argc
    mov r8, [rbp]                   ; r8 = argc
    lea r9, [rbp + 8 + r8*8 + 8]    ; r9 = start of envp (skipping argc and argv)

    ; 1. Search for CONCRETE_LOG
    mov rdi, env_log_key
    mov rsi, r9                    ; _get_env takes the envp base in RSI
    call _get_env
    test rax, rax
    jz .default_log
    mov rsi, rax
    call _atoi
    mov [current_log_level], rax
    jmp .setup_shm
.default_log:
    mov qword [current_log_level], 1 ; Default: Info

.setup_shm:
    ; 2. Search for CONCRETE_SHM
    mov rdi, env_shm_key
    mov rsi, r9
    call _get_env
    test rax, rax
    jnz .apply_shm
    mov rax, shm_default
.apply_shm:
    mov [shm_path_ptr], rax

    ; 3. Search for CONCRETE_PORT
    mov rdi, env_port_key
    mov rsi, r9
    call _get_env
    test rax, rax
    jz .default_port
    mov rsi, rax
    call _atoi
    jmp .apply_port
.default_port:
    mov rax, 8080

.apply_port:
    ; RAX contains the base port (e.g., 8080) in Little Endian format

    ; 1. Configure Remote and Destination ports (Cluster)
    mov rcx, rax                    ; Make a copy of the base port
    xchg cl, ch                     ; Convert to Network Byte Order (Big Endian)

    ; Fill sockaddr_in addr_remote (AF_INET, Port 8080, 0.0.0.0)
    mov word [addr_remote], 2
    mov word [addr_remote + 2], cx
    mov dword [addr_remote + 4], 0x00000000

    ; Fill sockaddr_in addr_dest (AF_INET, Port 8080, 127.0.0.1)
    mov word [addr_dest], 2
    mov word [addr_dest + 2], cx
    mov dword [addr_dest + 4], 0x0100007F

    ; 2. Configure Local port (Base port + 1)
    inc rax                         ; RAX is now 8081
    xchg al, ah                     ; Convert to Network Byte Order (Big Endian)

    ; Fill sockaddr_in addr_local (AF_INET, Port 8081, 127.0.0.1)
    mov word [addr_local], 2
    mov word [addr_local + 2], ax
    mov dword [addr_local + 4], 0x0100007F

    ; 4. Anti-replay horizon for the sequence clock (Story 1.2)
    mov rdi, env_jump_key
    mov rsi, r9
    call _get_env
    test rax, rax
    jz .default_jump
    mov rdi, rax
    call _atoi
    jmp .init_jump
.default_jump:
    xor edi, edi                    ; 0 => seq_clock applies the 60s default
.init_jump:
    call seq_clock_init

    ; 5. Mesh discovery opt-in (Story 2.1): CONCRETE_MESH_HOST
    ;    Unset/empty keeps pure standalone mode: zero DNS boot work.
    mov rdi, env_mesh_key
    mov rsi, r9
    call _get_env
    test rax, rax
    jz .mesh_off
    mov [mesh_host_ptr], rax
    mov qword [mesh_enabled], 1
    jmp .env_done
.mesh_off:
    mov qword [mesh_host_ptr], 0
    mov qword [mesh_enabled], 0

.env_done:
    ret

; --- Search for variables in envp ---
; _get_env: RDI=key (NUL-terminated), RSI=envp[] base -> RAX=value ptr or 0
_get_env:
    push rsi                ; Save the envp base cursor
    mov r10, rsi            ; R10 walks the envp array
.loop:
    mov rsi, [r10]          ; Load pointer to "KEY=VAL"
    test rsi, rsi           ; End of envp (null)?
    jz .not_found

    push rdi                ; Preserve the searched key
    push rsi
.compare:
    mov al, [rdi]
    mov dl, [rsi]           ; RDX is caller-saved: no RBX pollution
    test al, al             ; Reached the end of the searched key?
    jz .check_equal
    cmp al, dl
    jne .next_var
    inc rdi
    inc rsi
    jmp .compare
.check_equal:
    cmp byte [rsi], '='     ; Is the next character an '='?
    jne .next_var
    inc rsi                 ; Skip the '='
    mov rax, rsi            ; Return pointer to the value
    pop rsi
    pop rdi
    pop rsi                 ; Restore (discard) the envp base
    ret
.next_var:
    pop rsi
    pop rdi
    add r10, 8              ; Next pointer in envp
    jmp .loop
.not_found:
    xor rax, rax
    pop rsi                 ; Restore (discard) the envp base
    ret