#!/bin/sh
# tests/sys/test_dns_resolv_conf.sh - T2.1.2 resolv.conf Extraction & Caching Trace
# Scenario A: CONCRETE_MESH_HOST set -> /etc/resolv.conf is opened exactly once
#   at boot (strace audit; caching makes later calls syscall-free).
# Scenario C: dns_ns_ip cache holds the primary nameserver IPv4 in network
#   byte order (verified via /proc/pid/mem on a direct child process).
# Scenario B: CONCRETE_MESH_HOST unset -> resolv.conf is never touched.
set -u
cd "$(dirname "$0")/../.."

TRACE="/tmp/opencode/concrete_dns_boot.trace"
NS_ADDR=$(nm bin/concrete_core | awk '$3 == "dns_ns_ip"{print $1}')

cleanup() {
    [ -n "${STRACE_PID:-}" ] && kill -INT "$STRACE_PID" 2>/dev/null
    wait 2>/dev/null
    rm -f "$TRACE"
}
trap cleanup EXIT INT TERM

echo "=== Scenario A: mesh mode boot syscall trace ==="
rm -f /dev/shm/concrete.data "$TRACE"
CONCRETE_LOG=0 strace -f -e trace=openat,open -s 64 -o "$TRACE" \
    env CONCRETE_MESH_HOST=concrete-mesh ./bin/concrete_core &
STRACE_PID=$!
sleep 0.6
pgrep -x concrete_core >/dev/null || { echo "FAIL: engine did not start in mesh mode"; exit 1; }
pkill -TERM -x concrete_core 2>/dev/null
sleep 0.5
kill -INT "$STRACE_PID" 2>/dev/null; STRACE_PID=""
sleep 0.3

opens=$(grep -c "resolv.conf" "$TRACE" 2>/dev/null); opens=${opens:-0}
echo "resolv.conf syscalls traced: $opens (expected exactly 1: the boot openat)"
if [ "$opens" -ne 1 ]; then
    echo "FAIL: resolv.conf must be opened exactly once (cached afterwards)"
    exit 1
fi

echo "=== Scenario C: dns_ns_ip .bss cache verification ==="
rm -f /dev/shm/concrete.data
python3 - "$NS_ADDR" <<'EOF'
import os, signal, struct, sys, time

addr = int(sys.argv[1], 16)
env = dict(os.environ, CONCRETE_MESH_HOST="concrete-mesh", CONCRETE_LOG="0")
pid = os.fork()
if pid == 0:
    os.execve("./bin/concrete_core", ["./bin/concrete_core"], env)
time.sleep(0.5)

mem = open(f"/proc/{pid}/mem", "rb", 0)
mem.seek(addr)
ip = struct.unpack("<I", mem.read(4))[0]

expected = None
for line in open("/etc/resolv.conf"):
    if line.startswith("nameserver"):
        parts = line.split()[1].split(".")
        if len(parts) == 4 and all(p.isdigit() and int(p) <= 255 for p in parts):
            expected = parts
            break
assert expected, "no IPv4 nameserver in /etc/resolv.conf to verify against"
got = [str((ip >> (8 * i)) & 0xFF) for i in range(4)]
assert got == expected, f"dns_ns_ip cache mismatch: {got} != {expected}"
print(f"dns_ns_ip cached correctly: {'.'.join(got)} (network order in .bss)")
os.kill(pid, signal.SIGTERM)
os.waitpid(pid, 0)
EOF
RC=$?
[ "$RC" -eq 0 ] || { echo "FAIL: dns_ns_ip cache verification failed"; exit 1; }

echo "=== Scenario B: standalone mode (no CONCRETE_MESH_HOST) ==="
rm -f /dev/shm/concrete.data "$TRACE"
CONCRETE_LOG=0 strace -f -e trace=openat,open -s 64 -o "$TRACE" ./bin/concrete_core &
STRACE_PID=$!
sleep 0.5
pkill -TERM -x concrete_core 2>/dev/null
sleep 0.4
kill -INT "$STRACE_PID" 2>/dev/null; STRACE_PID=""
sleep 0.3

opens=$(grep -c "resolv.conf" "$TRACE" 2>/dev/null); opens=${opens:-0}
echo "resolv.conf syscalls traced: $opens (expected 0: standalone bypass)"
if [ "$opens" -ne 0 ]; then
    echo "FAIL: standalone mode must not touch resolv.conf"
    exit 1
fi

echo "PASS: T2.1.2 test_dns_resolv_conf.sh"
exit 0
