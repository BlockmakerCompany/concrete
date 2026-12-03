; src/concrete_main.asm - Orchestrator and State Owner
%include "concrete.inc"

; --- EXPORTS (Main owns these, Sync uses them) ---
global shm_ptr, fd_local, fd_remote, fd_epoll
global ep_event, ep_events, rx_buffer, tx_buffer
global msg_start, msg_local, msg_remote

; --- IMPORTS ---
extern init_env, shm_init, init_signals, _die
extern net_create_udp, net_bind_udp
extern _log_info, _log_debug
extern sync_handle_local, sync_handle_remote
extern mesh_enabled, dns_nameserver_load      ; mesh boot gate (Story 2.1)
extern mesh_discovery_init, mesh_timer_tick, mesh_dns_reply  ; Story 2.3
extern addr_local, addr_remote, shm_path_ptr  ; concrete_env

section .data
    msg_start   db "Concrete: Dynamic Epoll Core Started.", 10, 0
    msg_local   db "Concrete: LOCAL Event -> Delta sent to Cluster.", 10, 0
    msg_remote  db "Concrete: REMOTE Event -> Merge applied to RAM.", 10, 0
    msg_dns_fail db "ERROR: DNS Nameserver load failed", 10, 0
    DNS_FAIL_LEN equ $ - msg_dns_fail
    msg_mesh_fail db "ERROR: Mesh discovery init failed", 10, 0
    MESH_FAIL_LEN equ $ - msg_mesh_fail

    ; {fd-variable pointer, dispatch tag} pairs for epoll registration
    align 8
    sock_table dq fd_local, TAG_LOCAL, fd_remote, TAG_REMOTE
    sock_table_end equ $ - sock_table
    bind_table dq addr_local, fd_local, addr_remote, fd_remote
    bind_table_end equ $ - bind_table

section .bss
    shm_ptr     resq 1
    fd_local    resq 1
    fd_remote   resq 1
    fd_epoll    resq 1
    ep_event    resb 16
    ep_events   resb 16
    rx_buffer   resb 1024
    tx_buffer   resb 80    ; 80 bytes to support the Magic Header

section .text
    global _start

_start:
    mov rbp, rsp            ; stack anchor: init_env reads argc/envp from here
    call init_env

    call init_signals             ; graceful SIGTERM/SIGINT shutdown
    cmp qword [mesh_enabled], 0     ; MESH GATE (2.1): standalone skips DNS
    je .mesh_bypassed
    call dns_nameserver_load        ; EAX = network-order IPv4 or 0
    test eax, eax
    jz .dns_fatal
.mesh_bypassed:

    mov rdi, [shm_path_ptr]
    mov rsi, SHM_SIZE
    call shm_init
    mov [shm_ptr], rax

    mov rbx, bind_table
.bind_loop:
    call net_create_udp
    mov rcx, [rbx + 8]              ; fd variable to store into
    mov [rcx], rax
    mov rdi, rax
    mov rsi, [rbx]                  ; sockaddr for this descriptor
    call net_bind_udp
    add rbx, 16
    lea rcx, [bind_table + bind_table_end]
    cmp rbx, rcx
    jb .bind_loop

    ; Epoll set + socket registration via the tag table
    mov rax, SYS_EPOLL_CREATE1
    xor rdi, rdi
    syscall
    mov [fd_epoll], rax
    mov rbx, sock_table
.register_sockets:

    mov dword [ep_event], EPOLLIN
    mov rax, [rbx + 8]              ; dispatch tag for this descriptor
    mov [ep_event + 4], rax
    mov rdx, [rbx]                  ; pointer to the fd variable
    mov rdx, [rdx]
    mov rax, SYS_EPOLL_CTL
    mov rdi, [fd_epoll]
    mov rsi, EPOLL_CTL_ADD
    mov r10, ep_event
    syscall
    add rbx, 16
    lea rcx, [sock_table + sock_table_end]
    cmp rbx, rcx
    jb .register_sockets
    ; MESH PLANE (2.3): timerfd + DNS socket join the epoll set
    cmp qword [mesh_enabled], 0
    je .mesh_plane_off
    mov rax, [rbp]                  ; argc (rbp still anchors the stack)
    lea rdi, [rbp + 8 + rax*8 + 8]  ; envp[] base
    mov rsi, [fd_epoll]             ; master epoll for dns registrations
    call mesh_discovery_init
    test eax, eax
    js .mesh_fatal
.mesh_plane_off:
    mov rsi, msg_start
    call _log_info

.epoll_loop:
    mov rax, SYS_EPOLL_WAIT
    mov rdi, [fd_epoll]
    mov rsi, ep_events
    mov rdx, 1
    mov r10, -1
    syscall

    test rax, rax
    js .epoll_loop
    mov rcx, [ep_events + 4]        ; dispatcher: epoll_data.u64 tag
    cmp rcx, TAG_LOCAL
    je .call_local
    cmp rcx, TAG_REMOTE
    je .call_remote
    cmp rcx, TAG_DNS_TIMER
    je .call_dns_timer
    cmp rcx, TAG_DNS_UDP
    je .call_dns_reply
    jmp .epoll_loop
.call_local:
    call sync_handle_local
    jmp .epoll_loop
.call_remote:
    call sync_handle_remote
    jmp .epoll_loop
.call_dns_timer:
    call mesh_timer_tick
    jmp .epoll_loop
.call_dns_reply:
    call mesh_dns_reply
    jmp .epoll_loop

.mesh_fatal:
    mov rsi, msg_mesh_fail
    mov rdx, MESH_FAIL_LEN
    call _die
.dns_fatal:
    mov rsi, msg_dns_fail
    mov rdx, DNS_FAIL_LEN
    call _die