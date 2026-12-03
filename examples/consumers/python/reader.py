#!/usr/bin/env python3
"""Zero-copy Concrete SHM consumer (Python reference implementation).

Opens /dev/shm/concrete.data with O_RDONLY, memory-maps the 4 KB slab
(PROT_READ, MAP_SHARED) and prints every 64-byte block whose payload
changes, polling at a fixed interval. No locks, no writes, no network.

Usage:
    python3 reader.py [--interval-ms 20] [--once]
"""
import argparse
import ctypes
import mmap
import os
import sys
import time

SHM_PATH = os.environ.get("CONCRETE_SHM", "/dev/shm/concrete.data")
SLAB_SIZE = 4096
BLOCK_SIZE = 64
BLOCK_COUNT = SLAB_SIZE // BLOCK_SIZE

PROT_READ = 0x1
MAP_SHARED = 0x01
O_RDONLY = 0x0
O_CLOEXEC = 0x80000

libc = ctypes.CDLL(None, use_errno=True)


def open_rdonly() -> int:
    """open(2) with O_RDONLY | O_CLOEXEC, bypassing buffered file APIs."""
    fd = libc.open(SHM_PATH.encode(), O_RDONLY | O_CLOEXEC)
    if fd < 0:
        err = ctypes.get_errno()
        raise OSError(err, f"open({SHM_PATH}) failed: {os.strerror(err)}")
    return fd


def wait_for_slab(fd: int) -> None:
    """Block until the slab file reaches 4096 bytes (the engine creates it at boot)."""
    while True:
        size = os.fstat(fd).st_size
        if size >= SLAB_SIZE:
            return
        if size > 0:
            return  # mmap partial is fine; tail reads as zeros
        time.sleep(0.01)


def main() -> int:
    parser = argparse.ArgumentParser(description="Concrete zero-copy SHM reader")
    parser.add_argument("--interval-ms", type=int, default=20)
    parser.add_argument("--once", action="store_true", help="print current blocks and exit")
    args = parser.parse_args()

    fd = open_rdonly()
    wait_for_slab(fd)

    slab = mmap.mmap(fd, SLAB_SIZE, prot=PROT_READ, flags=MAP_SHARED)
    os.close(fd)  # mapping survives the fd being closed

    print(f"reader: mapped {SHM_PATH} ({SLAB_SIZE} bytes, PROT_READ)", flush=True)

    def block_text(i: int) -> str:
        return slab[i * BLOCK_SIZE : (i + 1) * BLOCK_SIZE].rstrip(b"\x00")

    snapshot = [block_text(i) for i in range(BLOCK_COUNT)]
    for i, payload in enumerate(snapshot):
        if payload:
            print(f"BLOCK {i} = {payload.decode(errors='replace')}", flush=True)
    if args.once:
        return 0

    while True:
        time.sleep(args.interval_ms / 1000.0)
        for i in range(BLOCK_COUNT):
            payload = block_text(i)
            if payload != snapshot[i]:
                snapshot[i] = payload
                text = payload.decode(errors="replace")
                print(f"BLOCK {i} = {text}", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
