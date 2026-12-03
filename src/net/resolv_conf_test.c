/**
 * Unit Test for: resolv_conf.asm (resolv_conf_nameserver)
 * Build & Run (Foreground only, clean temp artifacts):
 *   nasm -f elf64 -I src/ src/net/resolv_conf.asm -o /tmp/resolv_conf.o && \
 *   gcc -no-pie -Wall -Wextra src/net/resolv_conf_test.c /tmp/resolv_conf.o \
 *       -o /tmp/resolv_conf_test && /tmp/resolv_conf_test && \
 *   rm -f /tmp/resolv_conf.o /tmp/resolv_conf_test
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <assert.h>

extern uint32_t resolv_conf_nameserver(const char *buf, size_t len);

static uint32_t parse(const char *s) {
    return resolv_conf_nameserver(s, strlen(s));
}

int main(void) {
    /* Nominal: the primary nameserver is returned in network byte order. */
    assert(parse("nameserver 10.0.0.53\n") == 0x3500000Au);

    /* Leading blanks and tab separators are accepted. */
    assert(parse("  nameserver\t192.168.1.1\n") == 0x0101A8C0u);

    /* Comments, blank lines and inline comments are ignored. */
    assert(parse("# generated\n; note\n\n"
                 "nameserver 8.8.8.8 # cloudflare\n") == 0x08080808u);

    /* First nameserver wins over later entries. */
    assert(parse("nameserver 1.1.1.1\nnameserver 8.8.8.8\n") == 0x01010101u);

    /* An IPv6 entry is skipped and the next IPv4 entry is used. */
    assert(parse("nameserver ::1\nnameserver 172.16.0.9\n") == 0x090010ACu);

    /* No trailing newline on the last line. */
    assert(parse("nameserver 10.1.2.3") == 0x0302010Au);

    /* Absent nameserver -> failure sentinel. */
    assert(parse("search example.com\noptions ndots:2\n") == 0);
    assert(parse("") == 0);
    assert(resolv_conf_nameserver(NULL, 0) == 0);

    /* Malformed quads never fault and never yield a usable address. */
    assert(parse("nameserver 10.0.0\n") == 0);
    assert(parse("nameserver 10.0.0.256\n") == 0);
    assert(parse("nameserver 10.0.0.1.2\n") == 0);
    assert(parse("nameserver 0.0.0.0\n") == 0);

    /* Keyword prefix must be a full token, not "nameservers". */
    assert(parse("nameservers 1.2.3.4\n") == 0);

    printf("[PASS] resolv_conf_test.c\n");
    return 0;
}
