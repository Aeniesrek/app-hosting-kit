"""静的アプリ（app.yaml の runtime: static）の配置と停止。app-deploy.yml / app-destroy.yml から呼び出す。

使い方（AWS の認証情報は環境変数か AWS_PROFILE、対象は環境変数で渡す）:
  SITE_BUCKET=… DISTRIBUTION_ID=… APP_URL=… \\
    python scripts/static_site.py deploy <app.yaml> --version <コミットSHA> --repo owner/name
  python scripts/static_site.py version <app.yaml>   … 配置済みのバージョンを標準出力に出す（未配置なら空）
  python scripts/static_site.py stop    <app.yaml>   … 全ファイルを削除して公開を停止する（URL は変わらない）

  deploy の手順：ファイルを配置 → 不要になったファイルを削除 → キャッシュを無効化 → 公開 URL のヘッダーを検証
  コンテナ型の GET /health の代わりに、バージョンを書いた health というファイルを配置する（約束事 A2）。
"""

from __future__ import annotations

import argparse
import json
import os
import subprocess
import sys
import urllib.request
from pathlib import Path

from app_config import AppConfigError, check_site_bucket, check_workflow_refs, fail, load, others_names, read_reserved

# Content-Type は実行環境の設定に左右されないよう明示する。ここにない拡張子はエラーにする（誤った型での配信を防ぐ）。
CONTENT_TYPES = {
    ".html": "text/html; charset=utf-8",
    ".css": "text/css; charset=utf-8",
    ".js": "text/javascript; charset=utf-8",
    ".mjs": "text/javascript; charset=utf-8",
    ".json": "application/json",
    ".webmanifest": "application/manifest+json",
    ".wasm": "application/wasm",
    ".txt": "text/plain; charset=utf-8",
    ".md": "text/plain; charset=utf-8",
    ".xml": "application/xml",
    ".svg": "image/svg+xml",
    ".png": "image/png",
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".gif": "image/gif",
    ".webp": "image/webp",
    ".ico": "image/x-icon",
    ".woff2": "font/woff2",
    ".mp3": "audio/mpeg",
    ".ogg": "audio/ogg",
    ".wav": "audio/wav",
    ".pck": "application/octet-stream",
}
HEALTH_KEY = "health"


def plan_files(root: Path) -> dict[str, list[str]]:
    """配信するファイルを拡張子ごとに分ける。"""
    groups: dict[str, list[str]] = {}
    for p in sorted(root.rglob("*")):
        if not p.is_file():
            continue
        rel = p.relative_to(root).as_posix()
        if any(part.startswith(".") for part in rel.split("/")):
            fail(f"{rel}: 「.」で始まるファイルは配信できません")
        if rel == HEALTH_KEY:
            fail(f"{HEALTH_KEY} は app-hosting-kit が配置するファイル名のため使用できません")
        if p.suffix not in CONTENT_TYPES:
            fail(f"{rel}: 拡張子 {p.suffix!r} の Content-Type が未定義です（scripts/static_site.py の CONTENT_TYPES）")
        groups.setdefault(p.suffix, []).append(rel)
    return groups


def aws(*args: str, stdin: str | None = None, check: bool = True) -> subprocess.CompletedProcess:
    """AWS CLI を実行する。失敗時は標準エラーの内容を付けて停止する。"""
    res = subprocess.run(["aws", *args], input=stdin, capture_output=True, text=True, encoding="utf-8")
    if check and res.returncode != 0:
        fail(f"aws {args[0]} {args[1]} が失敗しました: {res.stderr.strip()}")
    return res


def env(name: str) -> str:
    value = os.getenv(name, "")
    if not value:
        fail(f"{name} が未設定です（GitHub Environment aws-prod に登録してください。docs/setup-aws.md）")
    return value


def current_version(bucket: str) -> str:
    res = aws("s3", "cp", f"s3://{bucket}/{HEALTH_KEY}", "-", check=False)
    if res.returncode != 0:
        if "404" in res.stderr or "NoSuchKey" in res.stderr:
            return ""
        fail(f"配置済みのバージョンを取得できません: {res.stderr.strip()}")
    return json.loads(res.stdout).get("version", "")


