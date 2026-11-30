# syntax=docker/dockerfile:1
FROM python:3.12-slim AS base

# Suppress MediaPipe/Google C++ telemetry logs
ENV GLOG_minloglevel=2

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    PIP_NO_CACHE_DIR=1

WORKDIR /app

# Install system dependencies needed by OpenCV and MediaPipe on Debian slim
RUN apt-get update && apt-get install -y --no-install-recommends \
    libgl1 \
    libglib2.0-0 \
    libxcb1 \
    libx11-6 \
    && rm -rf /var/lib/apt/lists/*

# Install dependencies first to leverage Docker layer caching.
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app ./app
COPY face_landmarker.task ./face_landmarker.task

# Run as a non-root user.
RUN useradd --create-home --uid 1001 appuser
RUN chown -R appuser:appuser /app
USER appuser

# Commit SHA this image was built from; surfaced by /api/v1/health as "build"
# so deploy smoke tests can verify exactly what is running.
ARG GIT_SHA=unknown
ENV GIT_SHA=${GIT_SHA}
LABEL org.opencontainers.image.revision=${GIT_SHA} \
      org.opencontainers.image.source="https://github.com/uvie2121/Facebyyou-api"

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD python -c "import urllib.request,sys; sys.exit(0) if urllib.request.urlopen('http://127.0.0.1:8000/api/v1/health').status==200 else sys.exit(1)"

# The container port is only published on the host's loopback (Nginx proxies to
# it), so trusting X-Forwarded-* from any peer is safe here.
CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000", "--workers", "2", \
     "--proxy-headers", "--forwarded-allow-ips", "*"]
