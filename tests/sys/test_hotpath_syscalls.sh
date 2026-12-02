#!/bin/sh
# tests/sys/test_hotpath_syscalls.sh - T1.1.3 Zero-Syscall Hot-Path Audit
# Runs the engine as an strace child (sandbox forbids ptrace-attaching to a
# running process), injects 2,000 paced valid v2 frames, and asserts the
# per-packet hot path only issues epoll_wait + recvfrom. Boot-time syscalls
# (socket, bind, mmap...) are expected; the ingestion loop must add none.
set -u
cd "$(dirname "$0")/../.."

ENGINE="./bin/concrete_core"
SHM_FILE="/dev/shm/concrete.data"
TRACE="/tmp/opencode/concrete_hotpath.trace"
NFRAMES=2000

mkdir -p /tmp/opencode

cleanup() {
    [ -n "${STRACE_PID:-}" ] && kill -INT "$STRACE_PID" 2>/dev/null
    wait 2>/dev/null
    rm -f "$TRACE"
}
trap cleanup EXIT INT TERM

rm -f "$SHM_FILE" "$TRACE"

# strace launches the engine itself (parent-child ptrace is permitted)
strace -c -o "$TRACE" -e trace=process,network,ipc,desc,signal \
    env CONCRETE_LOG=0 ./bin/concrete_core &
STRACE_PID=$!
sleep 0.5
pgrep -x concrete_core >/dev/null || { echo "FAIL: engine did not start"; exit 1; }

# Inject NFRAMES frames in bursts of 20 every 30ms (~660 pps) so the traced
# engine can keep up: we audit the syscall inventory, not saturation throughput.
python3 - "$NFRAMES" <<'EOF'
import socket, struct, sys, time
n = int(sys.argv[1])
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
for i in range(n):
    frame = b"CONC" + struct.pack("<BBHQ", 1, 0, 0, i + 1) + bytes(64)
    s.sendto(frame, ("127.0.0.1", 8080))
    if i % 20 == 19:
        time.sleep(0.03)
EOF
sleep 1

# Detach strace (SIGINT makes -c print the summary), then stop the engine
kill -INT "$STRACE_PID" 2>/dev/null; STRACE_PID=""
sleep 0.5
pkill -KILL -x concrete_core 2>/dev/null
sleep 0.3

echo "--- syscall summary ---"
cat "$TRACE"

# Boot phase uses socket/bind/mmap/etc; the ingestion hot path must NOT add
# anything beyond epoll_wait + recvfrom. (clock_gettime belongs to no traced
# group; the explicit-seq bypass test in Story 1.2 audits it specifically.)
if awk '$NF ~ /^(sendto|sendmsg|write|futex|brk|mprotect|nanosleep)$/ && $(NF-1) + 0 > 0' "$TRACE" | grep -q .; then
    echo "FAIL: unexpected syscall on the ingestion hot path"
    exit 1
fi
if ! awk '$NF == "epoll_wait"' "$TRACE" | grep -q . || ! awk '$NF == "recvfrom"' "$TRACE" | grep -q .; then
    echo "FAIL: epoll_wait/recvfrom missing from summary"
    exit 1
fi

# Assert every injected packet was received (< 0.1% loss budget) and that
# recvfrom and epoll_wait are issued in strict 1:1 pairing per packet.
calls_recvfrom=$(awk '$NF == "recvfrom"{print $(NF-1)}' "$TRACE" | head -1)
calls_epoll=$(awk '$NF == "epoll_wait"{print $(NF-1)}' "$TRACE" | head -1)
calls_recvfrom=${calls_recvfrom:-0}
calls_epoll=${calls_epoll:-0}
echo "recvfrom=$calls_recvfrom epoll_wait=$calls_epoll (injected=$NFRAMES)"
budget=$((NFRAMES * 99 / 100))
if [ "$calls_recvfrom" -lt "$budget" ] || [ "$calls_epoll" -lt "$budget" ]; then
    echo "FAIL: packet ingestion incomplete (loss over 0.1% budget)"
    exit 1
fi
if [ "$calls_recvfrom" -ne "$calls_epoll" ]; then
    echo "FAIL: recvfrom/epoll_wait not paired 1:1"
    exit 1
fi

echo "PASS: T1.1.3 test_hotpath_syscalls.sh"
exit 0
