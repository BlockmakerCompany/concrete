#!/usr/bin/env bash
# T4.1.1 - Automated Example Smoke Test (Story 4.1)
#
# Boots the two reference stacks under examples/, fires primary Wire
# Protocol v2 frames from the host, and asserts the consumer sidecars
# print the payload (mesh: consumers on node-2 AND node-3 receive the
# replication fanned out from node-1) within 500 ms.
#
# Deterministic cleanup: compose down -v --remove-orphans runs both
# before (preventive sweep) and in the final trap, for deterministic cleanup.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
MESH_DIR="$ROOT/examples/docker-mesh"
STANDALONE_DIR="$ROOT/examples/docker-standalone"
MESH_PROJECT="concrete-example-mesh"
STANDALONE_PROJECT="concrete-example-standalone"
MESH_PORT=18080   # node-1 host UDP entrypoint
BLOCK=7
PAYLOAD="MESH_EXAMPLE_42"

log()  { echo "[smoke] $*"; }
fail() { echo "[smoke] FAIL: $*" >&2; exit 1; }

cleanup() {
    log "cleanup"
    docker compose -f "$MESH_DIR/docker-compose.yml" \
        -p "$MESH_PROJECT" down -v --remove-orphans 2>/dev/null || true
    docker compose -f "$STANDALONE_DIR/docker-compose.yml" \
        -p "$STANDALONE_PROJECT" down -v --remove-orphans 2>/dev/null || true
}
trap cleanup EXIT

cleanup_pre() {
    # Preventive sweep after a previous crashed shell.
    docker compose -f "$MESH_DIR/docker-compose.yml" \
        -p "$MESH_PROJECT" down -v --remove-orphans 2>/dev/null || true
    docker compose -f "$STANDALONE_DIR/docker-compose.yml" \
        -p "$STANDALONE_PROJECT" down -v --remove-orphans 2>/dev/null || true
}

# wait_logs <compose_file> <project> <services> <pattern> <timeout_ms>
wait_logs() {
    local file="$1" project="$2" services="$3" pattern="$4" timeout_ms="$5" deadline
    deadline=$(( $(date +%s%N) / 1000000 + timeout_ms ))
    while :; do
        if docker compose -f "$file" -p "$project" logs "$services" 2>/dev/null \
            | grep -q "$pattern"; then
            return 0
        fi
        if [ $(( $(date +%s%N) / 1000000 )) -gt "$deadline" ]; then
            return 1
        fi
        sleep 0.05
    done
}

# ---------------------------------------------------------------- mesh stack
log "preventive sweep + boot 3-node mesh stack"
cleanup_pre
docker compose -f "$MESH_DIR/docker-compose.yml" -p "$MESH_PROJECT" up -d --build \
    || fail "mesh stack failed to start"

# Deterministic readiness: every engine must report exactly 2 peers
# (self + loopback filtered) before we fire the primary frame.
for _ in $(seq 1 50); do
    PEERS=$(docker compose -f "$MESH_DIR/docker-compose.yml" -p "$MESH_PROJECT" logs 2>/dev/null \
        | grep -c 'MESH peers: 2$' || true)
    [ "$PEERS" -ge 3 ] && break
    sleep 0.2
done
[ "$PEERS" -ge 3 ] || fail "mesh discovery did not converge to 2 peers per node"

log "firing primary frame -> node-1 (block $BLOCK)"
python3 "$ROOT/examples/send_frame.py" 127.0.0.1 "$MESH_PORT" "$BLOCK" "$PAYLOAD" \
    || fail "producer failed"

log "asserting consumer-2 + consumer-3 stdout within 500 ms"
wait_logs "$MESH_DIR/docker-compose.yml" "$MESH_PROJECT" consumer-2 "BLOCK $BLOCK = $PAYLOAD" 500 \
    || fail "consumer-2 did not observe the replicated block in time"
wait_logs "$MESH_DIR/docker-compose.yml" "$MESH_PROJECT" consumer-3 "BLOCK $BLOCK = $PAYLOAD" 500 \
    || fail "consumer-3 did not observe the replicated block in time"
log "mesh example OK (replication reached node-2 and node-3)"

docker compose -f "$MESH_DIR/docker-compose.yml" -p "$MESH_PROJECT" down -v --remove-orphans >/dev/null 2>&1 || true

# -------------------------------------------------------- standalone stack
log "boot single-node standalone stack"
docker compose -f "$STANDALONE_DIR/docker-compose.yml" -p "$STANDALONE_PROJECT" up -d \
    || fail "standalone stack failed to start"
sleep 1

log "firing primary frame -> standalone engine (block $BLOCK)"
python3 "$ROOT/examples/send_frame.py" 127.0.0.1 8080 "$BLOCK" "HELLO_CONCRETE" \
    || fail "producer failed"

log "asserting consumer stdout within 500 ms"
wait_logs "$STANDALONE_DIR/docker-compose.yml" "$STANDALONE_PROJECT" consumer "BLOCK $BLOCK = HELLO_CONCRETE" 500 \
    || fail "standalone consumer did not observe block $BLOCK in time"
log "standalone example OK"

log "ALL GREEN"
exit 0
