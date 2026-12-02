/**
 * Unit Test for: src/net/dns_mesh_parse.asm (dns_parse_mesh_peers)
 * Build & Run (Foreground only, clean temp artifacts):
 *   nasm -f elf64 -I src/ src/net/dns_mesh_parse.asm -o /tmp/dns_mesh_parse.o && \
 *   gcc -no-pie -Wall -Wextra src/net/dns_mesh_parse_test.c /tmp/dns_mesh_parse.o \
 *       -o /tmp/dns_mesh_parse_test && /tmp/dns_mesh_parse_test && \
 *   rm -f /tmp/dns_mesh_parse.o /tmp/dns_mesh_parse_test
 *
 * The query builder (dns_build_query / dns_qname.asm) is unit-tested in
 * dns_qname_test.c; T2.2.2's strace sendto wire check lands with Story 2.3,
 * when the engine actually transmits the query.
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>

#define MAX_MESH_PEERS 64
#define PEER_ENTRY     16

extern int32_t dns_parse_mesh_peers(const uint8_t *buf, size_t len,
                                    uint16_t txid, void *peers,
                                    uint16_t port_be);

#define PORT_BE 0x1F90  /* htons(8080): wire bytes 0x90 0x1F */

static uint8_t peers[MAX_MESH_PEERS * PEER_ENTRY];

static void reset_peers(void) { memset(peers, 0, sizeof(peers)); }

/* RFC 1035 header: id BE, QR=1 + rcode, QDCOUNT/ANCOUNT BE, NS/AR = 0 */
static size_t hdr(uint8_t *p, uint16_t txid, uint8_t rcode, uint16_t an) {
    p[0] = (uint8_t)(txid >> 8); p[1] = (uint8_t)txid;
    p[2] = 0x80;                                  /* QR=1 (byte 2: high flags) */
    p[3] = rcode & 0x0F;                          /* RCODE lives in byte 3 */
    p[4] = 0x00; p[5] = 0x01;                      /* QDCOUNT = 1 */
    p[6] = (uint8_t)(an >> 8); p[7] = (uint8_t)an;
    p[8] = p[9] = p[10] = p[11] = 0x00;
    return 12;
}

/* question: \x0dconcrete-mesh\x00 + QTYPE A + QCLASS IN */
static size_t question(uint8_t *p) {
    static const uint8_t q[] = {
        0x0D, 'c', 'o', 'n', 'c', 'r', 'e', 't', 'e', '-', 'm', 'e', 's', 'h',
        0x00, 0x00, 0x01, 0x00, 0x01
    };
    memcpy(p, q, sizeof(q));
    return sizeof(q);
}

/* full-name resource record (name_wire includes length prefixes + root) */
static size_t rr(uint8_t *p, const uint8_t *name, size_t namelen,
                 uint16_t type, const uint8_t *rdata, size_t rdlen) {
    memcpy(p, name, namelen);
    p += namelen;
    *p++ = (uint8_t)(type >> 8); *p++ = (uint8_t)type;   /* TYPE big-endian */
    *p++ = 0x00; *p++ = 0x01;                            /* CLASS IN */
    *p++ = 0x00; *p++ = 0x00; *p++ = 0x00; *p++ = 0x00;  /* TTL */
    *p++ = (uint8_t)(rdlen >> 8); *p++ = (uint8_t)rdlen; /* RDLENGTH */
    memcpy(p, rdata, rdlen);
    return namelen + 10 + rdlen;
}

static const uint8_t name_full[] = {
    0x0D, 'c', 'o', 'n', 'c', 'r', 'e', 't', 'e', '-', 'm', 'e', 's', 'h', 0x00
};
static const uint8_t name_ptr[] = { 0xC0, 0x0C };  /* compression -> offset 12 */

static size_t rr_a(uint8_t *p, const uint8_t *name, size_t namelen,
                   uint8_t a, uint8_t b, uint8_t c, uint8_t d) {
    uint8_t ip[4] = { a, b, c, d };
    return rr(p, name, namelen, 1, ip, 4);
}

static size_t rr_cname(uint8_t *p, const uint8_t *name, size_t namelen) {
    return rr(p, name, namelen, 5, name_ptr, 2);
}

/* sockaddr_in slot check: AF_INET LE, port BE, addr BE, zero pad */
static void check_peer(int idx, uint8_t a, uint8_t b, uint8_t c, uint8_t d) {
    const uint8_t *e = peers + idx * PEER_ENTRY;
    if (e[0] != 0x02 || e[1] != 0x00) { puts("FAIL af"); __builtin_exit(1); }
    if (e[2] != 0x90 || e[3] != 0x1F) { puts("FAIL port"); __builtin_exit(1); }
    if (e[4] != a || e[5] != b || e[6] != c || e[7] != d) {
        puts("FAIL addr"); __builtin_exit(1);
    }
    for (int i = 8; i < 16; i++)
        if (e[i] != 0x00) { puts("FAIL sin_zero"); __builtin_exit(1); }
}

static void eq(int32_t got, int32_t want, const char *what) {
    if (got != want) {
        printf("FAIL %s: got %d want %d\n", what, got, want);
        __builtin_exit(1);
    }
}

