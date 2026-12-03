#!/usr/bin/env bash
# T4.2.1 - Helm Chart Strict Lint & Kubernetes Integration Test (Story 4.2)
#
# Phase 1 (always):  helm lint --strict across the 3 topologies
#                    helm template rendering for mesh/daemonset/sidecar
#                    + StatefulSet + replicaCount=5 + port<1024 capability
# Phase 2 (if a local microk8s cluster is reachable):
#                    import the image into containerd, install the chart
#                    with debugSidecar, verify 3 Pods discover 2 peers each
#                    via CoreDNS and converge on an identical
#                    /dev/shm/concrete.data SHA-256.
set -u

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHART="$ROOT/charts/concrete"
RELEASE="concrete-e2e"
TAG="v2.0.0"

log()  { echo "[helm-e2e] $*"; }
fail() { echo "[helm-e2e] FAIL: $*" >&2; exit 1; }

# kubectl: standalone binary if present, else microk8s' bundled client
if command -v kubectl >/dev/null 2>&1; then
    K=kubectl
else
    K="microk8s kubectl"
fi

cleanup() {
    helm uninstall "$RELEASE" >/dev/null 2>&1 || true
}
trap cleanup EXIT

# ------------------------------------------------------------------ Phase 1
log "helm lint --strict"
helm lint --strict "$CHART" || fail "helm lint --strict"

log "template validation: mesh / daemonset / sidecar / StatefulSet / rc=5"
helm template rel "$CHART" --set mode=mesh >/dev/null || fail "mesh render"
helm template rel "$CHART" --set mode=mesh \
    | grep -q 'clusterIP: None' || fail "headless service missing clusterIP: None"
helm template rel "$CHART" --set mode=mesh \
    | grep -q 'publishNotReadyAddresses: false' || fail "headless publishNotReadyAddresses"
helm template rel "$CHART" --set mode=daemonset >/dev/null || fail "daemonset render"
helm template rel "$CHART" --set mode=daemonset \
    | grep -q 'hostPath:' || fail "daemonset hostPath missing"
helm template rel "$CHART" --set mode=sidecar-snippet >/dev/null || fail "sidecar render"
helm template rel "$CHART" --set mode=sidecar-snippet \
    | grep -q 'medium: Memory' || fail "sidecar emptyDir medium: Memory missing"
helm template rel "$CHART" --set workloadKind=StatefulSet --set replicaCount=5 \
    | grep -q 'kind: StatefulSet' || fail "StatefulSet render"
helm template rel "$CHART" --set port=80 \
    | grep -q 'NET_BIND_SERVICE' || fail "NET_BIND_SERVICE capability not added for port<1024"
helm template rel "$CHART" \
    | grep -q 'readOnlyRootFilesystem: true' || fail "readOnlyRootFilesystem missing"
helm template rel "$CHART" \
    | grep -q 'runAsNonRoot: true' || fail "runAsNonRoot missing"

# ------------------------------------------------------- Phase 2 (microk8s)
if ! microk8s status >/dev/null 2>&1; then
    log "microk8s not reachable -> Phase 2 SKIPPED (run sudo usermod -a -G microk8s $USER)"
    log "lint + template PHASES GREEN"
    exit 0
fi

log "microk8s reachable: importing image into containerd"
docker build -q -t "blockmaker/concrete:$TAG" "$ROOT" || fail "image build"
docker save "blockmaker/concrete:$TAG" | microk8s ctr images import - >/dev/null \
    || fail "containerd image import"

log "installing release $RELEASE (3 replicas, debug sidecar, LOG=2)"
helm install "$RELEASE" "$CHART" \
    --set debugSidecar.enabled=true \
    --set logLevel=2 \
    --wait --timeout=180s || fail "helm install"

# Wait until exactly 3 Running pods (a previous run may leave Terminating
# pods that still match the release label).
for _ in $(seq 1 60); do
    PODS=$($K get pods -l "app.kubernetes.io/instance=$RELEASE" \
        --field-selector=status.phase=Running -o name)
    [ "$(echo "$PODS" | grep -c .)" -eq 3 ] && break
    sleep 1
done
[ "$(echo "$PODS" | grep -c .)" -eq 3 ] || fail "expected 3 Running pods"

log "verifying peer discovery: every engine must report exactly 2 peers"
for p in $PODS; do
    for _ in $(seq 1 30); do
        $K logs "$p" -c concrete 2>/dev/null | grep -q 'MESH peers: 2$' && break
        sleep 1
    done
    $K logs "$p" -c concrete 2>/dev/null | grep -q 'MESH peers: 2$' \
        || fail "$p did not discover exactly 2 peers"
done
log "CoreDNS auto-discovery OK (2 peers per Pod, self filtered)"

log "firing primary frames into every Pod IP"
# send to each Pod IP (pod network is routable from the host under flannel)
for p in $PODS; do
    IP=$($K get "$p" -o jsonpath='{.status.podIP}')
    python3 -c "
import socket, struct
f = b'CONC' + struct.pack('<BBH', 1, 7, 0) + struct.pack('<Q', 0) + b'K8S_CONVERGENCE'.ljust(64, b'\x00')
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.sendto(f, ('$IP', 8080))
" || fail "producer to $IP failed"
    log "frame -> $IP"
done
sleep 3

log "verifying SHM SHA-256 convergence across all Pods"
HASHES=""
for p in $PODS; do
    H=$($K exec "$p" -c shm-debug -- sha256sum /dev/shm/concrete.data | awk '{print $1}')
    [ -n "$H" ] || fail "$p sha256 failed"
    HASHES="$HASHES $H"
done
UNIQUE=$(echo "$HASHES" | tr -s ' ' '\n' | sort -u | grep -c .)
[ "$UNIQUE" -eq 1 ] || fail "SHA mismatch across pods:$HASHES"
log "convergence OK: all 3 Pods share SHA-256 $HASHES"

log "ALL GREEN"
exit 0
