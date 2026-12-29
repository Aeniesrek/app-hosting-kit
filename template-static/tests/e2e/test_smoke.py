"""E2E テスト。BASE_URL のアプリに実際にリクエストする。

  BASE_URL=https://xxxx.cloudfront.net pytest tests/e2e
"""

import os

import httpx
import pytest

BASE_URL = os.getenv("BASE_URL", "").rstrip("/")
pytestmark = pytest.mark.skipif(not BASE_URL, reason="BASE_URL が未設定のため実環境のテストは実行しない")


@pytest.mark.parametrize("path", ["", "health"])
def test_responds(path):
    assert httpx.get(f"{BASE_URL}/{path}", timeout=10).status_code == 200
