# Wiki FastAPI Monitoring Stack in K8S

This repository contains a FastAPI service (`wiki-service`) and a Helm chart (`wiki-chart`) that deploys:

- FastAPI application exposing user and post APIs with Prometheus metrics
- PostgreSQL backing database
- Prometheus for scraping FastAPI metrics
- Grafana with a preconfigured dashboard

The stack can be deployed in two modes:

- **Mode A: k3d + cluster-entrypoint.sh** (self-contained environment in Docker)
- **Mode B: Any local Kubernetes cluster** using the Dockerfile in `wiki-service` and the Helm chart in `wiki-chart`

## Prerequisites

- Docker
- kubectl
- Helm 3
- For Mode A: k3d (handled from inside the `cluster-entrypoint.sh` container)
- For Mode B: an existing local Kubernetes cluster (Docker Desktop, kind, minikube, k3s, etc.)

## Comments on the problem statement

- It mentions you will only run "docker build ." but any and all deployments would need some image name and tag to be specified.
- I have provided both ways to build the image and deploy it to the cluster.
- Problem asked to expose only /users/*, /posts/* and /grafana/d/creation-dashboard-678/creation endpoints. I have also exposed all endpoints specified in the [wiki-service/README.md]README.md provided. It was easier to verify and debug. But they can easily be hidden and invoked in the background. We would need to remove their paths from [wiki-chart/templates/ingress.yaml]Ingress. The "*" after the endpoints was confusing as it was not clear if the read endpoints should be behind it as well. Judging from the README provided, the endpoints for POST and GET differ in the path. Eg: GET /user/{id}, POST /users
- I have not made changes in the code to put all endpoints behind a common /users/* and /posts/*.

---

## Mode A: k3d using cluster-entrypoint.sh

In this mode, you run a Docker container that:

1. Waits for an inner Docker daemon to be ready
2. Builds the FastAPI image from `wiki-service/Dockerfile`
3. Creates a k3d cluster (`wiki-cluster`)
4. Imports the built image into the k3d cluster
5. Sets up kubeconfig to talk to the cluster
6. Installs `ingress-nginx` via Helm
7. Deploys the `wiki-chart` Helm chart
8. Prepares a local directory on the k3d agent node for the Postgres local PV

### Steps

1. Build (or pull) the outer container image that contains `cluster-entrypoint.sh` and required CLIs (`docker`, `k3d`, `kubectl`, `helm`).

  ```bash
  docker build -t wiki-k3d .
  ```

2. Run the container with the Docker socket mounted and port 8080 exposed, for example:

   ```bash
   docker run --privileged -d  -p 8080:8080 --name wiki-k3d wiki-k3d
   ```

3. If you run the container in detached mode, you can follow the logs with:

   ```bash
   docker logs -f wiki-k3d
   ```
    The final log would be **"This container will stay running so you can exec into it and inspect the cluster, e.g.:
  docker exec -it wiki-k3d kubectl get pods -A"**
    The script will take a few minutes to complete.

4. After the logs report that the cluster is ready, you can check if pods are up and running with the following commands:

```bash
docker exec -it wiki-k3d bash
kubectl get all
```

5. Once the pods are up and running, you can access the FastAPI API via ingress nginx:
   - FastAPI API via ingress nginx:
     - `POST http://localhost:8080/users`
     - `POST http://localhost:8080/posts`
     - `GET  http://localhost:8080/user/{id}`
     - `GET  http://localhost:8080/posts/{id}`
     - `GET  http://localhost:8080/metrics`
     - `GET  http://localhost:8080/docs` (Swagger UI)

   - Grafana UI and dashboard:
     - Main UI: `http://localhost:8080/grafana`
     - Dashboard: `http://localhost:8080/grafana/d/creation-dashboard-678/creation`
     - Username and password are the same as mentioned in the problem statement.

5. You can inspect the cluster from the host via:

   ```bash
   docker exec -it wiki-k3d kubectl get pods -A
   docker exec -it wiki-k3d kubectl get svc -A
   ```

Resources are capped (for the app + monitoring stack) at approximately:

- **CPU limits:** 2 cores total
- **Memory limits:** 4Gi total
- **Postgres storage:** PVC requests 1Gi on a 5Gi local PV

### Testing 

The same curl commands as present in the provided [wiki-service/README.md]README.md would work. 

---

## Mode B: Any local Kubernetes cluster

In this mode you:

- Use your own local cluster (Docker Desktop, kind, minikube, etc.)
- Build the FastAPI image from `wiki-service/Dockerfile`
- Make the image visible to the cluster
- Deploy the Helm chart `wiki-chart` into that cluster

### 1. Build the FastAPI Docker image

From the repo root:

```bash
cd wiki-service
# Choose any name you like; example:
docker build -t wiki-service:dev .
```

### 2. Make the image available to your cluster

This depends on your local Kubernetes distribution:

- **Docker Desktop / Rancher Desktop:**
  - The cluster shares the Docker daemon, so `wiki-service:dev` is already available.

- **kind:**

  ```bash
  kind load docker-image wiki-service:dev --name <your-kind-cluster-name>
  ```

- **minikube:**

  ```bash
  minikube image load wiki-service:dev
  ```

- **Remote or other cluster:**

  - Push to a registry your cluster can reach:

    ```bash
    docker tag wiki-service:dev <your-registry>/wiki-service:dev
    docker push <your-registry>/wiki-service:dev
    ```

  - Then point `fastapi.image_name` at that full reference.

### 3. Deploy the Helm chart

#### 3.1 PV/StorageClass already provisioned (dynamic storage)

From the repo root:

```bash
cd wiki-chart

# Use the cluster's default StorageClass for Postgres
helm upgrade --install wiki . \
  --namespace wiki \
  --create-namespace \
  --set fastapi.image_name="wiki-service:dev" \
  --set persistence.postgres.storageClass="" \
  --set persistence.postgres.createLocalPV=false
```

This will:

- Deploy FastAPI, Postgres, Prometheus, and Grafana to the `wiki` namespace
- Create a Postgres PVC of 1Gi using the cluster's default StorageClass
- Use the image `wiki-service:dev` for the FastAPI deployment

#### 3.2 Local persistent volume setup

If you want to **reuse the k3d-style local PV setup** (e.g. a local path on the node), and PV/StorageClass are **not already provisioned**, you can let the chart create them:

```bash
# Create a local PV + StorageClass via Helm (k3d-style)
helm upgrade --install wiki . \
  --namespace wiki \
  --create-namespace \
  --set fastapi.image_name="wiki-service:dev" \
  --set persistence.postgres.storageClass="postgres-persistence" \
  --set persistence.postgres.createLocalPV=true
```

**NOTE: Ensure that the local PV path exists on the node(s) where Postgres may run, for example:**
```bash
# Example for a single-node cluster where you can exec into the node
kubectl debug node/<your-node-name> -it --image=busybox -- chroot /host sh
mkdir -p /var/lib/postgres-data
exit
```

#### 3.3 Ingress controller configuration (Mode B)

**Case 1: Ingress controller already provisioned**

If your cluster already has an ingress controller with class `nginx` (for example Docker Desktop, minikube with ingress addon, etc.):

```bash
kubectl get ingressclass
# Ensure there is a class named "nginx"

# Then just deploy the chart as above; no extra steps needed.
```

Keep these defaults in `values.yaml` or override via `--set`:

```yaml
ingress:
  enabled: true
  className: nginx
```

**Case 2: No ingress controller yet – install ingress-nginx**

If `kubectl get ingressclass` shows no suitable controller, install ingress-nginx:

```bash
kubectl create namespace ingress-nginx || true
helm repo add ingress-nginx https://kubernetes.github.io/ingress-nginx
helm repo update
helm upgrade --install ingress-nginx ingress-nginx/ingress-nginx \
  --namespace ingress-nginx \
  --set controller.publishService.enabled=true
```

Then deploy the `wiki` chart (Option A or B above) with:

```bash
helm upgrade --install wiki . \
  --namespace wiki \
  --create-namespace \
  --set fastapi.image_name="wiki-service:dev" \
  --set ingress.enabled=true \
  --set ingress.className=nginx
```

If you prefer not to install an ingress controller, you can skip Ingress entirely and use port-forwarding instead of Ingress:

```bash
kubectl port-forward -n wiki svc/wiki-fastapi-monitoring-stack-fastapi 8000:8000

# Then from your host:
curl -X POST http://localhost:8000/users \
  -H "Content-Type: application/json" \
  -d '{"name": "Alice"}'
```

### 4. Accessing the services (Mode B)

If your cluster has an ingress controller and you leave `ingress.enabled=true` with host `localhost` and className `nginx`, then after exposing the ingress externally according to your distribution, you can use the same URLs as Mode A:

To get the ingress host, run:
```bash
kubectl get services -n ingress-nginx
```

- FastAPI endpoints under `http://<your-ingress-host>/`
- Grafana under `http://<your-ingress-host>/grafana`

If you use port-forwarding instead:

- FastAPI:

  ```bash
  kubectl port-forward -n wiki svc/wiki-fastapi-monitoring-stack-fastapi 8000:8000 &
  curl http://localhost:8000/docs
  ```

- Prometheus:

  ```bash
  kubectl port-forward -n wiki svc/wiki-fastapi-monitoring-stack-prometheus 9090:9090 &
  open http://localhost:9090
  ```

- Grafana:

  ```bash
  kubectl port-forward -n wiki svc/wiki-fastapi-monitoring-stack-grafana 3000:3000 &
  open http://localhost:3000
  ```

### Testing 

The same curl commands as present in the provided [wiki-service/README.md]README.md would work. 

---

## Resource Limits Summary

The Helm chart is configured so that the application + monitoring stack uses at most:

- **CPU limits:** 2 cores total
- **Memory limits:** 4Gi total
- **Postgres storage:**
  - PVC requests 1Gi (`persistence.postgres.size`)
  - Backed by a 5Gi local PV in k3d mode (when `createLocalPV=true`)

System components (kube-system, ingress controller, etc.) and any other applications are **additional** to these limits.

---

## Cleaning Up

- To remove the Helm release:

  ```bash
  helm uninstall wiki -n wiki || helm uninstall wiki -n default
  ```

- To delete the k3d cluster (Mode A):

  ```bash
  k3d cluster delete wiki-cluster
  ```
