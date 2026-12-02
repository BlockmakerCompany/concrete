; ==============================================================================
; FILE: mesh_discovery.asm
; MODULE: mesh_discovery_init
; MODULE TYPE: Orchestration
; SUBSYSTEM: src/sync (Story 2.3, Epic 2) | x86_64 NASM | System V AMD64 ABI
; ==============================================================================
; PURPOSE: Boot the mesh discovery plane: non-blocking CoreDNS UDP socket +
;   kernel interval timerfd (both in the master epoll), resolver sockaddr,
;   self-IP probe delegation and the active peer table.
; INPUTS: RDI=envp[] base (CONCRETE_DNS_INTERVAL, default 5s), RSI=epoll fd.
; OUTPUTS: EAX=0 ok, -1 on socket/timerfd/epoll failure. FLAGS clobbered.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11. PRESERVED: RBX, RBP, R12-R15.
; STACK: RSP % 16 == 0 before the call. EXTERNS: dns_ns_ip (net),
;   _get_env/_atoi/mesh_host_ptr (env/utils), mesh_selfip_probe.
; ==============================================================================
%include "concrete.inc"

extern dns_ns_ip
extern _get_env
extern _atoi
extern mesh_host_ptr
extern mesh_selfip_probe

section .data
env_dns_interval db "CONCRETE_DNS_INTERVAL", 0

section .bss
alignb 64
peer_table:      resb 1024  ; 64 x 16-byte sockaddr_in active peer targets
peer_count:      resq 1     ; active replica count (single-writer epoll loop)
alignb 8
dns_fd:          resq 1     ; non-blocking UDP socket to the resolver
dns_timer_fd:    resq 1     ; kernel interval timer driving refresh ticks
active_txid:     resw 1     ; 16-bit DNS transaction id (host order)
mesh_host_len:   resq 1     ; strlen of CONCRETE_MESH_HOST, cached at boot
dns_interval_s:  resq 1     ; refresh interval in seconds
mesh_dns_addr:   resb 16    ; sockaddr_in for the resolver (dns_ns_ip:53)
its:             resb 32    ; itimerspec: interval(16) + initial value(16)
ep_tag:          resb 16    ; epoll_event scratch {events, data}

section .text
global mesh_discovery_init
global peer_table
global peer_count
global dns_fd
global dns_timer_fd
global active_txid
global mesh_host_len
global mesh_dns_addr

mesh_discovery_init:
    push r12
    mov r12, rsi                            ; R12 = master epoll fd

    mov rsi, rdi                            ; RSI = envp base for _get_env
    lea rdi, [env_dns_interval]
    call _get_env
    test rax, rax
    jz .default_interval
    mov rdi, rax
    call _atoi
    test rax, rax
    jz .default_interval
    mov [dns_interval_s], rax
    jmp .arm_timer
.default_interval:
    mov qword [dns_interval_s], DEFAULT_DNS_INTERVAL
.arm_timer:
    ; Non-blocking CoreDNS UDP socket (never stalls the epoll loop)
    mov rax, SYS_SOCKET
    mov rdi, AF_INET
    mov rsi, SOCK_DGRAM | SOCK_NONBLOCK | SOCK_CLOEXEC
    xor edx, edx
    syscall
    test rax, rax
    js .fail
    mov [dns_fd], rax

    ; Kernel interval timerfd: 1ms first fire, then dns_interval_s
    mov rax, SYS_TIMERFD_CREATE
    mov rdi, CLOCK_MONOTONIC
    mov rsi, TFD_NONBLOCK | TFD_CLOEXEC
    syscall
    test rax, rax
    js .fail
    mov [dns_timer_fd], rax
    ; itimerspec: interval = dns_interval_s, first fire at 1ms
    mov rax, [dns_interval_s]
    mov [its], rax
    mov qword [its + 8], 0
    mov qword [its + 16], 0
    mov qword [its + 24], DNS_INITIAL_FIRE_NS
    mov rax, SYS_TIMERFD_SETTIME
    mov rdi, [dns_timer_fd]
    xor esi, esi                            ; flags = 0 (relative arming)
    mov rdx, its
    xor r10d, r10d
    syscall

    ; Resolver sockaddr (the relay reuses it): dns_ns_ip:53
    mov word [mesh_dns_addr], AF_INET
    mov word [mesh_dns_addr + 2], DNS_PORT_BE
    mov eax, [dns_ns_ip]
    mov [mesh_dns_addr + 4], eax
    mov qword [mesh_dns_addr + 8], 0

    ; Zero-packet self-IP probe (delegated; failure tolerated)
    mov rdi, mesh_dns_addr
    call mesh_selfip_probe
    mov rsi, [mesh_host_ptr]
    xor rcx, rcx
    test rsi, rsi
    jz .host_len_cache
.host_len_loop:
    cmp byte [rsi + rcx], 0
    je .host_len_cache
    inc rcx
    jmp .host_len_loop
.host_len_cache:
    mov [mesh_host_len], rcx

    ; Register timer (TAG_DNS_TIMER) and DNS socket (TAG_DNS_UDP)
    mov dword [ep_tag], EPOLLIN
    mov qword [ep_tag + 4], TAG_DNS_TIMER
    mov rdi, r12                            ; epoll fd
    mov rdx, [dns_timer_fd]
    mov r10, ep_tag
    call .epoll_add
    test eax, eax
    js .fail
    mov qword [ep_tag + 4], TAG_DNS_UDP
    mov rdx, [dns_fd]
    call .epoll_add
    test eax, eax
    js .fail
    xor eax, eax
    pop r12
    ret

.epoll_add:                                 ; RDI/RDX/R10 preset by caller
    mov rax, SYS_EPOLL_CTL
    mov rsi, EPOLL_CTL_ADD
    syscall
    ret                                     ; RAX < 0 on failure; caller checks

.fail:
    mov eax, -1
    pop r12
    ret
