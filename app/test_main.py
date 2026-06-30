"""
Basic tests for the API — run by CI pipeline (step: 'Run basic tests').
"""
from fastapi.testclient import TestClient
from main import app

client = TestClient(app)


def test_status_endpoint():
    res = client.get("/status")
    assert res.status_code == 200
    body = res.json()
    assert body["status"] == "ok"
    assert "instance" in body


def test_health_endpoint():
    res = client.get("/health")
    assert res.status_code == 200
    assert res.json()["status"] == "healthy"


def test_post_data_endpoint():
    payload = {"name": "cpu_usage", "value": 42.5}
    res = client.post("/data", json=payload)
    assert res.status_code == 201
    body = res.json()
    assert body["record"]["name"] == "cpu_usage"
    assert body["record"]["value"] == 42.5


def test_post_data_validation_error():
    # missing required field "name"
    res = client.post("/data", json={"value": 1})
    assert res.status_code == 422


def test_metrics_endpoint_exposed():
    res = client.get("/metrics")
    assert res.status_code == 200
    assert b"http_requests_total" in res.content
