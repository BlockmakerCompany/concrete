; src/concrete.inc - Concrete Global Definitions

; --- x86_64 Syscalls ---
%define SYS_READ        0
%define SYS_WRITE       1
%define SYS_OPEN        2
%define SYS_CLOSE       3
%define SYS_MMAP        9
%define SYS_SOCKET      41
%define SYS_CONNECT     42
%define SYS_SENDTO      44
%define SYS_RECVFROM    45
%define SYS_BIND        49
%define SYS_GETSOCKNAME 51
%define SYS_EXIT        60
%define SYS_FTRUNCATE   77
%define SYS_CLOCK_GETTIME 228
%define SYS_EPOLL_WAIT  232
%define SYS_EPOLL_CTL   233
%define SYS_EPOLL_CREATE1 291
%define SYS_TIMERFD_CREATE 283
%define SYS_TIMERFD_SETTIME 286
%define SYS_GETRANDOM   318

; --- Socket / timer flags ---
%define SOCK_NONBLOCK   2048
%define SOCK_CLOEXEC    524288
%define TFD_NONBLOCK    2048
%define TFD_CLOEXEC     524288
%define MSG_DONTWAIT    0x40
%define AF_INET         2
%define SOCK_DGRAM      2

; --- Epoll event tags (epoll_data.u64 dispatch keys) ---
%define TAG_LOCAL       1       ; fd_local: IPC trigger wake-ups
%define TAG_REMOTE      2       ; fd_remote: cluster ingestion (hot path)
%define TAG_DNS_TIMER   3       ; dns_timer_fd: mesh refresh tick
%define TAG_DNS_UDP     4       ; dns_fd: CoreDNS replies

; --- Mesh discovery (Story 2.3) ---
%define DNS_PORT_BE     0x3500  ; htons(53) as stored in sin_port
%define LOOPBACK_BE     0x0100007F
%define DNS_INITIAL_FIRE_NS 1000000  ; first tick fires 1ms after boot
%define DEFAULT_DNS_INTERVAL 5       ; seconds between mesh refresh ticks

; --- Concrete Constants ---
%define SHM_SIZE        4096
%define PORT_SYNC       8080    ; Port for communicating with other nodes (Cluster)
%define PORT_LOCAL      8081    ; Port for the App to wake up the Agent

; --- Epoll Constants ---
%define EPOLL_CTL_ADD   1
%define EPOLLIN         1       ; Bit 0: Data available to read

; --- Shared Memory Offsets ---
%define OFFSET_SEM      0       ; 4 bytes
%define OFFSET_DIRTY    8       ; 8 bytes (64 bits for 64 blocks)
%define BLOCK_SIZE      64      ; Each block is 64 bytes long
%define BLOCK_LAST      63      ; Highest valid block index (0..63)
%define BLOCK_COUNT     64      ; Total number of blocks in the slab
%define BLOCK_SHIFT     6       ; log2(BLOCK_SIZE): offset = block_id << 6

; --- Wire Protocol v2 Frame (80 bytes, cache-aligned) ---
%define FRAME_SIZE          80
%define FRAME_MAGIC         0x434E4F43  ; LE dword of wire bytes "CONC"
%define FRAME_OFF_TTL       4           ; 1B: hop flag (0=replica, 1=primary)
%define FRAME_OFF_BLOCK     5           ; 1B: block_id (0..63)
%define FRAME_OFF_FLAGS     6           ; 2B: reserved (0x0000)
%define FRAME_OFF_SEQ       8           ; 8B: 64-bit monotonic sequence id
%define FRAME_OFF_PAYLOAD   16          ; 64B: raw application data
%define TTL_REPLICA         0           ; Internal replica: local SHM write only
%define TTL_PRIMARY         1           ; Primary ingress: eligible for fan-out

; --- Sequence Guard Return Codes ---
%define SEQ_GUARD_OK         0          ; Frame committed atomically
%define SEQ_GUARD_STALE     -1          ; incoming_seq <= current_seq: drop
%define SEQ_GUARD_ERR_BLOCK -2          ; block_id > BLOCK_LAST: drop

; --- Sequence Clock (Story 1.2) ---
%define CLOCK_MONOTONIC    1
%define NSEC_PER_SEC        1000000000
%define DEFAULT_MAX_SEQ_JUMP 60000000000 ; 60s anti-replay horizon (ns)
%define SEQ_CLOCK_INVALID   -3          ; ttl=0 with seq_id=0: drop
%define SEQ_CLOCK_HORIZON   -4          ; jump beyond MAX_SEQ_JUMP: drop