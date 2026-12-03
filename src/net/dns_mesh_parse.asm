; ==============================================================================
; FILE: dns_mesh_parse.asm
; MODULE: dns_parse_mesh_peers
; MODULE TYPE: Pure
; SUBSYSTEM: /src/net (Story 2.2, Epic 2)
; ARCH / DIALECT: x86_64 NASM / System V AMD64 ABI
; CALLING CONVENTION: System V AMD64 ABI
; ==============================================================================
; PURPOSE: Parse a DNS response behind a Kubernetes Headless Service:
;   every A/IN record becomes a 16-byte sockaddr_in peer entry; CNAME/AAAA/
;   other types and 0.0.0.0 are skipped; results cap at MAX_MESH_PEERS.
; INPUTS: RDI=response, RSI=len, EDX=txid (host), RCX=peer buffer (64 x 16B),
;   R8D=UDP port network order. OUTPUTS: EAX=0..64 peers or -1 malformed
;   (caller keeps previous table). FLAGS clobbered.
; CLOBBERS: RAX, RCX, RDX, RSI, RDI, R8-R11. PRESERVED: RBX, RBP, R12-R15.
; STACK: 3 pushes align RSP at each dns_skip_name call. Externs: none
;   (bounded name walker composed via single-unit %include below).
; ==============================================================================
%include "config.inc"
%include "net/dns_defs.inc"
default rel

%define MAX_MESH_PEERS    64
%define AF_INET_WIRE      2

section .bss
alignb 16
dns_qbuf:         resb 512     ; pre-built mesh query; only TXID mutates per tick
alignb 64
peer_staging_buf: resb 1024    ; 64 x 16-byte sockaddr_in discovery staging

section .text
global dns_parse_mesh_peers
global dns_qbuf
global peer_staging_buf

dns_parse_mesh_peers:
    mov     r11, rdi                    ; stable base pointer for header fields
    cmp     rsi, DNS_MIN_LEN
    jb      .fail
    movzx   eax, word [r11 + DNS_ID_OFF]
    rol     ax, 8                       ; network -> host byte order
    cmp     ax, dx
    jne     .fail                       ; stale or spoofed transaction id
    movzx   eax, word [r11 + DNS_FLAGS_OFF]
    rol     ax, 8
    test    eax, DNS_FLAGS_QR
    jz      .fail                       ; QR=0 is a query, not a response
    and     eax, DNS_FLAGS_RCODE
    jnz     .fail                       ; NXDOMAIN / SERVFAIL / REFUSED
    push    rbx                         ; RBX = peer buffer (skip_name clobbers RCX)
    push    r12                         ; R12 = peer count
    push    r15                         ; R15 = sin_port in network byte order
    xor     r12d, r12d
    mov     r15d, r8d
    mov     rbx, rcx
    lea     r8, [r11 + rsi]             ; end pointer (exclusive)
    movzx   r9d, word [r11 + DNS_QDCOUNT_OFF]
    rol     r9w, 8
    lea     r10, [r11 + DNS_HDR_LEN]    ; cursor
    test    r9d, r9d
    jz      .answers
.question_loop:
    mov     rdi, r10
    mov     rsi, r8
    call    dns_skip_name
    test    rax, rax
    jz      .fail_all
    lea     r10, [rax + DNS_TAIL_LEN]   ; QTYPE + QCLASS
    cmp     r10, r8
    ja      .fail_all
    dec     r9d
    jnz     .question_loop
.answers:
    movzx   r9d, word [r11 + DNS_ANCOUNT_OFF]
    rol     r9w, 8
    test    r9d, r9d
    jz      .done_all                   ; zero answers: valid empty mesh
    ; R11 is free from here on: every header field has been consumed
.answer_loop:
    mov     rdi, r10
    mov     rsi, r8
    call    dns_skip_name
    test    rax, rax
    jz      .fail_all
    lea     r10, [rax + DNS_RR_FIXED_LEN]
    cmp     r10, r8
    ja      .fail_all
    movzx   edx, word [rax]             ; TYPE
    rol     dx, 8
    cmp     dx, DNS_TYPE_A
    jne     .skip_rr
    movzx   edx, word [rax + 2]         ; CLASS
    rol     dx, 8
    cmp     dx, DNS_CLASS_IN
    jne     .skip_rr
    movzx   edx, word [rax + DNS_RDLEN_OFF]
    rol     dx, 8
    cmp     dx, DNS_IP_LEN
    jne     .skip_rr
    lea     r11, [rax + DNS_RR_FIXED_LEN]  ; RDATA pointer
    lea     rax, [r11 + DNS_IP_LEN]
    cmp     rax, r8
    ja      .fail_all                   ; truncated RDATA
    mov     eax, [r11]                  ; wire bytes -> sin_addr dword
    test    eax, eax
    jz      .skip_rr                    ; 0.0.0.0 is not a usable peer
    cmp     r12d, MAX_MESH_PEERS
    jae     .skip_rr                    ; capacity cap: validate, don't write
    mov     rdx, r12
    shl     rdx, 4                      ; peer_index * sizeof(sockaddr_in)
    mov     word [rbx + rdx], AF_INET_WIRE
    mov     [rbx + rdx + 2], r15w       ; sin_port (big-endian)
    mov     [rbx + rdx + 4], eax        ; sin_addr
    mov     qword [rbx + rdx + 8], 0    ; sin_zero
    inc     r12d
.skip_rr:
    movzx   edx, word [r10 - 2]         ; RDLENGTH sits at cursor - 2
    rol     dx, 8
    lea     r10, [r10 + rdx]            ; skip this RRDATA payload
    cmp     r10, r8
    ja      .fail_all
    dec     r9d
    jnz     .answer_loop
.done_all:
    mov     eax, r12d
    pop     r15
    pop     r12
    pop     rbx
    ret
.fail_all:
    mov     eax, -1
    pop     r15
    pop     r12
    pop     rbx
    ret
.fail:
    mov     eax, -1                     ; malformed before any register state
    ret

; Bounded name walker composed via single-unit %include (no extern).
; assemblable (single-unit include, no cross-object `extern`).
%include "net/dns_name_skip.asm"
