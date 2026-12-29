"""静的アプリの配置（scripts/static_site.py）のテスト。AWS CLI は偽物に差し替え、AWS には接続しない。"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import static_site  # noqa: E402
from app_config import AppConfigError  # noqa: E402

YAML = "kit_version: v1.1\nname: hello\ncloud: aws\nruntime: static\nstatic:\n  dir: site\n  headers:\n    X-Test: ok\n"


@pytest.fixture
def app(tmp_path, monkeypatch):
    site = tmp_path / "site"
    (site / "lib").mkdir(parents=True)
    for name in ("index.html", "app.js", "lib/engine.wasm"):
        (site / name).write_text("x", encoding="utf-8")
    (tmp_path / "app.yaml").write_text(YAML, encoding="utf-8")
    monkeypatch.setenv("SITE_BUCKET", "hello-site-123456789012")
    monkeypatch.setenv("DISTRIBUTION_ID", "E123")
    monkeypatch.setenv("APP_URL", "https://example.test")
    monkeypatch.delenv("GITHUB_ACTIONS", raising=False)
    return tmp_path


@pytest.fixture
def calls(monkeypatch):
    log: list[tuple[str, ...]] = []

    def fake(*args, stdin=None, check=True):
        log.append(args)
        return subprocess.CompletedProcess(args, 0, stdout='{"version": "abc"}', stderr="")

    monkeypatch.setattr(static_site, "aws", fake)
    return log


class Response:
    def __init__(self, headers):
        self.headers = headers

    def __enter__(self):
        return self

    def __exit__(self, *_):
        return False


def run(app: Path, *args: str) -> int:
    return static_site.main([args[0], str(app / "app.yaml"), "--repo", "me/app-hello", *args[1:]])


def test_deploy_uploads_html_last_and_checks_headers(app, calls, monkeypatch):
    monkeypatch.setattr(static_site.urllib.request, "urlopen", lambda *a, **k: Response({"X-Test": "ok"}))
    assert run(app, "deploy", "--version", "abc") == 0
    includes = [c[c.index("--include") + 1] for c in calls if "--include" in c]
    assert sorted(includes) == ["*.html", "*.js", "*.wasm"] and includes[-1] == "*.html"
    assert any(c[:2] == ("s3", "sync") and "--delete" in c for c in calls)
    assert calls[-1][:3] == ("cloudfront", "wait", "invalidation-completed")


def test_deploy_fails_when_headers_are_not_applied(app, calls, monkeypatch, capsys):
    monkeypatch.setattr(static_site.urllib.request, "urlopen", lambda *a, **k: Response({}))
    assert run(app, "deploy", "--version", "abc") == 1
    assert "app-static を apply" in capsys.readouterr().err


def test_version_and_stop(app, calls, capsys):
    assert run(app, "version") == 0
    assert capsys.readouterr().out.strip() == "abc"
    assert run(app, "stop") == 0
    assert ("s3", "rm", "s3://hello-site-123456789012", "--recursive", "--only-show-errors") in calls


def test_refuses_another_apps_bucket(app, calls, monkeypatch):
    monkeypatch.setenv("SITE_BUCKET", "breakout-site-123456789012")
    assert run(app, "stop") == 1
    assert calls == []


@pytest.mark.parametrize("name, message", [(".env", "「.」で始まる"), ("health", "使用できません"), ("data.bin", "未定義")])
def test_rejects_unexpected_files(app, name, message):
    (app / "site" / name).write_text("x", encoding="utf-8")
    with pytest.raises(AppConfigError, match=message):
        static_site.plan_files(app / "site")


def test_static_template_is_deployable():
    root = Path(__file__).resolve().parents[2] / "template-static" / "site"
    assert static_site.plan_files(root) == {".html": ["index.html"]}
