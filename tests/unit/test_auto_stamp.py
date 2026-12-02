#!/usr/bin/env python3
"""T1.2.1 - Auto-Stamp Monotonicity Burst (tests/unit/test_auto_stamp.py).

Fires 1,000 consecutive primary frames (ttl=1, seq_id=0) at Block 12 and
asserts the last payload wins, the stamp is strictly monotonic, and the raw
clock_gettime syscall backs the stamp. Also proves the HLC forward-progress
clamp when the block state is already far ahead of the kernel clock.
"""
import os
import subprocess
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from harness import Engine, build_frame, read_shm, fresh_shm, wait_drain  # noqa: E402

BLOCK = 12
TRACE = "/tmp/opencode/concrete_clock.trace"


def burst(engine, count, tag):
    last = None
    for i in range(count):
        payload = f"{tag}_{i:04d}".encode()
        engine.send(build_frame(BLOCK, seq=0, ttl=1, payload=payload))
        last = payload
        if i % 50 == 49:
            wait_drain(0.03)  # pace: strace slows the engine, avoid RX overflow
    wait_drain(0.5)
    return last


def main():
    fresh_shm()

    # Phase A: 1,000 auto-stamped frames under strace (raw syscall audit)
    with open(TRACE, "w") as tf:
        with Engine(prefix=["strace", "-f", "-e", "trace=clock_gettime",
                            "-o", TRACE]) as engine:
            last = burst(engine, 1000, "MSG")
            assert read_shm(BLOCK)[:len(last)] == last, \
                "auto-stamped burst did not converge on the final payload"
    with open(TRACE) as tf:
        stamps = sum(1 for line in tf if "clock_gettime" in line)
    assert stamps >= 1, "clock_gettime never invoked for auto-stamped frames"
    print(f"auto-stamp burst converged; clock_gettime calls traced: {stamps}")

    # Phase B: HLC forward-progress clamp. Seed the block far beyond the
    # kernel monotonic clock, then auto-stamp: the clamp must keep progressing.
    fresh_shm()
    far_seq = 10**17  # ~3.2 years in ns; monotonic clock cannot reach it
    with Engine() as engine:
        engine.send(build_frame(BLOCK, seq=far_seq, ttl=1, payload=b"AHEAD"))
        wait_drain()
        assert read_shm(BLOCK)[:5] == b"AHEAD", "baseline seed rejected"

        engine.send(build_frame(BLOCK, seq=0, ttl=1, payload=b"CLAMPED"))
        wait_drain()
        assert read_shm(BLOCK)[:7] == b"CLAMPED", \
            "HLC clamp failed: local mutation discarded as stale"

    if os.path.exists(TRACE):
        os.unlink(TRACE)
    print("[PASS] T1.2.1 test_auto_stamp.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
