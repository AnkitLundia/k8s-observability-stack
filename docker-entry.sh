#!/usr/bin/env bash
set -euo pipefail

# Start the inner Docker daemon using the official dockerd entrypoint script.
# Run it in the background so we can proceed with cluster setup in this process.
dockerd-entrypoint.sh dockerd &

# Optional: small delay to let dockerd begin startup; the cluster script
# has its own robust wait loop using `docker info`, so this is just to
# avoid log interleaving at the very beginning.
sleep 10s

docker info

# Now run the cluster bootstrap script (this will wait until docker is ready).
exec /usr/local/bin/cluster-entrypoint.sh
