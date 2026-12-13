#!/usr/bin/env bash
# Proves the zero-downtime claim on a throw-away kind cluster.
# 1. Builds two image versions, loads them into kind (no registry needed).
# 2. Deploys version A, then starts an in-cluster client that polls /healthz every 100 ms.
# 3. Rolls out version B and counts every non-200 response.
# Requires: docker, kind, kubectl. Creates and deletes a kind cluster named "dc-rolling".
set -euo pipefail

CLUSTER=dc-rolling
IMAGE=ghcr.io/avsk-net/devops-challenge-2025
ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
OUT="${ROOT}/docs/evidence/k8s-rolling-update.txt"

cleanup() { kind delete cluster --name "$CLUSTER" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

log() { echo "[$(date -u +%H:%M:%S)] $*"; }

kind create cluster --name "$CLUSTER" --image kindest/node:v1.32.2 --wait 120s >/dev/null
kubectl config use-context "kind-${CLUSTER}" >/dev/null

for v in 1.0.0 1.0.1; do
  docker build -q -t "${IMAGE}:${v}" --build-arg API_VERSION="$v" "$ROOT" >/dev/null
  kind load docker-image "${IMAGE}:${v}" --name "$CLUSTER" >/dev/null
done

# Render the overlay with version 1.0.0 and apply it. The API key is a dummy: the readiness probe
# does not call the weather API, so the test does not depend on the upstream.
render() {
  local v=$1
  mkdir -p "$WORK/$v"
  cp -r "$ROOT/k8s" "$WORK/$v/"
  sed -i "s/newTag: 0.0.0.*/newTag: ${v}/" "$WORK/$v/k8s/overlays/eks/kustomization.yaml"
  (cd "$WORK/$v/k8s/overlays/eks" && kubectl kustomize .)
}

kubectl create namespace weather-api --dry-run=client -o yaml | kubectl apply -f - >/dev/null
kubectl -n weather-api create secret generic weather-api-secret \
  --from-literal=WEATHER_API_KEY=dummy-key --dry-run=client -o yaml | kubectl apply -f - >/dev/null
render 1.0.0 | kubectl apply -f - >/dev/null
kubectl -n weather-api rollout status deploy/weather-api --timeout=180s
log "version A deployed"

# In-cluster client: the app image itself (already loaded, no extra pull). It polls the Service
# every 100 ms and prints: time, HTTP status, and the version reported by /api/hello.
# The ClusterIP is used instead of the DNS name: name lookups inside a fresh kind pod can stall,
# and urllib's timeout does not cover name resolution.
CLUSTER_IP=$(kubectl -n weather-api get svc weather-api -o jsonpath='{.spec.clusterIP}')
POLLER="import time, json, urllib.request, urllib.error
while True:
    try:
        r = urllib.request.urlopen('http://${CLUSTER_IP}/api/hello', timeout=2)
        code, ver = r.status, json.load(r)['version']
    except urllib.error.HTTPError as e:
        code, ver = e.code, 'none'
    except Exception as e:
        code, ver = 'ERR ' + type(e).__name__, 'none'
    print(time.time(), code, ver, flush=True)
    time.sleep(0.1)"
# Run in the default namespace: the weather-api namespace enforces the "restricted" pod standard.
kubectl run poller --namespace=default --image="${IMAGE}:1.0.0" --image-pull-policy=Never \
  --restart=Never --command -- python -c "$POLLER" >/dev/null
kubectl wait --namespace=default --for=condition=Ready pod/poller --timeout=120s >/dev/null
sleep 5

log "starting rolling update to version B"
render 1.0.1 | kubectl apply -f - >/dev/null
kubectl -n weather-api rollout status deploy/weather-api --timeout=300s
sleep 5
kubectl logs --namespace=default poller > "$WORK/poll.log"
kubectl delete --namespace=default pod poller --now >/dev/null

total=$(wc -l < "$WORK/poll.log")
bad=$(awk '$2 != 200' "$WORK/poll.log" | wc -l)
a=$(awk '$3=="1.0.0"' "$WORK/poll.log" | wc -l)
b=$(awk '$3=="1.0.1"' "$WORK/poll.log" | wc -l)
{
  echo "Rolling update test (kind ${CLUSTER}, $(kubectl version --client -o json 2>/dev/null | sed -n 's/.*"gitVersion": *"\([^"]*\)".*/kubectl \1/p' | head -1))"
  echo "Date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "Requests sent during rollout: ${total}"
  echo "Requests answered by version 1.0.0: ${a}"
  echo "Requests answered by version 1.0.1: ${b}"
  echo "Requests that did not return HTTP 200: ${bad}"
  echo
  echo "Non-200 responses (should be none):"
  awk '$2 != 200' "$WORK/poll.log" | head -20
} | tee "$OUT"

# The poller must have sampled enough requests during the rollout, and must have seen both versions.
# A short rollout gives fewer samples, so the threshold is low; the zero-failure check is the real test.
if [ "$total" -lt 30 ] || [ "$a" -eq 0 ] || [ "$b" -eq 0 ]; then
  log "FAILED: not enough samples (${total}) or a version was never seen (A=${a}, B=${b})"
  exit 1
fi
if [ "$bad" -ne 0 ] || [ "$b" -eq 0 ]; then
  log "FAILED: downtime or version did not change"
  exit 1
fi
log "PASSED: zero failed requests during the rollout"
