#!/usr/bin/env python3
"""T1.2.2 - Poison Horizon Guillotine (tests/unit/test_poison_horizon.py).

A poisoned future stamp (seq_id = 0xFFFFFFFFFFFFFFFF) must be dropped in
registers without freezing the block: the next legitimate sequence must
still be accepted. Also checks the exact horizon boundary.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from harness import Engine, build_frame, read_shm, fresh_shm, wait_drain  # noqa: E402

BLOCK = 12
MAX_SEQ_JUMP = 60_000_000_000  # engine default


def main():
    fresh_shm()
    with Engine() as engine:
        # 1. Baseline: seq 1000 accepted on a fresh block
        engine.send(build_frame(BLOCK, seq=1000, ttl=1, payload=b"GOOD_1000"))
        wait_drain()
        assert read_shm(BLOCK)[:9] == b"GOOD_1000", "baseline write rejected"

        # 2. Poison: 0xFFFFFFFFFFFFFFFF must be guillotined
        engine.send(build_frame(BLOCK, seq=0xFFFFFFFFFFFFFFFF, ttl=1,
                                payload=b"POISON"))
        wait_drain()
        assert read_shm(BLOCK)[:9] == b"GOOD_1000", "poison stamp was applied"

        # 3. Exactly beyond the horizon is rejected too
        engine.send(build_frame(BLOCK, seq=1000 + MAX_SEQ_JUMP + 1, ttl=1,
                                payload=b"TOO_FAR"))
        wait_drain()
        assert read_shm(BLOCK)[:9] == b"GOOD_1000", "horizon breach accepted"

        # 4. Exactly at the horizon is legal (delta == max)
        engine.send(build_frame(BLOCK, seq=1000 + MAX_SEQ_JUMP, ttl=1,
                                payload=b"EDGE_OK"))
        wait_drain()
        assert read_shm(BLOCK)[:7] == b"EDGE_OK", "horizon-boundary write rejected"

        # 5. The block was never frozen: normal progress continues
        engine.send(build_frame(BLOCK, seq=1000 + MAX_SEQ_JUMP + 2, ttl=1,
                                payload=b"GOOD_NEXT"))
        wait_drain()
        assert read_shm(BLOCK)[:9] == b"GOOD_NEXT", "block frozen by poison attempt"

    print("[PASS] T1.2.2 test_poison_horizon.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
