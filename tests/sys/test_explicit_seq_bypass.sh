#!/bin/sh
# tests/sys/test_explicit_seq_bypass.sh - T1.2.3 Explicit Sequence Zero-Syscall Bypass
# 500 frames with explicit non-zero seq_ids must bypass the sequence clock:
# zero clock_gettime syscalls are recorded for them.
set -u
cd "$(dirname "$0")/../.."

TRACE="/tmp/opencode/concrete_bypass.trace"
NFRAMES=500

cleanup() {
    [ -n "${STRACE_PID:-}" ] && kill -INT "$STRACE_PID" 2>/dev/null
    wait 2>/dev/null
    rm -f "$TRACE"
}
trap cleanup EXIT INT TERM

rm -f /dev/shm/concrete.data "$TRACE"

strace -f -e trace=clock_gettime -o "$TRACE" \
    env CONCRETE_LOG=0 ./bin/concrete_core &
STRACE_PID=$!
sleep 0.5
pgrep -x concrete_core >/dev/null || { echo "FAIL: engine did not start"; exit 1; }

# Explicit producer sequences 2000..2499 on Block 5
python3 - "$NFRAMES" <<'EOF'
import socket, struct, sys, time
n = int(sys.argv[1])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for i in range(n):
    payload = f"EXPL_{i:04d}".encode()
    frame = b"CONC" + struct.pack("<BBHQ", 1, 5, 0, 2000 + i) + payload + bytes(64 - len(payload))
    s.sendto(frame, ("127.0.0.1", 8080))
    if i % 25 == 24:
        time.sleep(0.02)
EOF
sleep 0.8

pkill -TERM -x concrete_core 2>/dev/null
sleep 0.4
kill -INT "$STRACE_PID" 2>/dev/null; STRACE_PID=""
sleep 0.3

stamps=$(grep -c "clock_gettime" "$TRACE" 2>/dev/null)
stamps=${stamps:-0}
last=$(python3 -c "
data = open('/dev/shm/concrete.data','rb').read()
off = 5 * 64
print(data[off:off+9].decode(errors='replace'))
")
echo "clock_gettime calls: $stamps; block 5 content: '$last'"

if [ "$stamps" -ne 0 ]; then
    echo "FAIL: explicit sequences must bypass the sequence clock"
    exit 1
fi
if [ "$last" != "EXPL_0499" ]; then
    echo "FAIL: final explicit-sequence payload not applied"
    exit 1
fi

echo "PASS: T1.2.3 test_explicit_seq_bypass.sh"
exit 0
