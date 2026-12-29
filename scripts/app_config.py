"""アプリ設定ファイル（app.yaml）の検証と変換（約束事 3章・9章）。

使い方:
  python scripts/app_config.py validate    <app.yaml> [--repo owner/name]
  python scripts/app_config.py github-env  <app.yaml> --repo owner/name [--state-bucket B] [--output $GITHUB_ENV]
  python scripts/app_config.py base-tfvars <app.yaml> --repo owner/name [--alert-email E]

  validate    … app.yaml のスキーマを検証する（必須項目の欠落・未定義の項目・不正な値をエラーにする）
  github-env  … GitHub Actions 用の KEY=VALUE を出力する（--output $GITHUB_ENV で追記）。
                あわせて安全チェック（tfstate バケットの取り違え・kit バージョンの不一致）を行う
  base-tfvars … cloud/<cloud>/app-base（runtime: static なら app-static）用の tfvars（JSON）を出力する（手元での apply に使う）

検証に失敗した場合は理由を標準エラーに出力し、終了コード 1 を返す。GitHub Actions 上では ::error:: 注釈も出力する。
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path

import yaml

KIT_ROOT = Path(__file__).resolve().parent.parent
RESERVED_FILE = KIT_ROOT / "reserved-names.txt"

NAME_RE = re.compile(r"^[a-z][a-z0-9-]{1,19}$")
REF_RE = re.compile(r"^[A-Za-z0-9._/-]+$")
ENV_KEY_RE = re.compile(r"^[A-Z][A-Z0-9_]*$")
SUPPORTED_CLOUDS = {"aws"}  # このバージョンで Terraform 定義があるクラウド
KNOWN_CLOUDS = {"aws", "azure", "gcp"}
FARGATE_CPU = {256, 512, 1024, 2048, 4096}
# app-hosting-kit が設定する環境変数（app.yaml の env: では指定不可）
RESERVED_ENV_PREFIXES = ("APP_", "AWS_", "AZURE_", "GOOGLE_")
RESERVED_ENV_KEYS = {"PORT"}

HEADER_RE = re.compile(r"^[A-Za-z][A-Za-z0-9-]*$")
RUNTIMES = ("container", "static")  # container＝ALB + ECS（既定）／static＝S3 + CloudFront
CONTAINER_ONLY_KEYS = ("size", "storage", "env")  # サーバーを持たない runtime: static では指定不可
# 静的配信で kit 側が設定するヘッダー（static.headers では指定不可）
RESERVED_HEADERS = {"cache-control", "content-type", "strict-transport-security", "x-content-type-options"}

TOP_KEYS = {"kit_version", "name", "cloud", "runtime", "size", "storage", "schedule", "env", "static"}
SIZE_KEYS = {"cpu", "memory", "count"}
STORAGE_KEYS = {"enabled", "ttl_days"}
SCHEDULE_KEYS = {"nightly_stop"}
STATIC_KEYS = {"dir", "headers"}

DEFAULTS = {
    "size": {"cpu": 256, "memory": 512, "count": 1},
    "storage": {"enabled": True, "ttl_days": 30},
    "schedule": {"nightly_stop": "auto"},
    "env": {},
    "static": {"dir": None, "headers": {}},
}


class AppConfigError(Exception):
    pass


def fail(msg: str) -> None:
    raise AppConfigError(msg)


def _section(raw: dict, key: str, allowed: set[str]) -> dict:
    value = raw.get(key, {})
    if value is None:
        value = {}
    if not isinstance(value, dict):
        fail(f"{key}: はマッピング（キー: 値）で記述してください")
    unknown = set(value) - allowed
    if unknown:
        fail(f"{key}: に未定義の項目があります: {', '.join(sorted(unknown))}（使用可能: {', '.join(sorted(allowed))}）")
    return {**DEFAULTS[key], **value}


def _int(value, where: str, minimum: int = 0) -> int:
    # bool は int のサブクラスなので先に除外する（true を 1 と解釈しない）
    if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
        fail(f"{where} は {minimum} 以上の整数を指定してください（現在値: {value!r}）")
    return value


def _static(raw: dict, app_root: Path) -> dict:
    """static:（runtime: static の設定）を検証する。"""
    static = _section(raw, "static", STATIC_KEYS)
    directory = static["dir"]
    if not isinstance(directory, str) or not directory:
        fail("static.dir（配信するフォルダー。例 site）は runtime: static では必須です")
    target = (app_root / directory).resolve()
    if target == app_root.resolve() or app_root.resolve() not in target.parents:
        fail(f"static.dir: {directory} はリポジトリ内のサブフォルダーを指定してください")
    if not (target / "index.html").is_file():
        fail(f"static.dir: {directory} に index.html がありません")

    headers = static["headers"] or {}
    if not isinstance(headers, dict):
        fail("static.headers はマッピング（ヘッダー名: 値）で記述してください")
    for k, v in headers.items():
        if not HEADER_RE.match(str(k)):
            fail(f"static.headers の名前 {k!r} はヘッダー名として不正です")
        if str(k).lower() in RESERVED_HEADERS:
            fail(f"static.headers の {k} は app-hosting-kit が設定するため指定できません")
        if not isinstance(v, str) or not v or "\n" in v:
            fail(f"static.headers の {k} には1行の文字列を指定してください")
    return {"dir": directory, "headers": {str(k): v for k, v in headers.items()}}


def load(path: str | Path) -> dict:
    """app.yaml を読み込み、既定値を補完して検証済みの設定を返す。"""
    p = Path(path)
    if not p.is_file():
        fail(f"{p} が見つかりません")
    try:
        raw = yaml.safe_load(p.read_text(encoding="utf-8"))
    except yaml.YAMLError as e:
        fail(f"{p} を YAML として解析できません: {e}")
    if not isinstance(raw, dict):
        fail("app.yaml はマッピング（キー: 値）で記述してください")

    unknown = set(raw) - TOP_KEYS
    if unknown:
        fail(f"未定義の項目があります: {', '.join(sorted(unknown))}（使用可能: {', '.join(sorted(TOP_KEYS))}）")
    for key in ("kit_version", "name", "cloud"):
        if raw.get(key) in (None, ""):
            fail(f"{key}: は必須です")

    kit_version = str(raw["kit_version"])
    if not REF_RE.match(kit_version):
        fail(f"kit_version: {kit_version!r} はバージョン指定（例 v1）として不正です")

    name = str(raw["name"])
    if not NAME_RE.match(name):
        fail(f"name: {name!r} は英小文字で始まる2〜20文字（英小文字・数字・ハイフン）で指定してください")

    cloud = raw["cloud"]
    if isinstance(cloud, list):
        fail("cloud: は1つだけ指定してください（1アプリ＝1クラウド。複数クラウドへの同時デプロイは非対応）")
    cloud = str(cloud)
    if cloud not in KNOWN_CLOUDS:
        fail(f"cloud: {cloud!r} は aws / azure / gcp のいずれかを指定してください")
    if cloud not in SUPPORTED_CLOUDS:
        usable = ", ".join(sorted(SUPPORTED_CLOUDS))
        fail(f"cloud: {cloud} は app-hosting-kit {kit_version} では未対応です（対応: {usable}）")

    runtime = raw.get("runtime", "container")
    if runtime not in RUNTIMES:
        fail(f"runtime: {runtime!r} は {' / '.join(RUNTIMES)} のいずれかを指定してください")
    if runtime == "static":
        for key in CONTAINER_ONLY_KEYS:
            if key in raw:
                fail(f"{key}: は runtime: static では使用できません（サーバーがないため）")
    elif "static" in raw:
        fail("static: は runtime: static のときだけ指定できます")

    size = _section(raw, "size", SIZE_KEYS)
    cpu = _int(size["cpu"], "size.cpu", 1)
    memory = _int(size["memory"], "size.memory", 1)
    count = _int(size["count"], "size.count", 1)
    if cloud == "aws" and cpu not in FARGATE_CPU:
        fail(f"size.cpu: {cpu} は AWS Fargate では {sorted(FARGATE_CPU)} のいずれかを指定してください")

    storage = _section(raw, "storage", STORAGE_KEYS)
    if not isinstance(storage["enabled"], bool):
        fail("storage.enabled は true または false を指定してください")
    ttl_days = _int(storage["ttl_days"], "storage.ttl_days", 0)

    schedule = _section(raw, "schedule", SCHEDULE_KEYS)
    nightly_stop = schedule["nightly_stop"]
    if isinstance(nightly_stop, bool):  # YAML 1.1 では引用符なしの on / off が真偽値になる
        nightly_stop = "on" if nightly_stop else "off"
    if nightly_stop not in ("auto", "on", "off"):
        fail("schedule.nightly_stop は auto / on / off のいずれかを指定してください")

    env = raw.get("env") or {}
    if not isinstance(env, dict):
        fail("env: はマッピング（名前: 値）で記述してください")
    clean_env: dict[str, str] = {}
    for k, v in env.items():
        k = str(k)
        if not ENV_KEY_RE.match(k):
            fail(f"env: の名前 {k!r} は英大文字・数字・_ で記述してください")
        if k in RESERVED_ENV_KEYS or k.startswith(RESERVED_ENV_PREFIXES):
            fail(f"env: の {k} は app-hosting-kit が設定する変数のため指定できません")
        if isinstance(v, dict | list) or v is None:
            fail(f"env: の {k} には文字列または数値を指定してください")
        clean_env[k] = str(v).lower() if isinstance(v, bool) else str(v)

    return {
        "kit_version": kit_version,
        "name": name,
        "cloud": cloud,
        "runtime": runtime,
        "static": _static(raw, p.resolve().parent) if runtime == "static" else None,
        "size": {"cpu": cpu, "memory": memory, "count": count},
        "storage": {"enabled": storage["enabled"], "ttl_days": ttl_days},
        "schedule": {"nightly_stop": nightly_stop},
        "env": clean_env,
    }


def read_reserved(path: Path = RESERVED_FILE) -> dict[str, str]:
    """reserved-names.txt を読み、アプリ名 → リポジトリ の対応を返す。"""
    reserved: dict[str, str] = {}
    for line in path.read_text(encoding="utf-8").splitlines():
        line = line.split("#", 1)[0].strip()
        if not line:
            continue
        parts = line.split()
        if len(parts) != 2:
            fail(f"{path.name} の行の形式が不正です: {line!r}（<name> <owner/repo>）")
        reserved[parts[0]] = parts[1]
    return reserved


def others_names(cfg: dict, repo: str | None, reserved: dict[str, str]) -> list[str]:
    """他のリポジトリが使用中のアプリ名を返す。自分のアプリ名が他のリポジトリに登録済みならエラーにする。"""
    owner = reserved.get(cfg["name"])
    if owner is not None and repo is not None and owner.lower() != repo.lower():
        fail(f"name: {cfg['name']} は {owner} が使用中です。別の名前を指定してください（reserved-names.txt）")
    return sorted(n for n, r in reserved.items() if repo is None or r.lower() != repo.lower())


def check_state_bucket(cfg: dict, bucket: str) -> None:
    """tfstate バケットがこのアプリのもの（<name>-tfstate-<アカウントID>）か検証する。"""
    if not bucket:
        fail("TF_STATE_BUCKET が未設定です（GitHub Environment aws-prod の Variables に登録してください）")
    if not bucket.startswith(f"{cfg['name']}-tfstate-"):
        expected = f"{cfg['name']}-tfstate-<アカウントID>"
        fail(f"tfstate バケット {bucket} は {cfg['name']} のものではありません（{expected} であるべき）")


def check_site_bucket(cfg: dict, bucket: str) -> None:
    """配信用バケットがこのアプリのもの（<name>-site-<アカウントID>）か検証する。バケット名はログに出さない。"""
    if not bucket:
        fail("SITE_BUCKET が未設定です（GitHub Environment aws-prod の Secrets に登録してください）")
    if not bucket.startswith(f"{cfg['name']}-site-"):
        fail(f"SITE_BUCKET が {cfg['name']} のものではありません（{cfg['name']}-site-<アカウントID> であるべき）")


KIT_USES_RE = re.compile(r"uses:\s*[\w.-]+/app-hosting-kit/\.github/workflows/[\w.-]+@([^\s#]+)")


def check_workflow_refs(cfg: dict, workflows_dir: Path) -> None:
    """アプリのワークフローが参照する app-hosting-kit のバージョンと app.yaml の kit_version が一致するか検証する。"""
    if not workflows_dir.is_dir():
        return
    for wf in sorted(workflows_dir.glob("*.y*ml")):
        for ref in KIT_USES_RE.findall(wf.read_text(encoding="utf-8")):
            if ref != cfg["kit_version"]:
                fail(
                    f"{wf.name} は app-hosting-kit の {ref} を参照していますが、app.yaml の kit_version は "
                    f"{cfg['kit_version']} です。どちらかに揃えてください"
                )


def github_env(cfg: dict, others: list[str]) -> list[str]:
    """GitHub Actions の $GITHUB_ENV に追記する KEY=VALUE の一覧。TF_VAR_* は app-runtime の変数になる。"""
    tf = {
        "TF_VAR_project": cfg["name"],
        "TF_VAR_cpu": cfg["size"]["cpu"],
        "TF_VAR_memory": cfg["size"]["memory"],
        "TF_VAR_desired_count": cfg["size"]["count"],
        "TF_VAR_storage_enabled": str(cfg["storage"]["enabled"]).lower(),
        "TF_VAR_ttl_days": cfg["storage"]["ttl_days"],
        "TF_VAR_app_environment": json.dumps(cfg["env"], ensure_ascii=False, separators=(",", ":")),
        "TF_VAR_reserved_projects": json.dumps(others, separators=(",", ":")),
    }
    plain = {
        "APP_NAME": cfg["name"],
        "APP_CLOUD": cfg["cloud"],
        "KIT_VERSION": cfg["kit_version"],
        "ECR_REPOSITORY": cfg["name"],
    }
    return [f"{k}={v}" for k, v in {**plain, **tf}.items()]


def base_tfvars(cfg: dict, repo: str, others: list[str], alert_email: str | None) -> dict:
    """cloud/aws/app-base（runtime: static なら cloud/aws/app-static）の入力変数。"""
    if cfg["runtime"] == "static":
        # 時間課金のリソースがないため、auto は「停止しない」
        return {
            "project": cfg["name"],
            "github_repo": repo,
            "reserved_projects": others,
            "response_headers": cfg["static"]["headers"],
            "nightly_stop_enabled": cfg["schedule"]["nightly_stop"] == "on",
        }
    out = {
        "project": cfg["name"],
        "github_repo": repo,
        "reserved_projects": others,
        "storage_enabled": cfg["storage"]["enabled"],
        "nightly_destroy_enabled": cfg["schedule"]["nightly_stop"] != "off",
    }
    if alert_email:
        out["alert_email"] = alert_email
    return out


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["validate", "github-env", "base-tfvars"])
    ap.add_argument("app_yaml")
    ap.add_argument("--repo", default=os.getenv("GITHUB_REPOSITORY"), help="owner/name（既定: $GITHUB_REPOSITORY）")
    ap.add_argument("--state-bucket", default=os.getenv("TF_STATE_BUCKET", ""))
    ap.add_argument("--workflows", default=None, help="アプリの .github/workflows（kit バージョンの一致検証に使用）")
    ap.add_argument("--alert-email", default=None)
    ap.add_argument("--output", default=None, help="github-env の出力の追記先（既定: 標準出力）")
    args = ap.parse_args(argv)

    try:
        cfg = load(args.app_yaml)
        reserved = read_reserved()
        wf_dir = Path(args.workflows) if args.workflows else Path(args.app_yaml).resolve().parent / ".github/workflows"
        if args.command == "validate":
            others_names(cfg, args.repo, reserved)
            check_workflow_refs(cfg, wf_dir)
            print(
                f"✅ app.yaml OK: name={cfg['name']} cloud={cfg['cloud']} runtime={cfg['runtime']} kit={cfg['kit_version']}",
                file=sys.stderr,
            )
        elif args.command == "github-env":
            if not args.repo:
                fail("--repo（owner/name）が必要です")
            if cfg["runtime"] == "static":
                fail("github-env は runtime: container 用です（runtime: static は scripts/static_site.py を使う）")
            others = others_names(cfg, args.repo, reserved)
            check_state_bucket(cfg, args.state_bucket)
            check_workflow_refs(cfg, wf_dir)
            lines = "\n".join(github_env(cfg, others)) + "\n"
            if args.output:
                with open(args.output, "a", encoding="utf-8") as f:
                    f.write(lines)
            else:
                print(lines, end="")
            print(
                f"✅ 安全チェック OK: {cfg['name']} / tfstate {args.state_bucket} / kit {cfg['kit_version']}",
                file=sys.stderr,
            )
        else:
            if not args.repo:
                fail("--repo（owner/name）が必要です")
            others = others_names(cfg, args.repo, reserved)
            print(json.dumps(base_tfvars(cfg, args.repo, others, args.alert_email), ensure_ascii=False, indent=2))
    except AppConfigError as e:
        if os.getenv("GITHUB_ACTIONS") == "true":
            print(f"::error::{e}")
        print(f"❌ {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
