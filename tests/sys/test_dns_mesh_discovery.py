#!/usr/bin/env python3
"""T2.3.1 - Docker Network Multi-Replica Self-Filtering (tests/sys/test_dns_mesh_discovery.py).

Boots 3 Concrete containers sharing the `concrete-mesh` network alias. Docker's
embedded DNS (127.0.0.11) answers each node's Type-A query with all 3 member
IPs; each node must discover exactly 2 peers (its own IP and loopback filtered
out) within the first refresh cycles, without any manual IP configuration.
"""
import os
import subprocess
import sys
import time

COMPOSE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                       "docker-compose.mesh.yml")
PROJECT = "concrete-mesh-test"
NODES = ["node1", "node2", "node3"]


def compose(*args, check=True, timeout=120):
    return subprocess.run(
        ["docker", "compose", "-f", COMPOSE, "-p", PROJECT, *args],
        capture_output=True, text=True, check=check, timeout=timeout)


def node_logs(node):
    # compose logs are keyed by service; fall back to raw container logs
    r = compose("logs", "--no-log-prefix", node, check=False)
    return r.stdout + r.stderr


def last_peer_count(log):
    counts = [line for line in log.splitlines() if "MESH peers:" in line]
    if not counts:
        return None
    return int(counts[-1].rsplit(":", 1)[1].strip())


def main():
    # Deterministic cleanup: preventively sweep previous runs, then bring up
    compose("down", "-v", "--remove-orphans", check=False)
    try:
        compose("up", "-d", "--build", timeout=180)
        deadline = time.time() + 20
        while time.time() < deadline:
            counts = {n: last_peer_count(node_logs(n)) for n in NODES}
            if all(c == 2 for c in counts.values()):
                break
            time.sleep(1)
        else:
            print(f"FAIL: peer counts did not converge to 2: {counts}")
            return 1
        print(f"each node discovered exactly 2 peers: {counts}")

        # Resilience: nodes keep serving after churn-free ticks (no restart)
        time.sleep(3)
        alive = compose("ps", "-q", *NODES, check=False).stdout.strip()
        if len(alive.splitlines()) != 3:
            print("FAIL: a node exited during discovery")
            return 1
    finally:
        compose("down", "-v", "--remove-orphans", check=False)

    print("[PASS] T2.3.1 test_dns_mesh_discovery.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
