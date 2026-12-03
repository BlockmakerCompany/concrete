/**
 * Unit Test for: dns_parse.asm (dns_parse_response)
 * Build & Run (Foreground only, clean temp artifacts):
 *   nasm -f elf64 -I src/ src/net/dns_parse.asm -o /tmp/dns_parse.o && \
 *   gcc -no-pie -Wall -Wextra src/net/dns_parse_test.c /tmp/dns_parse.o \
 *       -o /tmp/dns_parse_test && /tmp/dns_parse_test && \
 *   rm -f /tmp/dns_parse.o /tmp/dns_parse_test
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <assert.h>

extern uint32_t dns_parse_response(const void *buf, size_t len, uint32_t txid);

#define ID 0xBEEFu
#define QR_OK 0x8180u          /* QR=1, RD=1, RA=1, rcode=0 */
#define IP_BYTES {192, 168, 1, 99}
#define IP_VALUE 0x6301A8C0u   /* the same four bytes read as a LE dword */

static size_t put_header(uint8_t *b, uint16_t flags, uint16_t qd, uint16_t an) {
    b[0] = ID >> 8; b[1] = ID & 0xFF;
    b[2] = flags >> 8; b[3] = flags & 0xFF;
    b[4] = qd >> 8; b[5] = qd & 0xFF;
    b[6] = an >> 8; b[7] = an & 0xFF;
    memset(&b[8], 0, 4);
    return 12;
}

static size_t put_question(uint8_t *b, size_t off) {
    b[off++] = 0x01; b[off++] = 'x'; b[off++] = 0x00;   /* QNAME "x" */
    b[off++] = 0x00; b[off++] = 0x01;                   /* QTYPE A */
    b[off++] = 0x00; b[off++] = 0x01;                   /* QCLASS IN */
    return off;
}

static size_t put_rr(uint8_t *b, size_t off, int compress, uint16_t type,
                     uint16_t cls, const uint8_t *rdata, uint16_t rdlen) {
    if (compress) {
        b[off++] = 0xC0; b[off++] = 0x0C;               /* ptr to QNAME @12 */
    } else {
        b[off++] = 0x01; b[off++] = 'x'; b[off++] = 0x00;
    }
    b[off++] = type >> 8; b[off++] = type & 0xFF;
    b[off++] = cls >> 8;  b[off++] = cls & 0xFF;
    b[off++] = 0; b[off++] = 0; b[off++] = 0; b[off++] = 0;   /* TTL */
    b[off++] = rdlen >> 8; b[off++] = rdlen & 0xFF;
    memcpy(&b[off], rdata, rdlen);
    return off + rdlen;
}

static size_t build_valid(uint8_t *b, uint16_t flags, uint16_t an) {
    static const uint8_t ip[] = IP_BYTES;
    size_t off = put_header(b, flags, 1, an);
    off = put_question(b, off);
    return put_rr(b, off, 1, 1, 1, ip, 4);
}

int main(void) {
    uint8_t b[512];
    size_t n;

    /* Nominal compressed answer. */
    n = build_valid(b, QR_OK, 1);
    assert(dns_parse_response(b, n, ID) == IP_VALUE);

    /* Uncompressed answer name. */
    {
        static const uint8_t ip[] = IP_BYTES;
        size_t off = put_header(b, QR_OK, 1, 1);
        off = put_question(b, off);
        n = put_rr(b, off, 0, 1, 1, ip, 4);
        assert(dns_parse_response(b, n, ID) == IP_VALUE);
    }

    /* CNAME first, then the A record: the walker must skip the CNAME. */
    {
        static const uint8_t cname[] = {0x05, 'a', 'l', 'i', 'a', 's', 0x00};
        static const uint8_t ip[] = IP_BYTES;
        size_t off = put_header(b, QR_OK, 1, 2);
        off = put_question(b, off);
        off = put_rr(b, off, 1, 5, 1, cname, sizeof(cname));
        n = put_rr(b, off, 1, 1, 1, ip, 4);
        assert(dns_parse_response(b, n, ID) == IP_VALUE);
    }

    /* Zero questions but one answer is still a valid reply. */
    {
        static const uint8_t ip[] = IP_BYTES;
        size_t off = put_header(b, QR_OK, 0, 1);
        n = put_rr(b, off, 0, 1, 1, ip, 4);
        assert(dns_parse_response(b, n, ID) == IP_VALUE);
    }

    /* Rejections: rcode, id, QR bit, empty answers, truncation. */
    n = build_valid(b, QR_OK, 1);
    assert(dns_parse_response(b, n, ID + 1) == 0);
    assert(dns_parse_response(b, n - 1, ID) == 0);
    assert(dns_parse_response(b, 16, ID) == 0);
    n = build_valid(b, 0x8183, 1);                  /* NXDOMAIN */
    assert(dns_parse_response(b, n, ID) == 0);
    n = build_valid(b, 0x0100, 1);                  /* QR=0 */
    assert(dns_parse_response(b, n, ID) == 0);
    n = build_valid(b, QR_OK, 0);                   /* ANCOUNT=0 */
    assert(dns_parse_response(b, n, ID) == 0);

    /* Rejections: wrong class, non-4-byte RDATA, unusable address. */
    {
        static const uint8_t ip[] = IP_BYTES;
        static const uint8_t five[] = {192, 168, 1, 99, 7};
        static const uint8_t zero[] = {0, 0, 0, 0};
        size_t off = put_header(b, QR_OK, 1, 1);
        off = put_question(b, off);
        n = put_rr(b, off, 1, 1, 3, ip, 4);         /* QCLASS CH */
        assert(dns_parse_response(b, n, ID) == 0);
        off = put_header(b, QR_OK, 1, 1);
        off = put_question(b, off);
        n = put_rr(b, off, 1, 1, 1, five, 5);
        assert(dns_parse_response(b, n, ID) == 0);
        off = put_header(b, QR_OK, 1, 1);
        off = put_question(b, off);
        n = put_rr(b, off, 1, 1, 1, zero, 4);
        assert(dns_parse_response(b, n, ID) == 0);
    }

    /* Overlong label length byte must not walk past the buffer. */
    {
        size_t off = put_header(b, QR_OK, 1, 1);
        off = put_question(b, off);
        b[off++] = 0x3F;                             /* claims 63 bytes */
        b[off++] = 'x';
        n = off;
        assert(dns_parse_response(b, n, ID) == 0);
    }

    printf("[PASS] dns_parse_test.c\n");
    return 0;
}
