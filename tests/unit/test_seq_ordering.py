#!/usr/bin/env python3
"""T1.1.1 - Out-of-Order & Replay Rejection (tests/unit/test_seq_ordering.py).

Sends three 80-byte v2 frames to Block 7 and asserts the CAS guard keeps only
the freshest state in /dev/shm/concrete.data at offset 0x1C0 (7 * 64).
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from harness import Engine, build_frame, read_shm, fresh_shm, wait_drain  # noqa: E402

BLOCK = 7


def main():
    fresh_shm()
    with Engine() as engine:
        # Packet 1: seq_id=500 -> accepted (fresh over initial sequence 0)
        engine.send(build_frame(BLOCK, seq=500, ttl=1, payload=b"V500"))
        wait_drain()
        assert read_shm(BLOCK)[:4] == b"V500", "fresh packet not committed"

        # Packet 2: seq_id=499 (delayed) -> rejected, SHM untouched
        engine.send(build_frame(BLOCK, seq=499, ttl=1, payload=b"V499"))
        wait_drain()
        assert read_shm(BLOCK)[:4] == b"V500", "stale packet overwrote SHM"

        # Packet 3: seq_id=500 (exact duplicate) -> rejected, SHM untouched
        engine.send(build_frame(BLOCK, seq=500, ttl=1, payload=b"DUP5"))
        wait_drain()
        assert read_shm(BLOCK)[:4] == b"V500", "duplicate overwrote SHM"

        # Sanity: a strictly fresher sequence must still be accepted
        engine.send(build_frame(BLOCK, seq=501, ttl=1, payload=b"V501"))
        wait_drain()
        assert read_shm(BLOCK)[:4] == b"V501", "fresher packet rejected"

    print("[PASS] T1.1.1 test_seq_ordering.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
