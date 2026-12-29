"""ユニットテスト（クラウド不要）。"""

from pathlib import Path

SITE = Path(__file__).resolve().parents[2] / "site"


def test_index_exists():
    assert "<!DOCTYPE html>" in (SITE / "index.html").read_text(encoding="utf-8")
