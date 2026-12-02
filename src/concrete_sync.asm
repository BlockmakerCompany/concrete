; src/concrete_sync.asm - Synchronization Logic (Wire Protocol v2 + LWW Guard)
%include "concrete.inc"

; Network and logging procedures
extern net_recv_udp
extern net_send_udp
extern _log_info
extern _log_debug

; Sequence clock + guard (src/sync): HLC stamping, horizon, CAS commit
extern block_seq_table
extern seq_clock_resolve
extern mesh_relay_frame

; Global variables (defined in main/env)
extern shm_ptr, fd_local, fd_remote
extern rx_buffer, tx_buffer, addr_dest
extern msg_local, msg_remote

section .text
    global sync_handle_local
    global sync_handle_remote

; -----------------------------------------------------------------------------
; sync_handle_local: Processes local RAM changes and broadcasts them to the
; cluster as primary (ttl=1) Wire Protocol v2 frames with a stamped sequence.
; -----------------------------------------------------------------------------
sync_handle_local:
    ; 1. Clear the local activation socket
    mov rdi, [abs fd_local]
    mov rsi, rx_buffer
    mov rdx, 1024
    call net_recv_udp

    ; 2. Read Dirty Bitmap
    mov r12, [abs shm_ptr]
    mov rbx, [r12 + OFFSET_DIRTY]
    test rbx, rbx
    jz .clear_and_exit

.scan_bitmap:
    bsf rcx, rbx            ; Find first bit set to 1 (Block ID)
    jz .clear_and_exit
    btr rbx, rcx            ; Clear bit for the next iteration
    push rbx

    ; 3. ASSEMBLE v2 FRAME (80 bytes)
    ; [MAGIC(4)] [TTL(1)] [BLOCK_ID(1)] [FLAGS(2)] [SEQ(8)] [DATA(64)]
    mov dword [abs tx_buffer], FRAME_MAGIC
    mov byte [tx_buffer + FRAME_OFF_TTL], TTL_PRIMARY
    mov [tx_buffer + FRAME_OFF_BLOCK], cl
    mov word [tx_buffer + FRAME_OFF_FLAGS], 0

    ; Stamp seq through the sequence clock (HLC auto-stamp, cluster-orderable)
    mov qword [abs tx_buffer + FRAME_OFF_SEQ], 0

    ; Copy Payload from SHM
    mov rax, rcx
    shl rax, BLOCK_SHIFT
    mov rsi, r12
    add rsi, rax                    ; Source: SHM + Offset
    mov rdi, tx_buffer + FRAME_OFF_PAYLOAD
    mov rcx, BLOCK_SIZE
    cld
    rep movsb

    ; Resolve + CAS-commit the stamped sequence into the table; the same
    ; guard the RX path uses. Single-threaded loop, so the swap cannot lose.
    mov rdi, block_seq_table
    mov rsi, tx_buffer
    call seq_clock_resolve
    test eax, eax
    jnz .pop_next                   ; stale (seq wrapped): skip broadcast

    ; Fan the committed mutation out to the mesh (TTL 1 -> 0 in place)
    mov rsi, tx_buffer
    call mesh_relay_frame

.pop_next:
    pop rbx
    test rbx, rbx
    jnz .scan_bitmap

.clear_and_exit:
    ; Reset the bitmap globally
    mov qword [r12 + OFFSET_DIRTY], 0
    mfence

    mov rsi, msg_local
    call _log_debug                 ; Only report in Debug mode
    ret

; -----------------------------------------------------------------------------
; sync_handle_remote: Receives, VALIDATES, and injects v2 deltas from other
; nodes. The CAS sequence guard runs BEFORE any Shared Memory write.
; -----------------------------------------------------------------------------
sync_handle_remote:
    mov rdi, [fd_remote]
    mov rsi, rx_buffer
    mov rdx, 1024
    call net_recv_udp

    ; VALIDATION 1: exact Wire Protocol v2 frame size
    cmp rax, FRAME_SIZE
    jne .invalid

    ; VALIDATION 2: v2 magic dword ("CONC")
    mov eax, [rx_buffer]
    cmp eax, FRAME_MAGIC
    jne .invalid

    ; VALIDATION 3: TTL hop-flag bound (0=replica, 1=primary, >1 hostile)
    cmp byte [rx_buffer + FRAME_OFF_TTL], TTL_PRIMARY
    ja .invalid

    ; VALIDATION 4 + COMMIT ORDER: sequence clock (HLC auto-stamp, poison
    ; horizon) feeding the LWW CAS guard. Rejects stale, duplicate, and
    ; poisoned frames with zero writes to table or SHM.
    mov rdi, block_seq_table
    mov rsi, rx_buffer
    call seq_clock_resolve
    test eax, eax
    jnz .invalid

    ; COMMIT: copy 64-byte payload into SHM slot (block_id * 64)
    movzx ecx, byte [rx_buffer + FRAME_OFF_BLOCK]
    shl rcx, BLOCK_SHIFT
    mov rdi, [shm_ptr]
    add rdi, rcx
    mov rsi, rx_buffer + FRAME_OFF_PAYLOAD
    mov rcx, BLOCK_SIZE
    cld
    rep movsb
    mfence

    ; Fan primary frames out to the mesh peers (TTL 1 -> 0 in place);
    ; replica frames (ttl=0) return immediately, no broadcast loops.
    mov rsi, rx_buffer
    call mesh_relay_frame

    mov rsi, msg_remote
    call _log_debug                 ; Only report in Debug mode
    ret

.invalid:
    ; Malformed, out-of-bounds, or stale packet: drop silently in registers
    ret
