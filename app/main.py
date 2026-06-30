"""
QTEC DevOps Practical Task - Demo API Service
Exposes:
  GET  /status   -> health/status check
  POST /data     -> accepts JSON payload, stores in-memory, returns confirmation
  GET  /metrics  -> Prometheus-compatible metrics
  GET  /health   -> liveness/readiness probe (used by Docker/K8s)
"""
import logging
import os
import socket
import time
from datetime import datetime, timezone
from typing import Any

from fastapi import FastAPI, Request, status
from fastapi.responses import JSONResponse, PlainTextResponse
from pydantic import BaseModel
from prometheus_client import Counter, Histogram, generate_latest, CONTENT_TYPE_LATEST

# ---------------------------------------------------------------------------
# Logging setup (structured, goes to stdout -> picked up by `docker logs`)
# ---------------------------------------------------------------------------
logging.basicConfig(
    level=os.getenv("LOG_LEVEL", "INFO"),
    format='{"time": "%(asctime)s", "level": "%(levelname)s", "message": "%(message)s"}',
)
logger = logging.getLogger("qtec-api")

APP_VERSION = os.getenv("APP_VERSION", "1.0.0")
INSTANCE_ID = socket.gethostname()  # useful to prove load-balancing across replicas

app = FastAPI(title="QTEC DevOps Practical Task API", version=APP_VERSION)

# In-memory store (demo purposes only — would be a DB in real production)
DATA_STORE: list[dict[str, Any]] = []

# ---------------------------------------------------------------------------
# Prometheus metrics
# ---------------------------------------------------------------------------
REQUEST_COUNT = Counter(
    "http_requests_total", "Total HTTP requests", ["method", "path", "status_code"]
)
REQUEST_LATENCY = Histogram(
    "http_request_duration_seconds", "Request latency", ["method", "path"]
)


@app.middleware("http")
async def log_and_measure_requests(request: Request, call_next):
    start = time.time()
    response = await call_next(request)
    duration = time.time() - start

    REQUEST_COUNT.labels(request.method, request.url.path, response.status_code).inc()
    REQUEST_LATENCY.labels(request.method, request.url.path).observe(duration)

    logger.info(
        f'{request.method} {request.url.path} -> {response.status_code} '
        f'({duration*1000:.2f}ms) instance={INSTANCE_ID}'
    )
    return response


# ---------------------------------------------------------------------------
# Schemas
# ---------------------------------------------------------------------------
class DataPayload(BaseModel):
    name: str
    value: Any


# ---------------------------------------------------------------------------
# Routes
# ---------------------------------------------------------------------------
@app.get("/status")
async def get_status():
    """Required GET endpoint."""
    return {
        "status": "ok",
        "version": APP_VERSION,
        "instance": INSTANCE_ID,
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "uptime_records_stored": len(DATA_STORE),
    }


@app.post("/data", status_code=status.HTTP_201_CREATED)
async def post_data(payload: DataPayload):
    """Required POST endpoint."""
    record = payload.model_dump()
    record["received_at"] = datetime.now(timezone.utc).isoformat()
    record["instance"] = INSTANCE_ID
    DATA_STORE.append(record)
    logger.info(f"Stored new record: {record}")
    return {"message": "data received", "record": record}


@app.get("/health")
async def health():
    """Used by Docker HEALTHCHECK / Kubernetes liveness & readiness probes."""
    return {"status": "healthy", "instance": INSTANCE_ID}


@app.get("/metrics")
async def metrics():
    """Prometheus scrape endpoint."""
    return PlainTextResponse(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.exception_handler(Exception)
async def unhandled_exception_handler(request: Request, exc: Exception):
    logger.error(f"Unhandled error on {request.url.path}: {exc}")
    return JSONResponse(status_code=500, content={"error": "internal server error"})
