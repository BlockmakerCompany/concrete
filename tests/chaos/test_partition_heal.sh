#!/bin/sh
# tests/chaos/test_partition_heal.sh - T3.2.2 Netem Reorder & Split-Brain Recovery
# Phase A: tc netem delay/reorder on node2 -> 1000 sequential block-0 writes
#          must converge on the final payload with zero counter regressions.
# Phase B: iptables split-brain on node3 -> conflicting writes diverge.
# Phase C: heal -> LWW convergence, stale replay rejected everywhere.
# Phase D: 50k primary storm -> sendto <= 2x ingested, RSS < 2MB per node.
set -u
cd "$(dirname "$0")/../.."

COMPOSE="tests/docker-compose.chaos.yml"
PROJECT="concrete-chaos-test"
PY=python3

cexec() { docker compose -f "$COMPOSE" -p "$PROJECT" exec -T "$@"; }
clog()  { docker compose -f "$COMPOSE" -p "$PROJECT" logs --no-log-prefix "$@" 2>/dev/null; }

cleanup() {
    docker compose -f "$COMPOSE" -p "$PROJECT" \
        --profile audit --profile churn down -v --remove-orphans >/dev/null 2>&1
}
trap cleanup EXIT INT TERM

cleanup
echo "=== Chaos stack up (audit profile for the storm phase) ==="
docker compose -f "$COMPOSE" -p "$PROJECT" --profile audit up -d --build >/dev/null 2>&1 \
    || { echo "FAIL: compose up failed"; exit 1; }

for i in $(seq 1 20); do
    clog node1 | grep -q "MESH peers: 3" && break
    sleep 1
done
clog node1 | grep -q "MESH peers: 3" \
    || { echo "FAIL: node1 never discovered 3 peers (tracer included)"; exit 1; }
echo "mesh discovered (3 peers on node1)"

echo "=== Phase A: netem delay+reorder on node2, 1000 sequential writes ==="
cexec netctl2 sh -c "apk add -q iproute2 >/dev/null 2>&1 && tc qdisc add dev eth0 root netem delay 15ms 10ms reorder 25%" \
    || { echo "FAIL: tc netem setup failed"; exit 1; }
cexec -d shm2 sh -c \
    "while true; do dd if=/dev/shm/concrete.data bs=8 count=1 2>/dev/null | od -An -tu4 2>/dev/null | tr -s ' \n' ' '; echo; sleep 0.01; done > /tmp/ctr"

($PY - <<'EOF'
import socket, struct, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for i in range(1, 1001):
    frame = b"CONC" + struct.pack("<BBHQ", 1, 0, 0, 0) + \
        struct.pack("<I", i) + b"W" + bytes(59)
    s.sendto(frame, ("127.0.0.1", 18080))
    if i % 25 == 0:
        time.sleep(0.01)
for _ in range(10):
    frame = b"CONC" + struct.pack("<BBHQ", 1, 0, 0, 0) + \
        struct.pack("<I", 1000) + b"W" + bytes(59)
    s.sendto(frame, ("127.0.0.1", 18080))
    time.sleep(0.05)
s.close()
time.sleep(3)
print("1000 sequential writes sent under netem")
EOF
) || exit 1

($PY - <<'EOF'
import subprocess, sys
def sh(sidecar, *cmd):
    return subprocess.run(["docker", "compose", "-f", "tests/docker-compose.chaos.yml",
                           "-p", "concrete-chaos-test", "exec", "-T", sidecar, *cmd],
                          capture_output=True).stdout
ok = True
for n in (1, 2, 3):
    data = sh(f"shm{n}", "dd", "if=/dev/shm/concrete.data", "bs=8", "count=1")
    counter = int.from_bytes(data[:4], "little")
    print(f"node{n} block0 final counter: {counter}")
    if counter != 1000:
        ok = False
ctr = sh("shm2", "cat", "/tmp/ctr")
vals = []
for line in ctr.decode(errors="replace").splitlines():
    parts = line.split()
    if parts:
        vals.append(int(parts[0]))
regs = sum(1 for a, b in zip(vals, vals[1:]) if b < a)
print(f"watcher samples={len(vals)} regressions={regs}")
if regs != 0:
    ok = False
sys.exit(0 if ok else 1)
EOF
) || { echo "FAIL: Phase A (netem convergence/regressions)"; exit 1; }
echo "Phase A PASS: final state converged, zero regressions under reorder"