static void test_single_a_record(void) {
    uint8_t buf[128];
    size_t n = hdr(buf, 0x1234, 0, 1);
    n += question(buf + n);
    n += rr_a(buf + n, name_full, sizeof(name_full), 10, 0, 0, 1);
    reset_peers();
    eq(dns_parse_mesh_peers(buf, n, 0x1234, peers, PORT_BE), 1, "single-a");
    check_peer(0, 10, 0, 0, 1);
}

static void test_cname_and_multi_a_compressed(void) {
    /* AC2: ANCOUNT=5 -> 1 CNAME skipped + 4 A peers extracted */
    uint8_t buf[256];
    size_t n = hdr(buf, 0xBEEF, 0, 5);
    n += question(buf + n);
    n += rr_cname(buf + n, name_full, sizeof(name_full));
    n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 10, 244, 1, 5);
    n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 10, 244, 1, 6);
    n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 10, 244, 1, 7);
    n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 10, 244, 1, 8);
    reset_peers();
    eq(dns_parse_mesh_peers(buf, n, 0xBEEF, peers, PORT_BE), 4, "cname+4a");
    check_peer(0, 10, 244, 1, 5);
    check_peer(1, 10, 244, 1, 6);
    check_peer(2, 10, 244, 1, 7);
    check_peer(3, 10, 244, 1, 8);
}

static void test_capacity_cap_at_64(void) {
    uint8_t buf[2048];  /* 70 A records x 16B + header/question: needs > 1151B */
    size_t n = hdr(buf, 0x4242, 0, 70);
    n += question(buf + n);
    for (int i = 0; i < 70; i++)
        n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 10, 0, 0, (uint8_t)(i + 1));
    reset_peers();
    eq(dns_parse_mesh_peers(buf, n, 0x4242, peers, PORT_BE), 64, "cap-64");
    check_peer(63, 10, 0, 0, 64);   /* first 64 in wire order */
    /* slot 64 must be untouched (sentinel pre-fill) */
    if (peers[64 * PEER_ENTRY] != 0x00) { puts("FAIL overflow"); __builtin_exit(1); }
}

static void test_hostile_replies_preserve_buffer(void) {
    uint8_t buf[128];
    reset_peers();
    memset(peers, 0x5A, sizeof(peers));             /* sentinel */

    /* NXDOMAIN (rcode 3) */
    size_t n = hdr(buf, 0x1111, 3, 1);
    n += question(buf + n);
    n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 1, 1, 1, 1);
    eq(dns_parse_mesh_peers(buf, n, 0x1111, peers, PORT_BE), -1, "nxdomain");

    /* wrong transaction id */
    n = hdr(buf, 0x2222, 0, 1);
    n += question(buf + n);
    eq(dns_parse_mesh_peers(buf, n, 0x3333, peers, PORT_BE), -1, "txid");

    /* truncated RDATA: RDLENGTH says 4 but packet ends right after the fixed part */
    n = hdr(buf, 0x4444, 0, 1);
    n += question(buf + n);
    n += rr(buf, name_ptr, sizeof(name_ptr), 1, (const uint8_t *)"", 0);
    /* pad a fake RDLENGTH=4 claim by rewriting it */
    buf[n - 2] = 0x00; buf[n - 1] = 0x04;
    eq(dns_parse_mesh_peers(buf, n, 0x4444, peers, PORT_BE), -1, "truncated");

    /* truncated name: record cut before the root byte */
    n = hdr(buf, 0x5555, 0, 1);
    n += question(buf + n);
    buf[n++] = 0x0D; memcpy(buf + n, "concrete-mesh", 13); n += 13;
    eq(dns_parse_mesh_peers(buf, n, 0x5555, peers, PORT_BE), -1, "cut-name");

    /* QR=0 (a query, not a response) */
    n = hdr(buf, 0x6666, 0, 1);
    buf[2] = 0x00;                                   /* clear QR */
    n += question(buf + n);
    eq(dns_parse_mesh_peers(buf, n, 0x6666, peers, PORT_BE), -1, "qr0");

    /* nothing wrote into the peer buffer on any failure path */
    for (size_t i = 0; i < sizeof(peers); i++)
        if (peers[i] != 0x5A) { puts("FAIL buffer clobbered"); __builtin_exit(1); }
}

static void test_zero_and_unusable_records_skipped(void) {
    uint8_t buf[256];

    /* ANCOUNT = 0: valid response, empty mesh */
    size_t n = hdr(buf, 0x7777, 0, 0);
    n += question(buf + n);
    reset_peers();
    eq(dns_parse_mesh_peers(buf, n, 0x7777, peers, PORT_BE), 0, "ancount0");

    /* 0.0.0.0 A record skipped, AAAA skipped, real A kept */
    n = hdr(buf, 0x8888, 0, 3);
    n += question(buf + n);
    n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 0, 0, 0, 0);
    uint8_t junk16[16] = {0};
    n += rr(buf + n, name_ptr, sizeof(name_ptr), 28, junk16, 16);   /* AAAA */
    n += rr_a(buf + n, name_ptr, sizeof(name_ptr), 192, 168, 7, 9);
    eq(dns_parse_mesh_peers(buf, n, 0x8888, peers, PORT_BE), 1, "skip-junk");
    check_peer(0, 192, 168, 7, 9);
}

int main(void) {
    test_single_a_record();
    test_cname_and_multi_a_compressed();
    test_capacity_cap_at_64();
    test_hostile_replies_preserve_buffer();
    test_zero_and_unusable_records_skipped();
    printf("[PASS] dns_mesh_parse_test.c\n");
    return 0;
}
