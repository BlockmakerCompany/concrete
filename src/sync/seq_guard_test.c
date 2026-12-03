/**
 * Unit Test for: src/sync/seq_guard.asm (Pure module)
 * Build & Run (Foreground only, clean temp artifacts):
 *   nasm -f elf64 -I src/ src/sync/seq_guard.asm -o /tmp/seq_guard.o && \
 *   gcc -no-pie -Wall -Wextra src/sync/seq_guard_test.c /tmp/seq_guard.o \
 *       -o /tmp/seq_guard_test && /tmp/seq_guard_test && \
 *   rm -f /tmp/seq_guard.o /tmp/seq_guard_test
 */
#include <stdio.h>
#include <stdint.h>
#include <string.h>

#define FRAME_SIZE        80
#define FRAME_OFF_TTL     4
#define FRAME_OFF_BLOCK   5
#define FRAME_OFF_FLAGS   6
#define FRAME_OFF_SEQ     8
#define FRAME_OFF_PAYLOAD 16
#define BLOCK_LAST        63
#define BLOCK_COUNT       64

#define SEQ_GUARD_OK          0
#define SEQ_GUARD_STALE      -1
#define SEQ_GUARD_ERR_BLOCK  -2

extern int32_t seq_guard_commit(const uint64_t *table, const uint8_t *frame);
extern uint64_t block_seq_table[BLOCK_COUNT];

/* Build an 80-byte v2 frame: magic "CONC", ttl, block_id, flags, seq, payload */
static void build_frame(uint8_t *frame, uint8_t ttl, uint8_t block_id,
                        uint64_t seq, const char *payload)
{
    memset(frame, 0, FRAME_SIZE);
    frame[0] = 'C'; frame[1] = 'O'; frame[2] = 'N'; frame[3] = 'C';
    frame[FRAME_OFF_TTL] = ttl;
    frame[FRAME_OFF_BLOCK] = block_id;
    memcpy(frame + FRAME_OFF_PAYLOAD, payload, strlen(payload));
    for (int i = 0; i < 8; i++)
        frame[FRAME_OFF_SEQ + i] = (uint8_t)(seq >> (8 * i));
}

static uint64_t table[BLOCK_COUNT] __attribute__((aligned(64)));

static void test_nominal_monotonic_accept(void) {
    uint8_t frame[FRAME_SIZE];
    memset(table, 0, sizeof(table));

    /* First write: seq 100 vs current 0 -> accepted */
    build_frame(frame, 1, 7, 100, "V100");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_OK) { puts("FAIL nominal-1"); __builtin_exit(1); }
    if (table[7] != 100) { puts("FAIL nominal-1 table"); __builtin_exit(1); }

    /* Second write: strictly fresher 101 -> accepted */
    build_frame(frame, 1, 7, 101, "V101");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_OK) { puts("FAIL nominal-2"); __builtin_exit(1); }
    if (table[7] != 101) { puts("FAIL nominal-2 table"); __builtin_exit(1); }
}

static void test_stale_and_duplicate_rejection(void) {
    uint8_t frame[FRAME_SIZE];
    memset(table, 0, sizeof(table));
    table[7] = 101;

    /* Exact duplicate (seq == current) must be rejected */
    build_frame(frame, 0, 7, 101, "DUP");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_STALE) { puts("FAIL dup"); __builtin_exit(1); }

    /* Delayed out-of-order packet (seq < current) must be rejected */
    build_frame(frame, 0, 7, 99, "OLD");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_STALE) { puts("FAIL old"); __builtin_exit(1); }

    if (table[7] != 101) { puts("FAIL stale mutated table"); __builtin_exit(1); }
}

static void test_block_bounds_guillotine(void) {
    uint8_t frame[FRAME_SIZE];

    /* block_id 64 is out of range and must be rejected without table access */
    build_frame(frame, 1, 64, 9000, "OOB");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_ERR_BLOCK) { puts("FAIL oob-64"); __builtin_exit(1); }

    /* block_id 255 must be rejected as well */
    build_frame(frame, 1, 255, 9001, "OOB");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_ERR_BLOCK) { puts("FAIL oob-255"); __builtin_exit(1); }
}

static void test_block_isolation_and_zero_seq(void) {
    uint8_t frame[FRAME_SIZE];
    memset(table, 0, sizeof(table));

    /* Block 12 accepts seq 1 independently of block 7's state */
    build_frame(frame, 1, 12, 1, "ISO");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_OK) { puts("FAIL iso"); __builtin_exit(1); }
    if (table[12] != 1 || table[7] != 0) { puts("FAIL iso table"); __builtin_exit(1); }

    /* seq_id 0 on a fresh block (current 0) is stale: 0 <= 0 */
    build_frame(frame, 1, 20, 0, "ZERO");
    if (seq_guard_commit(table, frame) != SEQ_GUARD_STALE) { puts("FAIL zero"); __builtin_exit(1); }
}

int main(void) {
    test_nominal_monotonic_accept();
    test_stale_and_duplicate_rejection();
    test_block_bounds_guillotine();
    test_block_isolation_and_zero_seq();
    (void)block_seq_table; /* engine links the .bss table; tests use a local one */
    printf("[PASS] seq_guard_test.c\n");
    return 0;
}
