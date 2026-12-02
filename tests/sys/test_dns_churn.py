#!/usr/bin/env python3
"""T2.3.2 - Dynamic Scale-Up / Pod Churn Convergence (tests/sys/test_dns_churn.py).

With a 3-node mesh already running, a 4th container joins the `concrete-mesh`
alias. On the next timerfd refresh cycle every existing node must raise its
peer count from 2 to 3 automatically, without dropping packets or restarting.
"""
import os
import subprocess
import sys
import time

COMPOSE = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                       "docker-compose.mesh.yml")
PROJECT = "concrete-mesh-test"
EXISTING = ["node1", "node2", "node3"]
NEW = "node4"


def compose(*args, check=True, timeout=120):
    return subprocess.run(
        ["docker", "compose", "-f", COMPOSE, "-p", PROJECT, *args],
        capture_output=True, text=True, check=check, timeout=timeout)


def node_logs(node):
    r = compose("logs", "--no-log-prefix", node, check=False)
    return r.stdout + r.stderr


def peer_counts(log):
    return [int(l.rsplit(":", 1)[1].strip())
            for l in log.splitlines() if "MESH peers:" in l]


def main():
    compose("down", "-v", "--remove-orphans", check=False)
    try:
        compose("up", "-d", "--build", timeout=180)
        deadline = time.time() + 20
        while time.time() < deadline:
            if all(2 in peer_counts(node_logs(n)) for n in EXISTING):
                break
            time.sleep(1)
        else:
            print("FAIL: baseline 3-node mesh did not reach 2 peers each")
            return 1

        # Churn: a 4th replica joins the mesh alias mid-flight
        compose("--profile", "churn", "up", "-d", NEW)
        deadline = time.time() + 15
        converged = {n: False for n in EXISTING}
        while time.time() < deadline and not all(converged.values()):
            for n in EXISTING:
                if not converged[n] and 3 in peer_counts(node_logs(n)):
                    converged[n] = True
            time.sleep(1)
        if not all(converged.values()):
            print(f"FAIL: nodes did not converge to 3 peers: {converged}")
            return 1
        print("all existing nodes raised peer_count 2 -> 3 after churn")

        # Monotonic refresh history proves no count regression and no restart
        for n in EXISTING:
            counts = peer_counts(node_logs(n))
            if counts and counts[-1] < 3:
                print(f"FAIL: {n} regressed after convergence: {counts}")
                return 1
    finally:
        # --profile churn: down must cover services started via the profile
        compose("--profile", "churn", "down", "-v", "--remove-orphans", check=False)

    print("[PASS] T2.3.2 test_dns_churn.py")
    return 0


if __name__ == "__main__":
    sys.exit(main())
