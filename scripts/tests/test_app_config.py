"""app.yaml の検証・変換と安全チェック（scripts/app_config.py）のテスト。"""

from __future__ import annotations

import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parent.parent))
import app_config  # noqa: E402

TEMPLATE_YAML = Path(__file__).resolve().parents[2] / "template" / "app.yaml"
RESERVED = {"aws-calc": "Aeniesrek/aws-calculator", "breakout": "Aeniesrek/app-breakout"}

MINIMAL = "kit_version: v1\nname: hello\ncloud: aws\n"


def write(tmp_path: Path, text: str) -> Path:
    p = tmp_path / "app.yaml"
    p.write_text(text, encoding="utf-8")
    return p


def test_minimal_form_gets_defaults(tmp_path):
    cfg = app_config.load(write(tmp_path, MINIMAL))
    assert cfg["size"] == {"cpu": 256, "memory": 512, "count": 1}
    assert cfg["storage"] == {"enabled": True, "ttl_days": 30}
    assert cfg["schedule"] == {"nightly_stop": "auto"}
    assert cfg["env"] == {}


def test_template_form_is_valid(tmp_path):
    # テンプレートの app.yaml は、new-app.sh がアプリ名を置換した状態で検証を通ること
    text = TEMPLATE_YAML.read_text(encoding="utf-8").replace("__APP_NAME__", "hello")
    cfg = app_config.load(write(tmp_path, text))
    assert cfg["name"] == "hello" and cfg["cloud"] == "aws"


@pytest.mark.parametrize(
    "text, message",
    [
        ("name: hello\ncloud: aws\n", "kit_version"),
        (MINIMAL.replace("hello", "Hello_App"), "name"),
        (MINIMAL.replace("cloud: aws", "cloud: [aws, azure]"), "1つだけ"),
        (MINIMAL.replace("cloud: aws", "cloud: oracle"), "aws / azure / gcp"),
        (MINIMAL.replace("cloud: aws", "cloud: azure"), "未対応"),
        (MINIMAL + "clouds: [aws]\n", "未定義の項目"),
        (MINIMAL + "size:\n  cpu: 300\n", "size.cpu"),
        (MINIMAL + "size:\n  count: 0\n", "size.count"),
        (MINIMAL + "size:\n  disk: 10\n", "未定義の項目"),
        (MINIMAL + "storage:\n  enabled: yes-please\n", "storage.enabled"),
        (MINIMAL + "storage:\n  ttl_days: -1\n", "storage.ttl_days"),
        (MINIMAL + "schedule:\n  nightly_stop: never\n", "nightly_stop"),
        (MINIMAL + "runtime: lambda\n", "runtime"),
        (MINIMAL + "static:\n  dir: site\n", "runtime: static のときだけ"),
        (MINIMAL + "env:\n  APP_TABLE_NAME: x\n", "app-hosting-kit が設定する変数"),
        (MINIMAL + "env:\n  PORT: 9000\n", "app-hosting-kit が設定する変数"),
        (MINIMAL + "env:\n  lower: x\n", "英大文字"),
        ("- not a mapping\n", "マッピング"),
    ],
)
def test_rejects_bad_forms(tmp_path, text, message):
    with pytest.raises(app_config.AppConfigError, match=message):
        app_config.load(write(tmp_path, text))


def test_name_owned_by_another_repo_is_rejected(tmp_path):
    cfg = app_config.load(write(tmp_path, MINIMAL.replace("hello", "breakout")))
    with pytest.raises(app_config.AppConfigError, match="Aeniesrek/app-breakout"):
        app_config.others_names(cfg, "someone/app-copy", RESERVED)
    # 自分のリポジトリなら通過し、自分のアプリ名は「他のリポジトリが使用中の名前」に含まれない
    assert app_config.others_names(cfg, "Aeniesrek/app-breakout", RESERVED) == ["aws-calc"]


def test_state_bucket_must_match_name(tmp_path):
    cfg = app_config.load(write(tmp_path, MINIMAL))
    app_config.check_state_bucket(cfg, "hello-tfstate-123456789012")
    with pytest.raises(app_config.AppConfigError, match="hello のものではありません"):
        app_config.check_state_bucket(cfg, "breakout-tfstate-123456789012")
    with pytest.raises(app_config.AppConfigError, match="未設定"):
        app_config.check_state_bucket(cfg, "")


def test_workflow_kit_ref_must_match(tmp_path):
    cfg = app_config.load(write(tmp_path, MINIMAL))
    wf = tmp_path / "wf"
    wf.mkdir()
    (wf / "deploy.yml").write_text(
        "jobs:\n  d:\n    uses: Aeniesrek/app-hosting-kit/.github/workflows/deploy-aws.yml@v1\n", encoding="utf-8"
    )
    app_config.check_workflow_refs(cfg, wf)
    (wf / "ci.yml").write_text(
        "jobs:\n  c:\n    uses: Aeniesrek/app-hosting-kit/.github/workflows/app-ci.yml@v2  # 新しいバージョン\n",
        encoding="utf-8",
    )
    with pytest.raises(app_config.AppConfigError, match="ci.yml は app-hosting-kit の v2"):
        app_config.check_workflow_refs(cfg, wf)


