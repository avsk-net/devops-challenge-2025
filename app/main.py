"""Weather API: returns the container hostname, a UTC timestamp, the release
version and the current temperature in Dhaka (weatherapi.com).

Endpoints
  GET /api/hello   the response described in the challenge brief
  GET /api/health  reports the service and the weather upstream (for people and monitors)
  GET /healthz     liveness and readiness for Kubernetes (no upstream call)
  GET /metrics     Prometheus metrics
"""

import json
import logging
import os
import socket
import threading
import time
from datetime import UTC, datetime

import httpx
from fastapi import FastAPI, Request, Response
from fastapi.responses import JSONResponse
from prometheus_client import (
    CONTENT_TYPE_LATEST,
    CollectorRegistry,
    Counter,
    Gauge,
    Histogram,
    generate_latest,
)
from starlette.routing import Match

VERSION = os.getenv("API_VERSION", "dev")
WEATHER_API_KEY = os.getenv("WEATHER_API_KEY", "")
WEATHER_BASE_URL = os.getenv("WEATHER_BASE_URL", "https://api.weatherapi.com/v1")
WEATHER_TIMEOUT_SECONDS = float(os.getenv("WEATHER_TIMEOUT_SECONDS", "5"))
HEALTH_CACHE_SECONDS = float(os.getenv("HEALTH_CACHE_SECONDS", "30"))
CITY = "Dhaka"

logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"), format="%(message)s")
log = logging.getLogger("weather-api")

app = FastAPI(title="weather-api", version=VERSION, docs_url=None, redoc_url=None)

# Shared HTTP client. Tests replace it with one that uses a mock transport.
upstream_client = httpx.Client(base_url=WEATHER_BASE_URL, timeout=WEATHER_TIMEOUT_SECONDS)

registry = CollectorRegistry(auto_describe=True)
HTTP_REQUESTS = Counter(
    "http_requests_total", "HTTP requests", ["method", "route", "status"], registry=registry
)
HTTP_LATENCY = Histogram(
    "http_request_duration_seconds",
    "HTTP request latency in seconds",
    ["method", "route"],
    registry=registry,
)
WEATHER_UP = Gauge(
    "weather_upstream_up", "1 if the weather API answered the last health check, else 0", registry=registry
)

_health_lock = threading.Lock()
_health_cache: dict = {"at": 0.0, "result": None}


def _log_event(event: str, **fields) -> None:
    """Write one JSON log line. Callers must never pass the API key or raw exception text:
    the upstream URL contains the key, so exception messages can leak it."""
    log.info(json.dumps({"ts": datetime.now(UTC).isoformat(), "event": event, **fields}))


def fetch_temperature() -> str:
    """Return the Dhaka temperature in Celsius as a string, or "N/A" on any failure."""
    if not WEATHER_API_KEY:
        return "N/A"
    try:
        response = upstream_client.get("/current.json", params={"key": WEATHER_API_KEY, "q": CITY})
        response.raise_for_status()
        return str(response.json()["current"]["temp_c"])
    except Exception as exc:  # noqa: BLE001 - any upstream failure becomes "N/A"
        _log_event("weather_fetch_failed", error_type=type(exc).__name__)
        return "N/A"


def check_upstream() -> dict:
    """Check that the weather API is reachable and the key is accepted. Cached briefly."""
    now = time.monotonic()
    with _health_lock:
        if _health_cache["result"] is not None and now - _health_cache["at"] < HEALTH_CACHE_SECONDS:
            return _health_cache["result"]

    if not WEATHER_API_KEY:
        result = {"ok": False, "reason": "missing_api_key"}
    else:
        try:
            response = upstream_client.get("/current.json", params={"key": WEATHER_API_KEY, "q": CITY})
            if response.status_code == 200:
                result = {"ok": True, "reason": "ok"}
            else:
                result = {"ok": False, "reason": f"http_{response.status_code}"}
        except Exception as exc:  # noqa: BLE001
            result = {"ok": False, "reason": f"unreachable:{type(exc).__name__}"}

    WEATHER_UP.set(1 if result["ok"] else 0)
    with _health_lock:
        _health_cache.update(at=now, result=result)
    return result


def route_template(request: Request) -> str:
    """Return the route template (e.g. /api/hello) for a request, or "unmatched".

    Using the template instead of the raw path keeps the metric label set bounded.
    """
    for route in app.routes:
        match, _ = route.matches(request.scope)
        if match == Match.FULL:
            return route.path
    return "unmatched"


@app.middleware("http")
async def metrics_middleware(request: Request, call_next):
    start = time.perf_counter()
    response = await call_next(request)
    route = route_template(request)
    HTTP_LATENCY.labels(request.method, route).observe(time.perf_counter() - start)
    HTTP_REQUESTS.labels(request.method, route, str(response.status_code)).inc()
    return response


@app.get("/api/hello")
def hello() -> dict:
    now = datetime.now(UTC).strftime("%y%m%d%H%M")
    return {
        "hostname": socket.gethostname(),
        "datetime": now,
        "version": VERSION,
        "weather": {"dhaka": {"temperature": fetch_temperature(), "temp_unit": "c"}},
    }


@app.get("/api/health")
def health() -> JSONResponse:
    upstream = check_upstream()
    body = {
        "status": "healthy" if upstream["ok"] else "unhealthy",
        "version": VERSION,
        "checks": {"weather_api": upstream["reason"]},
    }
    return JSONResponse(body, status_code=200 if upstream["ok"] else 503)


@app.get("/healthz")
def healthz() -> dict:
    return {"status": "ok"}


@app.get("/metrics")
def metrics() -> Response:
    return Response(generate_latest(registry), media_type=CONTENT_TYPE_LATEST)
