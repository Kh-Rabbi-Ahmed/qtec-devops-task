# ---------- Stage 1: build dependencies ----------
FROM python:3.12-slim AS builder

WORKDIR /build
COPY app/requirements.txt .
RUN pip install --no-cache-dir --user -r requirements.txt

# ---------- Stage 2: final runtime image ----------
FROM python:3.12-slim

# Security: create a non-root user to run the app (bonus requirement)
RUN groupadd -r appgroup && useradd -r -g appgroup -d /home/appuser -m appuser

WORKDIR /app

# Copy installed packages from builder stage
COPY --from=builder /root/.local /home/appuser/.local
COPY app/main.py .

# Make sure scripts/packages installed for appuser are usable
ENV PATH=/home/appuser/.local/bin:$PATH \
    PYTHONUNBUFFERED=1 \
    APP_VERSION=1.0.0 \
    LOG_LEVEL=INFO \
    WORKERS=4

# Drop root privileges
RUN chown -R appuser:appgroup /app
USER appuser

EXPOSE 8000

# Container-level health check (also used by docker-compose & orchestrators)
HEALTHCHECK --interval=15s --timeout=3s --start-period=5s --retries=3 \
    CMD python -c "import urllib.request; urllib.request.urlopen('http://localhost:8000/health')" || exit 1

# gunicorn + uvicorn workers: each worker handles concurrent async requests.
# 4 workers x ~25-30 req/sec/worker comfortably covers the ~100 req/sec target.
# WORKERS is configurable via env var for easy scaling tuning.
CMD ["sh", "-c", "gunicorn main:app -k uvicorn.workers.UvicornWorker -w ${WORKERS} -b 0.0.0.0:8000 --access-logfile - --error-logfile -"]
