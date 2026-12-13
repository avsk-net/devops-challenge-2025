import re

import httpx
import pytest
from fastapi.testclient import TestClient
from support import FAKE_KEY

import main

client = TestClient(main.app)

DATETIME_RE = re.compile(r"^\d{10}$")  # YYMMDDHHmm


def current_ok(temp="14.0"):
    return lambda request: httpx.Response(200, json={"current": {"temp_c": float(temp)}})


def test_hello_matches_brief_shape(upstream, monkeypatch):
    monkeypatch.setattr(main, "VERSION", "1.2.3")
    upstream(current_ok("14.0"))

    body = client.get("/api/hello").json()

    assert set(body) == {"hostname", "datetime", "version", "weather"}
    assert body["version"] == "1.2.3"
    assert DATETIME_RE.match(body["datetime"])
    assert body["weather"] == {"dhaka": {"temperature": "14.0", "temp_unit": "c"}}


def test_hello_sends_city_and_key_to_upstream(upstream):
    seen = {}

    def handler(request):
        seen["params"] = dict(request.url.params)
        return httpx.Response(200, json={"current": {"temp_c": 20}})

    upstream(handler)
    client.get("/api/hello")

    assert seen["params"] == {"key": FAKE_KEY, "q": "Dhaka"}


def test_hello_returns_na_when_upstream_fails(upstream):
    upstream(lambda request: httpx.Response(500))

    body = client.get("/api/hello").json()

    assert body["weather"]["dhaka"]["temperature"] == "N/A"


def test_hello_returns_na_without_key(upstream, monkeypatch):
    monkeypatch.setattr(main, "WEATHER_API_KEY", "")
    upstream(lambda request: pytest.fail("upstream must not be called without a key"))

    body = client.get("/api/hello").json()

    assert body["weather"]["dhaka"]["temperature"] == "N/A"


def test_health_healthy_when_upstream_accepts_key(upstream):
    upstream(current_ok())

    response = client.get("/api/health")

    assert response.status_code == 200
    assert response.json()["status"] == "healthy"
    assert main.WEATHER_UP._value.get() == 1


def test_health_unhealthy_on_upstream_error_status(upstream):
    upstream(lambda request: httpx.Response(401))

    response = client.get("/api/health")

    assert response.status_code == 503
    assert response.json()["checks"]["weather_api"] == "http_401"


def test_health_unhealthy_without_key(monkeypatch, upstream):
    monkeypatch.setattr(main, "WEATHER_API_KEY", "")
    upstream(lambda request: pytest.fail("upstream must not be called without a key"))

    response = client.get("/api/health")

    assert response.status_code == 503
    assert response.json()["checks"]["weather_api"] == "missing_api_key"


def test_health_never_leaks_the_key_in_error_text(upstream):
    def handler(request):
        # Simulate a transport error whose message contains the full URL, as httpx does.
        raise httpx.ConnectError(f"connection refused for {request.url}")

    upstream(handler)
    response = client.get("/api/health")

    assert response.status_code == 503
    assert response.json()["checks"]["weather_api"] == "unreachable:ConnectError"
    assert FAKE_KEY not in response.text


def test_health_result_is_cached(upstream):
    calls = {"n": 0}

    def handler(request):
        calls["n"] += 1
        return httpx.Response(200, json={})

    upstream(handler)
    client.get("/api/health")
    client.get("/api/health")

    assert calls["n"] == 1


def test_healthz_does_not_call_upstream(upstream):
    upstream(lambda request: pytest.fail("healthz must not call the weather API"))

    assert client.get("/healthz").json() == {"status": "ok"}


def test_metrics_use_route_templates_not_raw_paths(upstream):
    upstream(current_ok())
    client.get("/api/hello")
    client.get("/no/such/path/abc123")

    text = client.get("/metrics").text

    assert 'route="/api/hello"' in text
    assert 'route="unmatched"' in text
    assert "abc123" not in text


def test_logs_are_json_and_never_contain_the_key(upstream, caplog):
    import json as _json

    def handler(request):
        raise httpx.ConnectError(f"connection refused for {request.url}")

    upstream(handler)
    with caplog.at_level("INFO"):
        client.get("/api/hello")

    events = [_json.loads(r.getMessage()) for r in caplog.records if r.name == "weather-api"]
    assert events, "expected a structured log line"
    assert events[0]["event"] == "weather_fetch_failed"
    assert events[0]["error_type"] == "ConnectError"
    assert all(FAKE_KEY not in r.getMessage() for r in caplog.records)
