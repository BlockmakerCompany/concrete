/**
 * Unit Test for: dns_name_skip.asm (dns_skip_name)
 * Build & Run (Foreground only, clean temp artifacts):
 *   nasm -f elf64 -I src/ src/net/dns_name_skip.asm -o /tmp/dns_name_skip.o && \
 *   gcc -no-pie -Wall -Wextra src/net/dns_name_skip_test.c /tmp/dns_name_skip.o \
 *       -o /tmp/dns_name_skip_test && /tmp/dns_name_skip_test && \
 *   rm -f /tmp/dns_name_skip.o /tmp/dns_name_skip_test
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <assert.h>

extern const uint8_t *dns_skip_name(const uint8_t *start, const uint8_t *end);

static const uint8_t *skip(const uint8_t *b, size_t n) {
    return dns_skip_name(b, b + n);
}

int main(void) {
    /* Plain labels: \x01x\x00 ends right after the root byte. */
    static const uint8_t plain[] = {0x01, 'x', 0x00, 0xAA};
    assert(skip(plain, sizeof(plain)) == plain + 3);

    /* Multi-label dotted name. */
    static const uint8_t dotted[] = {0x02, 'm', 'y', 0x02, 'k', 'v', 0x00, 0xAA};
    assert(skip(dotted, sizeof(dotted)) == dotted + 7);

    /* Root-only name consumes one byte. */
    static const uint8_t root[] = {0x00, 0xAA};
    assert(skip(root, sizeof(root)) == root + 1);

    /* Compression pointer terminates the name in two bytes. */
    static const uint8_t ptr[] = {0xC0, 0x0C, 0xAA};
    assert(skip(ptr, sizeof(ptr)) == ptr + 2);

    /* Labels followed by a compression pointer. */
    static const uint8_t mixed[] = {0x01, 'x', 0xC0, 0x0C};
    assert(skip(mixed, sizeof(mixed)) == mixed + 4);

    /* Malformed / truncated inputs return 0 instead of walking out of bounds. */
    static const uint8_t trunc_label[] = {0x05, 'a', 'b'};
    assert(skip(trunc_label, sizeof(trunc_label)) == NULL);
    static const uint8_t trunc_ptr[] = {0xC0};
    assert(skip(trunc_ptr, sizeof(trunc_ptr)) == NULL);
    static const uint8_t huge_label[] = {0x40, 'a'};
    assert(skip(huge_label, sizeof(huge_label)) == NULL);
    assert(skip(plain, 0) == NULL);

    printf("[PASS] dns_name_skip_test.c\n");
    return 0;
}
