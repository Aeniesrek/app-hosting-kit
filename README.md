# app-hosting-kit

アプリケーションをクラウドへ共通の手順でデプロイするための共通基盤です。
各アプリのリポジトリは **アプリケーションコードと設定ファイル `app.yaml` だけ** を持ち、
インフラ定義（Terraform）・CI/CD ワークフロー・データストアへの接続は本リポジトリが提供します。

- 1アプリ＝1クラウド（`app.yaml` の `cloud:` に1つだけ指定）。クラウドの移行は `cloud:` の変更で行う
- アプリのリポジトリはクラウド別に分けない。リポジトリ名・リソース名にクラウド名を含めない（例 `app-breakout`）
- 本リポジトリはバージョンタグ（`v1`, `v1.1`, `v2` …）を発行し、各アプリはタグを指定して参照する

仕様 → **[docs/contract.md](docs/contract.md)（約束事 v1）**　／　設計資料（非技術者向けの図解）→ [docs/design/common-vs-specific.html](docs/design/common-vs-specific.html)

## 構成

```
cloud/aws/account/        アカウント共通リソース（アカウントに1回 apply）：GitHub OIDC プロバイダー・予算アラート
cloud/aws/app-base/       アプリ別の永続リソース（アプリごとに1回 apply・destroy しない）
                          ：tfstate 用 S3・ECR・DynamoDB・CloudWatch Logs・IAM ロール・夜間 destroy（CodeBuild）
cloud/aws/app-runtime/    アプリ別の実行環境（デプロイのたびに apply・毎晩 0:00 JST に destroy）：VPC・ALB・ECS Fargate
cloud/aws/app-static/     静的アプリ（runtime: static）用の永続リソース（アプリごとに1回 apply）：S3・CloudFront（HTTPS）・IAM ロール
                          ：上の app-base / app-runtime の代わりに使う。時間課金がなく、URL は変わらない
cloud/aws/modules/        app-runtime が使う Terraform モジュール（network / alb / ecs_service）
adapters/python/          ストレージアダプター（put / query / get。メモリ実装と DynamoDB 実装）
.github/workflows/        app-*.yml … アプリから呼び出す再利用ワークフロー（app-ci / app-deploy / app-destroy / app-plan）
                          kit-ci.yml … 本リポジトリ自身の CI
.github/actions/prepare/  再利用ワークフローの共通前処理（app.yaml の検証と環境変数への展開）
scripts/app_config.py     app.yaml の検証・変換・安全チェック
scripts/static_site.py    静的アプリのファイル配置・公開停止
scripts/new-app.sh        template/（--static なら template-static/）から新しいアプリのリポジトリを生成する
reserved-names.txt        使用済みのアプリ名とリポジトリの対応表（重複防止）
template/                 新規アプリのテンプレート（サンプル：ひとこと掲示板）
template-static/          静的アプリ用のテンプレート
docs/                     仕様・セットアップ手順・設計資料
```

## 新しいアプリを作る

```bash
scripts/new-app.sh hello            # → ../app-hello（サーバーあり：ALB + ECS + DynamoDB）
scripts/new-app.sh --static hello   # → ../app-hello（サーバーなし：S3 + CloudFront・HTTPS）
```

以降の手順は [docs/setup-aws.md](docs/setup-aws.md)（account → app-base → GitHub Environments → デプロイ）。

## 本リポジトリの開発

```bash
python -m venv .venv && . .venv/Scripts/activate
pip install -r requirements-dev.txt
ruff check . && ruff check template && ruff check template-static && pytest && (cd template && pytest)
for d in cloud/aws/account cloud/aws/app-base cloud/aws/app-runtime cloud/aws/app-static; do
  terraform -chdir=$d init -backend=false && terraform -chdir=$d validate && terraform -chdir=$d test
done
```

- ブランチ運用は `feature/**` → `develop`。リリース時に `main` へマージしてタグ（`v1.1` など）を付ける
- 後方互換を壊す変更（`app.yaml` の項目の削除・必須化、ストレージアダプターの API 変更など）はメジャーバージョン（`v2`）を上げる
- `reserved-names.txt` を変更したらバージョンを上げる（各アプリは参照中のバージョンの一覧で検証される）
