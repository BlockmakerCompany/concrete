; ==============================================================================
; FILE: mesh_refresh.asm
; MODULE: mesh_timer_tick / mesh_dns_reply
; MODULE TYPE: Syscall-IO
; SUBSYSTEM: src/sync (Story 2.3, Epic 2) | x86_64 NASM | System V AMD64 ABI
; ==============================================================================
; PURPOSE: Runtime mesh refresh. Timer tick: drain the timerfd expiry, roll a
;   fresh getrandom TXID and send a non-blocking Type-A query for
;   CONCRETE_MESH_HOST. DNS reply: parse every A/IN record and delegate the
;   self-IP filter + peer table hot-swap to mesh_peer_swap; timeouts and
;   malformed replies always keep the previous table.
; INPUTS: None (operates on .bss state exported by mesh_discovery.asm).
; OUTPUTS: None (void). CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11, FLAGS
;   (syscall destroys RCX/R11). PRESERVED: RBX, RBP, R12-R15.
; STACK: RSP % 16 == 0 at both entry points (internal pads).
; EXTERNS: dns_build_query/dns_parse_mesh_peers/dns_qbuf/peer_staging_buf
;   (net), mesh_host_ptr/mesh_host_len/addr_remote (env),
;   mesh_peer_swap (mesh_swap), mesh_discovery .bss exports.
; ==============================================================================
%include "concrete.inc"

extern dns_build_query
extern dns_parse_mesh_peers
extern dns_qbuf
extern peer_staging_buf
extern mesh_host_ptr
extern mesh_host_len
extern addr_remote
extern mesh_peer_swap
extern dns_fd
extern dns_timer_fd
extern active_txid
extern mesh_dns_addr

%define DNS_QBUF_CAP    512
%define DNS_RX_SIZE     512

section .bss
alignb 8
dns_rx_buf: resb DNS_RX_SIZE   ; CoreDNS reply landing buffer
txid_buf:   resw 1             ; getrandom scratch for the 16-bit TXID
tfd_count:  resq 1             ; timerfd expiration counter drain

section .text
global mesh_timer_tick
global mesh_dns_reply

; ---- mesh_timer_tick: drain expiry, roll TXID, send the Type-A query ----------
mesh_timer_tick:
    ; Drain the 8-byte expiration counter so the timerfd can fire again
    mov rax, SYS_READ
    mov rdi, [dns_timer_fd]
    mov rsi, tfd_count
    mov rdx, 8
    syscall

    ; Fresh 16-bit transaction id from the kernel CSPRNG
    mov rax, SYS_GETRANDOM
    mov rdi, txid_buf
    mov rsi, 2
    xor edx, edx
    syscall
    movzx eax, word [txid_buf]          ; host byte order (random either way)
    mov [active_txid], ax

    ; Build the query into the dns_qbuf staging (owned by dns_mesh_parse)
    push rax                            ; RSP % 16 == 0 for the helper call
    mov rdi, dns_qbuf
    mov esi, DNS_QBUF_CAP
    mov rdx, [mesh_host_ptr]
    mov rcx, [mesh_host_len]
    mov r8d, eax                        ; TXID in host byte order
    call dns_build_query
    mov r11d, eax                       ; query length (before pad pop)
    pop rax
    test r11d, r11d
    jle .tick_done                      ; build failed: stay silent this tick

    ; Non-blocking send; EAGAIN/ENETUNREACH never stall the epoll loop
    mov rax, SYS_SENDTO
    mov rdi, [dns_fd]
    mov rsi, dns_qbuf
    mov edx, r11d
    mov r10d, MSG_DONTWAIT
    mov r8, mesh_dns_addr
    mov r9d, 16
    syscall
.tick_done:
    ret

; ---- mesh_dns_reply: parse, then filter + hot-swap ----------------------------
mesh_dns_reply:
    mov rax, SYS_RECVFROM
    mov rdi, [dns_fd]
    mov rsi, dns_rx_buf
    mov rdx, DNS_RX_SIZE
    mov r10d, MSG_DONTWAIT
    xor r8d, r8d
    xor r9d, r9d
    syscall
    cmp rax, 0
    jle .done_keep                      ; EAGAIN / spurious wakeup: keep table

    ; Pad push aligns RSP for the parser call (RSI = reply length)
    mov rsi, rax
    push rax
    mov rdi, dns_rx_buf
    movzx edx, word [active_txid]       ; TXID we sent this cycle
    mov rcx, peer_staging_buf
    movzx r8d, word [addr_remote + 2]   ; CONCRETE_PORT big-endian
    call dns_parse_mesh_peers
    pop rdx
    cmp eax, -1
    je .done_keep                       ; malformed reply: previous table wins
    mov edi, eax                        ; parsed count for the hot-swap
    call mesh_peer_swap
.done_keep:
    ret