echo "=== Phase B: iptables split-brain isolating node3 ==="
N1IP=$(docker inspect concrete-chaos-test-node1-1 --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')
N2IP=$(docker inspect concrete-chaos-test-node2-1 --format '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}')
cexec netctl3 sh -c "apk add -q iptables >/dev/null 2>&1 && iptables -I INPUT -s $N1IP -j DROP && iptables -I INPUT -s $N2IP -j DROP" \
    || { echo "FAIL: iptables setup failed"; exit 1; }

($PY - <<'EOF'
import socket, struct, subprocess, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
def frame(block, seq, payload):
    return b"CONC" + struct.pack("<BBHQ", 1, block, 0, seq) + payload + bytes(64 - len(payload))
s.sendto(frame(2, 5000, b"AFTER_SPLIT"), ("127.0.0.1", 18080))
time.sleep(0.2)
s.sendto(frame(2, 4000, b"STALE_SPLIT"), ("127.0.0.1", 18082))
time.sleep(1.5)
s.close()

def sh(sidecar, *cmd):
    return subprocess.run(["docker", "compose", "-f", "tests/docker-compose.chaos.yml",
                           "-p", "concrete-chaos-test", "exec", "-T", sidecar, *cmd],
                          capture_output=True).stdout
ok = True
for n, expect in ((1, b"AFTER_SPLIT"), (2, b"AFTER_SPLIT"), (3, b"STALE_SPLIT")):
    data = sh(f"shm{n}", "dd", "if=/dev/shm/concrete.data", "bs=64", "skip=2", "count=1")
    print(f"node{n} block2 during split: {data[:11]!r}")
    if data[:11] != expect:
        ok = False
sys.exit(0 if ok else 1)
EOF
) || { echo "FAIL: Phase B (split-brain divergence)"; exit 1; }
echo "Phase B PASS: node3 stale winner isolated, node1/2 converged on the fresher state"

echo "=== Phase C: heal partition, stale replay must be rejected ==="
cexec netctl3 sh -c "iptables -D INPUT -s $N1IP -j DROP; iptables -D INPUT -s $N2IP -j DROP"

($PY - <<'EOF'
import socket, struct, subprocess, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
def frame(block, seq, payload):
    return b"CONC" + struct.pack("<BBHQ", 1, block, 0, seq) + payload + bytes(64 - len(payload))
for _ in range(3):
    s.sendto(frame(2, 0, b"AFTER_SPLIT"), ("127.0.0.1", 18080))
    time.sleep(0.2)
s.sendto(frame(2, 4000, b"STALE_SPLIT"), ("127.0.0.1", 18080))
s.sendto(frame(2, 4000, b"STALE_SPLIT"), ("127.0.0.1", 18081))
time.sleep(2.5)
s.close()

def sh(sidecar, *cmd):
    return subprocess.run(["docker", "compose", "-f", "tests/docker-compose.chaos.yml",
                           "-p", "concrete-chaos-test", "exec", "-T", sidecar, *cmd],
                          capture_output=True).stdout
ok = True
for n in (1, 2, 3):
    data = sh(f"shm{n}", "dd", "if=/dev/shm/concrete.data", "bs=64", "skip=2", "count=1")
    print(f"node{n} block2 after heal: {data[:11]!r}")
    if data[:11] != b"AFTER_SPLIT":
        ok = False
sys.exit(0 if ok else 1)
EOF
) || { echo "FAIL: Phase C (heal + stale rejection)"; exit 1; }
echo "Phase C PASS: cluster converged on the freshest state, stale replay rejected"

echo "=== Phase D: 50k primary storm -> sendto bounds + RSS ==="
($PY - <<'EOF'
import socket, struct, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
t0 = time.time()
N = 50000
for i in range(N):
    block = 3 + (i % 61)
    frame = b"CONC" + struct.pack("<BBHQ", 1, block, 0, 0) + b"STORM" + bytes(59)
    s.sendto(frame, ("127.0.0.1", 18090))
    if i % 200 == 199:
        time.sleep(0.002)
s.close()
print(f"{N} storm frames sent in {time.time()-t0:.1f}s")
EOF
) || exit 1
sleep 2
cexec tracer sh -c 'kill -TERM $(pidof concrete_core)' >/dev/null 2>&1
sleep 2
echo "--- strace sendto summary (audit node) ---"
cexec tracer cat /tmp/sendto.stats || { echo "FAIL: no strace summary"; exit 1; }

($PY - <<'EOF'
import subprocess, sys, re
r = subprocess.run(["docker", "compose", "-f", "tests/docker-compose.chaos.yml",
                    "-p", "concrete-chaos-test", "exec", "-T", "tracer",
                    "cat", "/tmp/sendto.stats"], capture_output=True, text=True)
count = None
for line in r.stdout.splitlines():
    parts = line.split()
    # strace -c columns: % time  seconds  usecs/call  calls  errors  syscall
    if len(parts) >= 2 and parts[-1] == "sendto" and parts[-2].isdigit():
        count = int(parts[-2])
if count is None:
    print("FAIL: sendto count missing from strace summary")
    sys.exit(1)
sent = 50000
print(f"audit node sendto calls: {count} (bound: 2 x {sent} + 50 dns margin)")
if count > 2 * sent + 50:
    print("FAIL: broadcast storm detected (sendto amplification)")
    sys.exit(1)

stats = subprocess.run(["docker", "stats", "--no-stream", "--format",
                        "{{.Name}} {{.MemUsage}}"], capture_output=True, text=True).stdout
ok = True
for line in stats.splitlines():
    parts = line.split()
    if len(parts) < 2:
        continue
    name, mem = parts[0], parts[1]
    if not (name.startswith("concrete-chaos-test-node") or
            name.startswith("concrete-chaos-test-tracer")):
        continue
    m = re.match(r"([\d.,]+)([kKMG]?i?B)", mem)
    if not m:
        print(f"WARN: unparseable MemUsage for {name}: {mem!r}")
        continue
    val = float(m.group(1).replace(",", "."))
    unit = m.group(2).lower()
    if unit == "b":
        mib = val / (1024 * 1024)
    elif unit.startswith("k"):
        mib = val / 1024
    elif unit.startswith("m"):
        mib = val
    else:  # GiB
        mib = val * 1024
    print(f"{name}: RSS {mib:.2f} MiB")
    if mib >= 2.0:
        ok = False
sys.exit(0 if ok else 1)
EOF
) || { echo "FAIL: Phase D (storm bounds / RSS)"; exit 1; }
echo "Phase D PASS: no amplification, all node RSS < 2MB"

echo "------------------------------------------------"
echo "PASS: T3.2.2 test_partition_heal.sh"
exit 0