def test_github_env_lines(tmp_path):
    cfg = app_config.load(write(tmp_path, MINIMAL + "storage:\n  enabled: false\nenv:\n  LOG_LEVEL: INFO\n  DEBUG: true\n"))
    lines = dict(line.split("=", 1) for line in app_config.github_env(cfg, ["aws-calc"]))
    assert lines["TF_VAR_project"] == "hello"
    assert lines["TF_VAR_storage_enabled"] == "false"
    assert json.loads(lines["TF_VAR_app_environment"]) == {"LOG_LEVEL": "INFO", "DEBUG": "true"}
    assert json.loads(lines["TF_VAR_reserved_projects"]) == ["aws-calc"]
    assert lines["KIT_VERSION"] == "v1" and lines["ECR_REPOSITORY"] == "hello"


def test_base_tfvars(tmp_path):
    cfg = app_config.load(write(tmp_path, MINIMAL + "schedule:\n  nightly_stop: 'off'\n"))
    out = app_config.base_tfvars(cfg, "me/app-hello", ["aws-calc"], "a@example.com")
    assert out == {
        "project": "hello",
        "github_repo": "me/app-hello",
        "reserved_projects": ["aws-calc"],
        "storage_enabled": True,
        "nightly_destroy_enabled": False,
        "alert_email": "a@example.com",
    }


def test_reserved_file_is_readable():
    reserved = app_config.read_reserved()
    assert reserved["breakout"] == "Aeniesrek/app-breakout"


def test_cli_exit_codes(tmp_path, capsys):
    ok = write(tmp_path, MINIMAL)
    assert app_config.main(["validate", str(ok)]) == 0
    bad = tmp_path / "bad.yaml"
    bad.write_text("name: x\n", encoding="utf-8")
    assert app_config.main(["validate", str(bad)]) == 1
    assert "❌" in capsys.readouterr().err


# ---- runtime: static ----
STATIC = MINIMAL + "runtime: static\nstatic:\n  dir: site\n"


def write_static(tmp_path: Path, text: str) -> Path:
    (tmp_path / "site").mkdir()
    (tmp_path / "site" / "index.html").write_text("<!DOCTYPE html>", encoding="utf-8")
    return write(tmp_path, text)


@pytest.mark.parametrize("value, expected", [("off", "off"), ("on", "on"), ("'off'", "off"), ("auto", "auto")])
def test_nightly_stop_accepts_unquoted_on_off(tmp_path, value, expected):
    # YAML 1.1 では引用符なしの on / off が真偽値になる
    cfg = app_config.load(write(tmp_path, MINIMAL + f"schedule:\n  nightly_stop: {value}\n"))
    assert cfg["schedule"]["nightly_stop"] == expected
    assert app_config.base_tfvars(cfg, "me/app-hello", [], None)["nightly_destroy_enabled"] is (expected != "off")


def test_static_base_tfvars(tmp_path):
    text = STATIC + "  headers:\n    X-Robots-Tag: noindex\nschedule:\n  nightly_stop: on\n"
    cfg = app_config.load(write_static(tmp_path, text))
    assert app_config.base_tfvars(cfg, "me/app-hello", ["aws-calc"], "a@example.com") == {
        "project": "hello",
        "github_repo": "me/app-hello",
        "reserved_projects": ["aws-calc"],
        "response_headers": {"X-Robots-Tag": "noindex"},
        "nightly_stop_enabled": True,
    }


def test_static_does_not_stop_by_default(tmp_path):
    cfg = app_config.load(write_static(tmp_path, STATIC))
    assert app_config.base_tfvars(cfg, "me/app-hello", [], None)["nightly_stop_enabled"] is False


@pytest.mark.parametrize(
    "text, message",
    [
        (MINIMAL + "runtime: static\n", "static.dir"),
        (STATIC.replace("dir: site", "dir: missing"), "index.html がありません"),
        (STATIC.replace("dir: site", "dir: ../site"), "サブフォルダー"),
        (STATIC.replace("dir: site", "dir: ."), "サブフォルダー"),
        (STATIC + "size:\n  cpu: 256\n", "size: は runtime: static では使用できません"),
        (STATIC + "storage:\n  enabled: true\n", "storage: は runtime: static では使用できません"),
        (STATIC + "  headers:\n    Cache-Control: no-store\n", "app-hosting-kit が設定する"),
        (STATIC + "  headers:\n    'Bad Name': x\n", "ヘッダー名として不正"),
        (STATIC + "  headers:\n    X-Flag: 1\n", "文字列"),
    ],
)
def test_rejects_bad_static_forms(tmp_path, text, message):
    with pytest.raises(app_config.AppConfigError, match=message):
        app_config.load(write_static(tmp_path, text))


def test_site_bucket_must_match_name(tmp_path):
    cfg = app_config.load(write_static(tmp_path, STATIC))
    app_config.check_site_bucket(cfg, "hello-site-123456789012")
    for bucket in ("", "breakout-site-123456789012", "hello-tfstate-123456789012"):
        with pytest.raises(app_config.AppConfigError) as e:
            app_config.check_site_bucket(cfg, bucket)
        assert "123456789012" not in str(e.value)  # アカウント ID をログに出さない
