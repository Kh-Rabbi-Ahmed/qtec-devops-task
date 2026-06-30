# QTEC DevOps Engineer — Practical Task

A small production-style system demonstrating containerization, CI/CD automation,
traffic management (reverse proxy + load balancing), and basic observability.

Exposes one **GET** endpoint (`/status`) and one **POST** endpoint (`/data`), designed
to handle **~100 requests/sec** with **zero-downtime deployments**.

---

## 1. System Architecture

```
                         ┌─────────────────────┐
                         │      Client(s)       │
                         └──────────┬───────────┘
                                    │ :8080
                         ┌──────────▼───────────┐
                         │   Nginx (reverse      │
                         │   proxy + LB,         │
                         │   least_conn)         │
                         └──┬─────────┬───────┬──┘
                            │         │       │
                      ┌─────▼──┐ ┌────▼───┐ ┌─▼──────┐
                      │ api1   │ │ api2   │ │ api3   │   FastAPI + gunicorn/
                      │ :8000  │ │ :8000  │ │ :8000  │   uvicorn workers
                      └────┬───┘ └───┬────┘ └───┬────┘
                           │         │          │
                           └─────────┴────┬─────┘
                                           │ /metrics scrape
                                   ┌───────▼────────┐
                                   │   Prometheus    │
                                   └─────────────────┘
```

- **Nginx** sits in front of three identical API container replicas and load-balances
  traffic using `least_conn` (sends each request to whichever backend has the fewest
  active connections — better than naive round-robin under uneven latency).
- **3 FastAPI replicas** (`api1`, `api2`, `api3`) each run behind `gunicorn` with
  `uvicorn` workers, giving every replica multiple async worker processes.
- **Prometheus** scrapes `/metrics` from all three replicas for observability.

This same shape (LB + N replicas) is what `k8s/deployment.yaml` recreates inside
Kubernetes, and what `terraform/main.tf` recreates declaratively via IaC.

---

## 2. Containerization Approach

- **Multi-stage Dockerfile**: stage 1 installs Python dependencies into an isolated
  layer; stage 2 copies only the installed packages + app code into a slim runtime
  image — keeps the final image small and free of build tooling.
- **Non-root user**: the container runs as `appuser`, not root (security best
  practice, satisfies the bonus "non-root containers" requirement).
- **Environment-variable configuration**: `APP_VERSION`, `LOG_LEVEL`, `WORKERS` are
  all injected via env vars (`.env` file locally, Kubernetes `Secret`/`ConfigMap` in
  the cluster) — nothing is hardcoded in the image.
- **Built-in `HEALTHCHECK`**: Docker (and Kubernetes liveness/readiness probes) can
  detect an unhealthy container automatically via the `/health` endpoint.

Build and run standalone:
```bash
docker build -t qtec-devops-task-api .
docker run -p 8000:8000 --env-file .env.example qtec-devops-task-api
```

---

## 3. Running the Full Stack Locally

```bash
cp .env.example .env
docker compose up -d --build
```

| Service     | URL                              |
|-------------|-----------------------------------|
| API (via Nginx, load-balanced) | http://localhost:8080/status |
| Prometheus  | http://localhost:9090            |
| Direct replica access (debug) | http://localhost:8000 not exposed; only via Nginx |

Test the endpoints:
```bash
curl http://localhost:8080/status
curl -X POST http://localhost:8080/data -H "Content-Type: application/json" \
     -d '{"name": "cpu_usage", "value": 42.5}'
```
Calling `/status` repeatedly shows the `instance` field rotating between
`api1`/`api2`/`api3` hostnames — proof the load balancer is distributing traffic.

---

## 4. CI/CD Pipeline (`.github/workflows/ci-cd.yml`)

Runs automatically on every push/PR to `main`:

1. **Build & install** — sets up Python, installs dependencies.
2. **Run basic tests** — `pytest` against `app/test_main.py` (status, health, POST
   validation, metrics endpoint).
3. **Build the container image** — multi-stage Docker build, tagged with the commit
   SHA and `latest`, saved as a build artifact.
4. **Deploy** — (on `main` only) loads the built image and triggers the zero-downtime
   rolling deploy described below. In this demo environment the deploy step prints
   what it would run on a real server; in production it would `ssh` into the host (or
   call `kubectl rollout` for the Kubernetes path) to execute `scripts/deploy.sh`.

---

## 5. How Zero-Downtime Deployment Works

**Docker Compose path** (`scripts/deploy.sh`):
- The 3 API replicas are updated **one at a time**, never all at once.
- After each replica is rebuilt and restarted, the script waits for its Docker
  `HEALTHCHECK` to report `healthy` before moving to the next one.
- While one replica is restarting, Nginx's `least_conn` upstream simply routes all
  traffic to the other two healthy replicas. `proxy_next_upstream` also makes Nginx
  automatically retry a different backend if a request happens to hit the replica
  mid-restart — so no client request ever fails.
- Net result: at every moment during the deploy, at least 2 of 3 replicas are serving
  traffic — zero downtime.

**Kubernetes path** (`k8s/deployment.yaml`):
- Uses the built-in `RollingUpdate` strategy with `maxUnavailable: 0` and
  `maxSurge: 1` — Kubernetes always keeps the full replica count available, briefly
  running one extra pod while the old one is drained, and only routes traffic to a
  new pod once its `readinessProbe` passes.

