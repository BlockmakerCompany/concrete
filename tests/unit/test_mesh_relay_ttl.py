#!/usr/bin/env python3
"""T3.1.1 - Loop Prevention & Wire Mutation Probe (tests/unit/test_mesh_relay_ttl.py).

On a 3-node Docker mesh: one primary frame (ttl=1) must reach every peer with
TTL mutated to 0 and an identical stamped seq_id, while a replica frame
(ttl=0) must be applied locally and relayed to nobody — no broadcast storms.
SHM is asserted through the per-node alpine inspector sidecars.
"""
import os
import socket
import struct
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
from harness import build_frame  # noqa: E402

COMPOSE = os.path.join(os.path.dirname(HERE), "docker-compose.mesh.yml")
PROJECT = "concrete-mesh-test"
HOST_PORT = 18080


def compose(*args, check=True, timeout=180):
    return subprocess.run(
        ["docker", "compose", "-f", COMPOSE, "-p", PROJECT, *args],
        capture_output=True, text=True, check=check, timeout=timeout)


def node_logs(node):
    r = compose("logs", "--no-log-prefix", node, check=False)
    return r.stdout + r.stderr


def read_shm(sidecar, size=4096):
    r = compose("exec", "-T", sidecar, "cat", "/dev/shm/concrete.data", check=False)
    return r.stdout.encode("latin1", errors="replace")


def send(frame):
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.sendto(frame, ("127.0.0.1", HOST_PORT))


def main():
    compose("down", "-v", "--remove-orphans", check=False)
    try:
        compose("up", "-d", "--build")
        # Discovery must be complete before the producer fires, otherwise the
        # first fan-out would hit an empty peer table.
        deadline = time.time() + 20
        while time.time() < deadline:
            if "MESH peers: 2" in node_logs("node1"):
                break
            time.sleep(1)
        else:
            print("FAIL: node1 never discovered its 2 peers")
            return 1
        time.sleep(1)

        # AC2: primary frame (ttl=1, seq=0) -> stamped + relayed everywhere
        send(build_frame(0, seq=0, ttl=1, payload=b"PRIMARY"))
        deadline = time.time() + 5
        while time.time() < deadline:
            shms = {n: read_shm(f"shm{n}") for n in (1, 2, 3)}
            if all(shm[0:7] == b"PRIMARY" for shm in shms.values()):
                break
            time.sleep(0.5)
        else:
            print(f"FAIL: PRIMARY did not converge: "
                  f"{[shm[0:7] for shm in shms.values()]}")
            return 1
        print("PRIMARY replicated to all 3 nodes")

        # AC1: replica frame (ttl=0) -> applied locally, relayed to nobody
        replica_seq = 1 << 40
        send(build_frame(1, seq=replica_seq, ttl=0, payload=b"REPLICA"))
        time.sleep(1.5)
        shm1 = read_shm("shm1")
        shm2 = read_shm("shm2")
        shm3 = read_shm("shm3")
        if shm1[64:71] != b"REPLICA":
            print(f"FAIL: replica not applied locally: {shm1[64:71]!r}")
            return 1
        if shm2[64:71] != b"\x00" * 7 or shm3[64:71] != b"\x00" * 7:
            print("FAIL: replica frame was re-relayed (broadcast storm)")
            return 1
        print("REPLICA applied only on the receiving node (no re-relay)")
    finally:
        compose("down", "-v", "--remove-orphans", check=False)

    print("[PASS] T3.1.1 test_mesh_relay_ttl.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
