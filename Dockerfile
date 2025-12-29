# Cluster-in-a-container image using Docker-in-Docker + k3d
# This image will run a full k3d cluster inside the container and
# expose the HTTP entrypoint via container port 8080.
#
# Usage (from repo root):
#   docker build -t wiki-k3d .
#   docker run --privileged -p 8080:8080 --name wiki-k3d wiki-k3d
#
# After the container is up, the following URLs on the *host* should work:
#   http://localhost:8080/users
#   http://localhost:8080/posts
#   http://localhost:8080/grafana

FROM docker:dind

# Install tools: curl, bash, kubectl, helm, k3d
RUN apk add --no-cache bash curl ca-certificates openssl tar gzip && \
    update-ca-certificates

# Install kubectl
ENV KUBECTL_VERSION=v1.30.0
RUN curl -L "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/amd64/kubectl" -o /usr/local/bin/kubectl && \
    chmod +x /usr/local/bin/kubectl

# Install Helm
ENV HELM_VERSION=v3.15.4
RUN curl -L "https://get.helm.sh/helm-${HELM_VERSION}-linux-amd64.tar.gz" -o /tmp/helm.tar.gz && \
    tar -xz -C /tmp -f /tmp/helm.tar.gz && \
    mv /tmp/linux-amd64/helm /usr/local/bin/helm && \
    chmod +x /usr/local/bin/helm && \
    rm -rf /tmp/linux-amd64 /tmp/helm.tar.gz

# Install k3d
RUN curl -s https://raw.githubusercontent.com/k3d-io/k3d/main/install.sh | bash

WORKDIR /workspace

# Copy Helm chart and FastAPI service into the image
COPY wiki_chart/ ./wiki_chart/
COPY wiki_service/ ./wiki_service/

# Helper script that will:
#  - wait for Docker (DinD) daemon
#  - build the FastAPI image
#  - create a k3d cluster with loadbalancer port 8080 -> 80
#  - import the FastAPI image into the cluster
#  - install ingress-nginx
#  - deploy the wiki Helm chart
COPY cluster-entrypoint.sh /usr/local/bin/cluster-entrypoint.sh
COPY docker-entry.sh /usr/local/bin/docker-entry.sh
RUN chmod +x /usr/local/bin/cluster-entrypoint.sh /usr/local/bin/docker-entry.sh

# Use a custom entrypoint that starts the inner Docker daemon (dockerd)
# and then runs the cluster bootstrap script.
ENTRYPOINT ["/usr/local/bin/docker-entry.sh"]
