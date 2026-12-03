; src/net/dns_defs.inc - Shared RFC 1035 constants for the DNS subsystem
; Consumed by src/net mesh modules (la-roca-identity ABI parity).

%define DNS_HDR_LEN       12
%define DNS_MIN_LEN       (DNS_HDR_LEN + 5)
%define DNS_ID_OFF        0
%define DNS_FLAGS_OFF     2
%define DNS_QDCOUNT_OFF   4
%define DNS_ANCOUNT_OFF   6
%define DNS_TAIL_LEN      4            ; QTYPE + QCLASS (question trailer)
%define DNS_FLAGS_QR      0x8000
%define DNS_FLAGS_RD_WIRE 0x0001       ; htons(0x0100): RD=1 on the wire
%define DNS_ONE_WIRE      0x0100       ; htons(1): QDCOUNT/QTYPE/QCLASS
%define DNS_FLAGS_RCODE   0x000F
%define DNS_TYPE_A        1
%define DNS_CLASS_IN      1
%define DNS_IP_LEN        4
%define DNS_LABEL_MAX     63
%define DNS_NAME_MAX      255
%define DNS_RR_FIXED_LEN  10           ; TYPE(2)+CLASS(2)+TTL(4)+RDLENGTH(2)
%define DNS_RDLEN_OFF     8
%define DNS_PORT_BE       0x3500       ; htons(53) as stored in sin_port
%define DNS_NS_BUF_SIZE   4096
%define DNS_BUF_SIZE      512          ; classic UDP DNS payload ceiling
%define CHAR_DOT          '.'
