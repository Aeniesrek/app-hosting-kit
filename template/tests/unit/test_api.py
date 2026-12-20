"""ユニットテスト（クラウド不要）。データストアはアダプターのインメモリ実装を使う。"""

from fastapi.testclient import TestClient
from hosting_kit.storage import MemoryStore

from app.main import app, store_dep


def client() -> TestClient:
    store = MemoryStore()
    app.dependency_overrides[store_dep] = lambda: store
    return TestClient(app)


def test_health_does_not_need_storage():
    app.dependency_overrides.clear()
    res = TestClient(app).get("/health")
    assert res.status_code == 200 and res.json()["status"] == "ok"


def test_index_page():
    res = client().get("/")
    assert res.status_code == 200 and "ひとこと掲示板" in res.text


def test_add_and_list_newest_first():
    c = client()
    first = c.post("/api/notes", json={"text": "はじめまして"}).json()
    second = c.post("/api/notes", json={"text": "  こんにちは  "}).json()
    assert second["text"] == "こんにちは"
    ids = [n["id"] for n in c.get("/api/notes").json()]
    assert set(ids) == {first["id"], second["id"]}


def test_rejects_empty_and_too_long():
    c = client()
    assert c.post("/api/notes", json={"text": "   "}).status_code == 422
    assert c.post("/api/notes", json={"text": "あ" * 141}).status_code == 422
