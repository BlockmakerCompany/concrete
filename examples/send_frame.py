#!/usr/bin/env python3
"""Minimal Concrete Wire Protocol v2 producer.

Builds one 80-byte UDP frame and sends it to a running Concrete engine.

Frame layout (little-endian):
    0x00  4B  magic      b"CONC"
    0x04  1B  ttl        0x01 = primary ingress (eligible for mesh fan-out)
    0x05  1B  block_id   0..63
    0x06  2B  flags      0x0000 (reserved)
    0x08  8B  seq_id     0 = engine auto-stamps (Hybrid Logical Clock)
    0x10  64B payload     raw data written to SHM at block_id * 64

Usage:
    python3 send_frame.py [host] [port] [block_id] [payload]
"""
import socket
import struct
import sys

MAGIC = b"CONC"


def build_frame(block_id: int, payload: bytes, ttl: int = 1, seq_id: int = 0) -> bytes:
    if not 0 <= block_id <= 63:
        raise ValueError("block_id must be in 0..63")
    if len(payload) > 64:
        raise ValueError("payload must fit in 64 bytes")
    return MAGIC + struct.pack("<BBH", ttl, block_id, 0) + struct.pack("<Q", seq_id) + payload.ljust(64, b"\x00")


def main() -> int:
    host = sys.argv[1] if len(sys.argv) > 1 else "127.0.0.1"
    port = int(sys.argv[2]) if len(sys.argv) > 2 else 8080
    block_id = int(sys.argv[3]) if len(sys.argv) > 3 else 7
    payload = sys.argv[4].encode() if len(sys.argv) > 4 else b"HELLO_CONCRETE"

    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as sock:
        sock.sendto(build_frame(block_id, payload), (host, port))
    print(f"sent block {block_id} -> {host}:{port} payload={payload!r}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
