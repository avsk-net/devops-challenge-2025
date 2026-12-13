# syntax=docker/dockerfile:1
# Base image pinned by digest. Dependabot updates it.
ARG PYTHON_IMAGE=python:3.12-slim@sha256:5b5fe805d367f8f5a359ded6ab2652b7f9a206453ee6ee789c0045ba6ec15016

# ---- build: install pinned dependencies into a prefix we can copy ----
FROM ${PYTHON_IMAGE} AS build
WORKDIR /src
COPY app/requirements.txt .
RUN pip install --no-cache-dir --prefix=/install -r requirements.txt

# ---- runtime: no compiler, no pip cache, non-root ----
FROM ${PYTHON_IMAGE} AS runtime
ARG API_VERSION=dev
LABEL org.opencontainers.image.title="devops-challenge-2025" \
      org.opencontainers.image.description="Weather REST API (FastAPI)" \
      org.opencontainers.image.source="https://github.com/avsk-net/devops-challenge-2025" \
      org.opencontainers.image.version="${API_VERSION}"

ENV API_VERSION=${API_VERSION} \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PYTHONPATH=/install/lib/python3.12/site-packages \
    PATH=/install/bin:$PATH

# Apply Debian security updates released after the base image was built, then drop the apt cache.
RUN apt-get update \
 && apt-get -y upgrade \
 && apt-get clean \
 && rm -rf /var/lib/apt/lists/*

RUN groupadd --system --gid 10001 app \
 && useradd --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app

WORKDIR /srv
COPY --from=build /install /install
COPY app/main.py ./

USER 10001:10001
EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=3s --start-period=10s --retries=3 \
  CMD ["python", "-c", "import urllib.request,sys; sys.exit(0 if urllib.request.urlopen('http://127.0.0.1:8000/healthz', timeout=2).status == 200 else 1)"]

CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000", "--proxy-headers", "--no-server-header"]
