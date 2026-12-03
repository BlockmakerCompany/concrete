#!/bin/sh
# tests/sys/test_relay_nonblocking.sh - T3.1.2 MSG_DONTWAIT Syscall Audit
# Runs an engine inside the mesh (strace child, alpine tracer service) while
# primary frames flow, then asserts every 80-byte relay sendto carries
# MSG_DONTWAIT and len=80 — and that DNS queries never block either.
set -u
cd "$(dirname "$0")/../.."

COMPOSE="tests/docker-compose.mesh.yml"
PROJECT="concrete-mesh-test"

cleanup() {
    docker compose -f "$COMPOSE" -p "$PROJECT" \
        --profile audit --profile churn down -v --remove-orphans >/dev/null 2>&1
}
trap cleanup EXIT INT TERM

cleanup
docker compose -f "$COMPOSE" -p "$PROJECT" --profile audit up -d --build >/dev/null 2>&1 \
    || { echo "FAIL: compose up failed"; exit 1; }

# Wait for the tracer's engine to discover peers and for traffic to flow
sleep 3
python3 - <<'EOF' || exit 1
import socket, struct, sys, time
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
# Ingest directly into the tracer (it is the only strace-wrapped node):
# only the ingesting node fans out, so its own sendtos are the audit target.
for i in range(150):
    frame = b"CONC" + struct.pack("<BBHQ", 1, 0, 0, i + 1) + bytes(64)
    s.sendto(frame, ("127.0.0.1", 18090))
    time.sleep(0.02)
EOF

relay=$(docker compose -f "$COMPOSE" -p "$PROJECT" exec -T tracer cat /tmp/relay.trace 2>/dev/null | tr -d '\000')
[ -n "$relay" ] || { echo "FAIL: no strace output from tracer"; exit 1; }
echo "--- relay sendto summary ---"
printf '%s\n' "$relay" | grep -a sendto | head -5

# Every 80-byte relay sendto must use MSG_DONTWAIT
bad=$(printf '%s\n' "$relay" | grep -a sendto | grep -a ", 80, " | grep -avc "MSG_DONTWAIT" || true)
if [ "$bad" -ne 0 ]; then
    echo "FAIL: $bad relay sendto call(s) missing MSG_DONTWAIT"
    exit 1
fi

# There must be actual relay traffic (len=80 sendtos observed)
n80=$(printf '%s\n' "$relay" | grep -ac ", 80, " || true)
if [ "$n80" -lt 50 ]; then
    echo "FAIL: too few 80-byte relay sendtos observed ($n80)"
    exit 1
fi

# DNS queries are also non-blocking, but never 80 bytes long
dns_mixed=$(printf '%s\n' "$relay" | grep -a sendto | grep -av ", 80, " | grep -avc "MSG_DONTWAIT" || true)
if [ "$dns_mixed" -ne 0 ]; then
    echo "FAIL: non-relay sendto calls are blocking"
    exit 1
fi

echo "PASS: T3.1.2 test_relay_nonblocking.sh ($n80 relay sendtos, all MSG_DONTWAIT)"
exit 0
