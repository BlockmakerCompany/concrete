#!/usr/bin/env python3
"""T1.1.2 - Frame Size & TTL Boundary Guillotine (tests/unit/test_frame_v2_bounds.py).

Hostile and legacy frames (72-byte legacy, 81-byte oversized, ttl=2,
block_id=64) must be dropped in registers with zero SHM modification and no
impact on the engine process.
"""
import os
import sys

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from harness import Engine, build_frame, read_shm, fresh_shm, wait_drain  # noqa: E402

BLOCK = 0


def main():
    fresh_shm()
    with Engine() as engine:
        baseline = read_shm()

        attacks = [
            ("legacy 72-byte frame", b"CONCRETE" + bytes(8) + b"X" * 56),  # 72 bytes
            ("oversized 81-byte frame", build_frame(BLOCK, seq=1) + b"\x00"),
            ("ttl=2 frame", build_frame(BLOCK, seq=2, ttl=2, payload=b"EVIL")),
            ("block_id=64 frame", build_frame(64, seq=3, payload=b"OOB")),
        ]

        for name, frame in attacks:
            engine.send(frame)
            wait_drain()
            assert read_shm() == baseline, f"SHM modified by: {name}"
            assert engine.alive, f"engine died after: {name}"

    print("[PASS] T1.1.2 test_frame_v2_bounds.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