def invalidate(distribution: str) -> None:
    """CloudFront のキャッシュを無効化し、完了まで待つ。"""
    out = aws(
        "cloudfront", "create-invalidation", "--distribution-id", distribution,
        "--paths", "/*", "--query", "Invalidation.Id", "--output", "text",
    )  # fmt: skip
    aws("cloudfront", "wait", "invalidation-completed", "--distribution-id", distribution, "--id", out.stdout.strip())


def missing_headers(expected: dict[str, str], actual) -> list[str]:
    return [f"{k}: {v}（実際: {actual.get(k)}）" for k, v in expected.items() if actual.get(k) != v]


def deploy(cfg: dict, app_root: Path, version: str) -> None:
    bucket, distribution, url = env("SITE_BUCKET"), env("DISTRIBUTION_ID"), env("APP_URL").rstrip("/")
    root = app_root / cfg["static"]["dir"]
    groups = plan_files(root)
    # no-cache：更新後に古いファイルが混ざらないよう、ブラウザに毎回更新の有無を確認させる
    common = ("--only-show-errors", "--cache-control", "no-cache")
    for suffix in sorted(groups, key=lambda s: s == ".html"):  # HTML は参照先のファイルより後に置く
        aws(
            "s3", "cp", str(root), f"s3://{bucket}", "--recursive", "--exclude", "*",
            "--include", f"*{suffix}", "--content-type", CONTENT_TYPES[suffix], *common,
        )  # fmt: skip
    # 直前に全ファイルを配置済みのため、sync は不要になったファイルの削除だけを行う
    aws("s3", "sync", str(root), f"s3://{bucket}", "--delete", "--size-only", "--exclude", HEALTH_KEY, "--only-show-errors")
    health = json.dumps({"status": "ok", "app": cfg["name"], "version": version})
    aws("s3", "cp", "-", f"s3://{bucket}/{HEALTH_KEY}", "--content-type", "application/json", *common, stdin=health)
    invalidate(distribution)

    # static.headers は app-static の apply で反映される。apply 漏れをここで検出する
    with urllib.request.urlopen(f"{url}/", timeout=30) as res:
        missing = missing_headers(cfg["static"]["headers"], res.headers)
    if missing:
        fail("app.yaml の static.headers が反映されていません。app-static を apply してください: " + " / ".join(missing))
    print(f"✅ {sum(map(len, groups.values()))} ファイルを配置しました: {url}", file=sys.stderr)


def stop(bucket: str, distribution: str) -> None:
    aws("s3", "rm", f"s3://{bucket}", "--recursive", "--only-show-errors")
    invalidate(distribution)
    print("✅ 全ファイルを削除し、公開を停止しました（再開は deploy）", file=sys.stderr)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("command", choices=["deploy", "version", "stop"])
    ap.add_argument("app_yaml")
    ap.add_argument("--version", default="")
    ap.add_argument("--repo", default=os.getenv("GITHUB_REPOSITORY"), help="owner/name（既定: $GITHUB_REPOSITORY）")
    args = ap.parse_args(argv)
    try:
        cfg = load(args.app_yaml)
        if cfg["runtime"] != "static":
            fail("runtime: static のアプリ専用です")
        if not args.repo:
            fail("--repo（owner/name）が必要です")
        app_root = Path(args.app_yaml).resolve().parent
        others_names(cfg, args.repo, read_reserved())
        check_workflow_refs(cfg, app_root / ".github/workflows")
        bucket = env("SITE_BUCKET")
        check_site_bucket(cfg, bucket)
        if args.command == "version":
            print(current_version(bucket))
        elif args.command == "stop":
            stop(bucket, env("DISTRIBUTION_ID"))
        else:
            if not args.version:
                fail("--version（コミット SHA）が必要です")
            deploy(cfg, app_root, args.version)
    except AppConfigError as e:
        if os.getenv("GITHUB_ACTIONS") == "true":
            print(f"::error::{e}")
        print(f"❌ {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
