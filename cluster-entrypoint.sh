#!/usr/bin/env bash
set -euo pipefail

CLUSTER_NAME="wiki-cluster"
APP_IMAGE="test:latest"
HELM_RELEASE="wiki"

# Ensure the Docker CLI talks to the *inner* DinD daemon, not any
# host Docker context that might be exported via DOCKER_HOST/etc.
unset DOCKER_HOST DOCKER_TLS_VERIFY DOCKER_CERT_PATH DOCKER_CONTEXT || true

MAX_DOCKER_WAIT=60

echo "[entrypoint] Waiting for Docker daemon to be ready..."
for i in $(seq 1 "$MAX_DOCKER_WAIT"); do
  if docker info >/dev/null 2>&1; then
    echo "[entrypoint] Docker daemon is ready (docker info succeeded)."
    ready=1
    break
  fi
  echo "[entrypoint] Docker not ready yet (attempt ${i}/${MAX_DOCKER_WAIT})..."
  sleep 1
done

if [ "${ready:-0}" -ne 1 ]; then
  echo "[entrypoint] ERROR: Docker daemon did not become ready after ${MAX_DOCKER_WAIT} seconds." >&2
  echo "[entrypoint] Last docker info output:" >&2
  docker info || true
  exit 1
fi

echo "[entrypoint] Docker daemon is ready. Building FastAPI application image (${APP_IMAGE})..."
# Build the FastAPI image from the included wiki_service Dockerfile
# so that it can be imported into the k3d cluster.

docker build -t "${APP_IMAGE}" /workspace/wiki_service

echo "[entrypoint] Creating k3d cluster '${CLUSTER_NAME}' if it does not exist..."
if ! k3d cluster list | grep -q "^${CLUSTER_NAME}\\b"; then
  # Expose HTTP entrypoint from the k3d loadbalancer on container port 8080.
  # When the outer container is run with -p 8080:8080, the host will be able
  # to reach the ingress controller and all HTTP services via localhost:8080.
  k3d cluster create "${CLUSTER_NAME}" \
    --api-port 6443 \
    --port 8080:80@loadbalancer \
    --agents 1 \
    --k3s-arg "--disable=traefik@server:0" \
    --wait
else
  echo "[entrypoint] k3d cluster '${CLUSTER_NAME}' already exists, skipping creation."
fi

echo "[entrypoint] Ensuring local PV directory exists on k3d agent nodes..."
PV_DIR="/var/lib/postgres-data"

# Older k3d versions do not support --cluster on `k3d node list`,
# so we filter by the conventional k3d node naming pattern instead.
AGENT_NODES=$(k3d node list | awk -v cname="k3d-${CLUSTER_NAME}-agent" '$1 ~ cname {print $1}')

for node in ${AGENT_NODES}; do
  echo "[entrypoint] Creating ${PV_DIR} on node ${node}..."
  docker exec "${node}" mkdir -p "${PV_DIR}"
  # Relax permissions while debugging; adjust as needed for stricter setups.
  docker exec "${node}" chmod 777 "${PV_DIR}" || true
done

echo "[entrypoint] Importing application image into k3d cluster..."
k3d image import "${APP_IMAGE}" -c "${CLUSTER_NAME}"

# Ensure kubectl talks to the newly-created cluster by generating
# a kubeconfig via k3d (avoid relying on internal k3d paths).
echo "[entrypoint] Setting up kubeconfig for cluster '${CLUSTER_NAME}'..."
mkdir -p /root/.kube
KUBECONFIG_PATH="/root/.kube/config"
k3d kubeconfig get "${CLUSTER_NAME}" > "${KUBECONFIG_PATH}"
export KUBECONFIG="${KUBECONFIG_PATH}"

echo "[entrypoint] Verifying Kubernetes API connectivity..."
MAX_API_WAIT=60
for i in $(seq 1 "${MAX_API_WAIT}"); do
  if kubectl cluster-info >/dev/null 2>&1; then
    echo "[entrypoint] Kubernetes API is reachable."
    api_ready=1
    break
  fi
  echo "[entrypoint] Kubernetes API not reachable yet (attempt ${i}/${MAX_API_WAIT})..."
  sleep 2
done

if [ "${api_ready:-0}" -ne 1 ]; then
  echo "[entrypoint] ERROR: Kubernetes API not reachable after ${MAX_API_WAIT} attempts." >&2
  kubectl cluster-info || true
  exit 1
fi

echo "[entrypoint] Waiting for cluster nodes to become Ready..."
kubectl wait --for=condition=Ready nodes --all --timeout=180s || true

# Install ingress-nginx so that the Ingress with className "nginx" is reconciled.
# This uses Helm inside the cluster.
if ! kubectl get ns ingress-nginx >/dev/null 2>&1; then
  echo "[entrypoint] Installing ingress-nginx via Helm..."
  kubectl create namespace ingress-nginx || true
  helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
  helm repo update
  helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
    --namespace ingress-nginx \
    --set controller.publishService.enabled=true 
else
  echo "[entrypoint] ingress-nginx already installed, skipping."
fi

# Ensure ingress-nginx controller and its admission webhook are ready
# before deploying any Ingress resources that rely on them.
echo "[entrypoint] Waiting for ingress-nginx controller to be Available..."
if ! kubectl -n ingress-nginx wait --for=condition=Available deployment/ingress-nginx-controller --timeout=300s; then
  echo "[entrypoint] WARNING: ingress-nginx controller did not become Available within timeout." >&2
  kubectl -n ingress-nginx get pods -o wide || true
fi

echo "[entrypoint] Waiting for ingress-nginx admission webhook service endpoints..."
MAX_ADM_WAIT=60
for i in $(seq 1 "${MAX_ADM_WAIT}"); do
  if kubectl -n ingress-nginx get endpoints ingress-nginx-controller-admission -o jsonpath='{.subsets[*].addresses[*].ip}' 2>/dev/null | grep -q '\S'; then
    echo "[entrypoint] ingress-nginx admission webhook service has endpoints."
    adm_ready=1
    break
  fi
  echo "[entrypoint] Admission webhook endpoints not ready yet (attempt ${i}/${MAX_ADM_WAIT})..."
  sleep 2
done

if [ "${adm_ready:-0}" -ne 1 ]; then
  echo "[entrypoint] WARNING: ingress-nginx admission webhook endpoints not ready after ${MAX_ADM_WAIT} attempts; continuing anyway." >&2
fi

# Deploy the wiki Helm chart (FastAPI + Postgres + Prometheus + Grafana)
# We override fastapi.image_name so that the chart uses the locally built image.
echo "[entrypoint] Deploying wiki Helm chart..."
helm upgrade --install "${HELM_RELEASE}" /workspace/wiki_chart \
  --namespace default \
  --create-namespace \
  --set fastapi.image_name="${APP_IMAGE}"

cat <<EOF
[entrypoint] Cluster is ready.

You can now reach the services from the host (assuming you ran the container with -p 8080:8080):
  FastAPI users API:   http://localhost:8080/users
  FastAPI posts API:   http://localhost:8080/posts
  Grafana UI:          http://localhost:8080/grafana

This container will stay running so you can exec into it and inspect the cluster, e.g.:
  docker exec -it wiki-k3d kubectl get pods -A
EOF

# Keep the container alive so the k3d cluster continues running
sleep infinity


