"""E2E テスト（デプロイワークフローの手順4）。BASE_URL のアプリに実際にリクエストする。

  BASE_URL=http://127.0.0.1:8000 pytest tests/e2e
"""

import os
import uuid

import httpx
import pytest

BASE_URL = os.getenv("BASE_URL", "").rstrip("/")
pytestmark = pytest.mark.skipif(not BASE_URL, reason="BASE_URL が無いので実物の確認はしない")


def test_health():
    res = httpx.get(f"{BASE_URL}/health", timeout=10)
    assert res.status_code == 200 and res.json()["status"] == "ok"


def test_write_then_read():
    text = f"e2e-{uuid.uuid4().hex[:6]}"
    assert httpx.post(f"{BASE_URL}/api/notes", json={"text": text}, timeout=10).status_code == 201
    notes = httpx.get(f"{BASE_URL}/api/notes", timeout=10).json()
    assert any(n["text"] == text for n in notes)
