; src/config.inc - Shared System Constants (la-roca-identity ABI parity)
; Consumed by src/net/* (boot-time DNS stack). Numbers are x86_64 Linux.

; --- Syscalls ---
%define SYS_read          0
%define SYS_write         1
%define SYS_open          2
%define SYS_close         3
%define SYS_time         13
%define SYS_socket       41
%define SYS_sendto       44
%define SYS_recvfrom     45
%define SYS_setsockopt   54
%define SYS_exit         60

; --- Network ---
%define AF_INET           2
%define SOCK_DGRAM        2
%define SOL_SOCKET        1
%define SO_RCVTIMEO      20

; --- Structure Sizes ---
%define SA_SIZE          16    ; sizeof(struct sockaddr_in)
%define TIMEVAL_SIZE     16    ; sizeof(struct timeval)

; --- Clock Sources ---
%define CLOCK_MONOTONIC   1