---

## 6. Logging & Monitoring Setup

- **Application logs**: structured JSON logs written to stdout (`logging` module in
  `main.py`), automatically captured by `docker logs <container>` or
  `kubectl logs`. No log files to manage inside the container.
- **Request logs**: a custom middleware logs every request's method, path, status
  code, latency, and which container instance handled it.
- **Nginx access/error logs**: custom `log_format` includes which upstream served
  each request and the request time — useful for spotting load-balancing issues.
- **Prometheus metrics** (`/metrics` on each replica):
  - `http_requests_total{method, path, status_code}` — request counts.
  - `http_request_duration_seconds` — latency histogram.
  Prometheus (`scripts/prometheus.yml`) scrapes all three replicas every 10s, so a
  Grafana dashboard (or `kubectl port-forward` + browser) can graph total throughput,
  error rate, and p95 latency per replica.
- **Health checks**: `/health` is used by Docker `HEALTHCHECK` and Kubernetes
  liveness/readiness probes to detect and automatically replace unhealthy instances.

---

## 7. How the System Handles ~100 Requests/Sec

Layered approach, from inside-out:

1. **Async workers per replica**: each replica runs `gunicorn` with 4
   `uvicorn.workers.UvicornWorker` processes (`WORKERS` env var). FastAPI's async
   I/O lets a single worker handle many concurrent requests without blocking,
   comfortably covering ~25-30 req/sec per worker for this lightweight workload —
   ~100-120 req/sec per replica.
2. **Multiple replicas behind a load balancer**: 3 replicas × ~100 req/sec each
   gives well over 3x headroom above the ~100 req/sec target, so the system stays
   healthy even if one replica is down or mid-deploy.
3. **`least_conn` load balancing**: avoids overloading any single replica when
   request latency varies.
4. **Horizontal scaling on demand**:
   - Docker Compose: bump replica count manually (add `api4`, `api5`, ... to
     `docker-compose.yml`, or use `terraform apply -var replica_count=5`).
   - Kubernetes: `k8s/hpa.yaml` auto-scales from 3 to 10 pods based on CPU
     utilization (target 70%), so traffic spikes are absorbed automatically without
     manual intervention.
5. **Stateless API design**: no in-process session state tying a client to a
   specific replica, so any replica can serve any request — a precondition for both
   load balancing and autoscaling to work correctly.

---

## 8. Bonus Features Implemented

| Feature | Where |
|---|---|
| Container orchestration (Kubernetes) | `k8s/deployment.yaml`, `service.yaml`, `ingress.yaml` — rolling updates, resource limits, probes |
| Horizontal scaling | `k8s/hpa.yaml` — CPU-based autoscaling 3→10 pods |
| Infrastructure as Code | `terraform/main.tf` — declaratively provisions the same network/containers as docker-compose, using the Docker provider (same pattern extends directly to `aws`/`google` providers for real cloud infra) |
| Secrets management | `terraform/vault.tf` — HashiCorp Vault KV secret pattern; `k8s/secret.example.yaml` shows how secrets are consumed via `envFrom`/`secretRef` rather than hardcoded; `.env` is git-ignored |
| No hardcoded credentials | All config via env vars / Vault; `.env.example` only contains placeholders |
| Non-root containers | Dockerfile creates and switches to `appuser` |

---

## 9. Project Structure

```
.
├── app/
│   ├── main.py              # FastAPI service (GET /status, POST /data, /health, /metrics)
│   ├── test_main.py         # pytest test suite (run by CI)
│   ├── requirements.txt
│   └── requirements-dev.txt
├── Dockerfile                # multi-stage, non-root, production-ready
├── docker-compose.yml         # 3 API replicas + Nginx + Prometheus
├── nginx/
│   └── nginx.conf             # reverse proxy + least_conn load balancing
├── scripts/
│   ├── deploy.sh               # zero-downtime rolling deploy
│   └── prometheus.yml          # Prometheus scrape config
├── k8s/
│   ├── deployment.yaml          # RollingUpdate, probes, resource limits
│   ├── service.yaml
│   ├── ingress.yaml
│   ├── hpa.yaml                 # autoscaling
│   └── secret.example.yaml      # secrets-management pattern (template only)
├── terraform/
│   ├── main.tf                  # IaC for local infra (Docker provider)
│   └── vault.tf                 # secrets-management IaC pattern
├── .github/workflows/ci-cd.yml  # build -> test -> build image -> deploy
├── .env.example
└── .gitignore
```

---

## 10. Notes / Assumptions

- This is a **local Docker/VPS demo**, not deployed to a public cloud — running it
  is fully reproducible with `docker compose up -d --build` on any machine with
  Docker installed.
- The in-memory data store in `/data` is for demonstration only; a real production
  system would back it with PostgreSQL/etc., with the connection string sourced from
  Vault as shown in `terraform/vault.tf`.
- Kubernetes and Terraform configs are included to demonstrate the patterns and are
  written to be directly usable against a real cluster/cloud account by swapping in
  real credentials — they're not run as part of this local demo.
