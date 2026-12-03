/**
 * Unit Test for: dns_qname.asm (dns_build_query)
 * Build & Run (Foreground only, clean temp artifacts):
 *   nasm -f elf64 -I src/ src/net/dns_qname.asm -o /tmp/dns_qname.o && \
 *   gcc -no-pie -Wall -Wextra src/net/dns_qname_test.c /tmp/dns_qname.o \
 *       -o /tmp/dns_qname_test && /tmp/dns_qname_test && \
 *   rm -f /tmp/dns_qname.o /tmp/dns_qname_test
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <assert.h>

extern int32_t dns_build_query(void *dst, uint32_t cap, const char *host,
                               size_t len, uint32_t txid);

#define BUF 512

static int32_t build(uint8_t *buf, uint32_t cap, const char *host,
                     uint32_t txid) {
    return dns_build_query(buf, cap, host, strlen(host), txid);
}

int main(void) {
    uint8_t buf[BUF];
    int32_t n;

    /* Dotted labels: header + \x02my\x06custom\x02kv\x00 + QTYPE/QCLASS. */
    memset(buf, 0xAA, sizeof(buf));
    n = build(buf, BUF, "my.custom.kv", 0x1234);
    assert(n == 30);
    static const uint8_t expect_dotted[] = {
        0x12, 0x34,             /* txid */
        0x01, 0x00,             /* flags: RD */
        0x00, 0x01,             /* QDCOUNT */
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00,  /* AN/NS/ARCOUNT */
        0x02, 'm', 'y',
        0x06, 'c', 'u', 's', 't', 'o', 'm',
        0x02, 'k', 'v',
        0x00,                   /* root label */
        0x00, 0x01,             /* QTYPE A */
        0x00, 0x01              /* QCLASS IN */
    };
    assert(memcmp(buf, expect_dotted, sizeof(expect_dotted)) == 0);
    assert(buf[n] == 0xAA);     /* no byte written past the returned length */

    /* A hyphen is a legal label character: "kv-store" is ONE label. */
    n = build(buf, BUF, "kv-store", 0x0001);
    assert(n == 26);
    assert(buf[12] == 0x08);
    assert(memcmp(&buf[13], "kv-store", 8) == 0);
    assert(buf[21] == 0x00);
    assert(buf[22] == 0x00 && buf[23] == 0x01);
    assert(buf[24] == 0x00 && buf[25] == 0x01);

    /* Single label. */
    n = build(buf, BUF, "localhost", 0);
    assert(n == 27);
    assert(buf[12] == 0x09 && buf[22] == 0x00);

    /* A trailing dot is accepted (FQDN form). */
    n = build(buf, BUF, "a.b.", 0);
    assert(n == 21);
    assert(buf[12] == 0x01 && buf[13] == 'a');
    assert(buf[14] == 0x01 && buf[15] == 'b');
    assert(buf[16] == 0x00);

    /* Exact-capacity fit (12 header + 1 length + 1 char + 1 root + 4 tail). */
    n = build(buf, 19, "x", 0);
    assert(n == 19);

    /* Encoding / bounds failures. */
    assert(dns_build_query(buf, BUF, "", 0, 0) == -1);
    assert(dns_build_query(buf, 18, "x", 1, 0) == -1);
    assert(dns_build_query(buf, BUF, "a..b", 4, 0) == -1);
    assert(dns_build_query(buf, BUF, ".a", 2, 0) == -1);
    char long_label[65];
    memset(long_label, 'a', 64);
    long_label[64] = '\0';
    assert(dns_build_query(buf, BUF, long_label, 64, 0) == -1);

    printf("[PASS] dns_qname_test.c\n");
    return 0;
}
