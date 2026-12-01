"""DEMO_MODE runs the whole app without Supabase, with sample data."""

import pytest
from fastapi.testclient import TestClient

import config
from main import app
from services import demo


@pytest.fixture
def demo_client(monkeypatch):
    monkeypatch.setattr(config, "DEMO_MODE", True)
    demo.demo_backends.cache_clear()  # fresh in-memory data for each test
    app.dependency_overrides.clear()
    with TestClient(app) as client:
        yield client
    demo.demo_backends.cache_clear()


def test_demo_collection_is_browsable_without_login(demo_client):
    [collection] = demo_client.get("/api/collections").json()
    assert collection["name"] == "Demo letters"

    [document] = demo_client.get(f"/api/collections/{collection['id']}/documents").json()
    [page] = demo_client.get(f"/api/documents/{document['id']}/pages").json()
    assert demo_client.get(f"/api/pages/{page['id']}/image").status_code == 200

    transcription = demo_client.get(f"/api/pages/{page['id']}/transcription").json()
    assert transcription["status"] == "complete"
    assert len(transcription["lines"]) == len(demo.DEMO_LINES)

    countries = demo_client.get(f"/api/collections/{collection['id']}/map/countries").json()
    assert {c["country_code"] for c in countries} == {"CH", "FR"}


def test_demo_account_can_log_in_and_upload(demo_client):
    r = demo_client.post(
        "/api/auth/login", json={"email": demo.DEMO_EMAIL, "password": demo.DEMO_PASSWORD}
    )
    assert r.status_code == 200
    [collection] = demo_client.get("/api/collections").json()

    from tests.conftest import make_image, upload

    r = upload(demo_client, collection["id"], ("new.png", make_image("PNG")))
    assert r.status_code == 201
    documents = demo_client.get(f"/api/collections/{collection['id']}/documents").json()
    assert len(documents) == 2


def test_demo_registration_prints_the_link_instead_of_sending(demo_client):
    r = demo_client.post(
        "/api/auth/register",
        json={
            "first_name": "Ada",
            "last_name": "Lovelace",
            "email": "ada@example.com",
            "password": "correct-horse",
        },
    )
    assert r.status_code == 201
    _, _, mailer = demo.demo_backends()
    assert "#verify-email/" in mailer.outbox[-1]["text"]
