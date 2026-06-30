#!/usr/bin/env bash
# Zero-downtime rolling deployment for the QTEC API.
#
# Since 3 API replicas sit behind Nginx (least_conn upstream), we can
# rebuild and restart them ONE AT A TIME. Nginx's `proxy_next_upstream`
# and passive health checks automatically stop sending traffic to a
# replica the moment it goes down, and resume once it's healthy again —
# so users never hit a dead backend.
#
# Usage: ./scripts/deploy.sh

set -euo pipefail

REPLICAS=("api1" "api2" "api3")
HEALTH_URL_TEMPLATE="http://localhost:8080/status"  # via nginx, proves LB still serving
MAX_WAIT=30

echo "==> Building new image..."
docker compose build

for replica in "${REPLICAS[@]}"; do
  echo "==> Rolling update: ${replica}"

  # Recreate just this one replica with the new image.
  docker compose up -d --no-deps --build "${replica}"

  echo "    Waiting for ${replica} container health check to pass..."
  waited=0
  until [ "$(docker inspect -f '{{.State.Health.Status}}' "qtec-${replica/api/api-}" 2>/dev/null || echo starting)" = "healthy" ]; do
    sleep 2
    waited=$((waited + 2))
    if [ "$waited" -ge "$MAX_WAIT" ]; then
      echo "    ERROR: ${replica} did not become healthy in ${MAX_WAIT}s — aborting rollout."
      exit 1
    fi
  done
  echo "    ${replica} is healthy."

  # Sanity check: confirm the overall service (through Nginx) is still up.
  if ! curl -fsS "${HEALTH_URL_TEMPLATE}" > /dev/null; then
    echo "    ERROR: Service unreachable through Nginx after updating ${replica} — aborting."
    exit 1
  fi
  echo "    Service still responding through Nginx. Proceeding to next replica."
done

echo "==> Rolling deployment complete. All replicas updated with zero downtime."
