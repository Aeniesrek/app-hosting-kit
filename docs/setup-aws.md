# AWS へ新しいアプリをデプロイする手順

管理者権限が必要な `account` 層と `app-base` 層は手元で apply し、`app-runtime` 層は GitHub Actions が apply します。

```
① account      … アカウントに1回      … 管理者が手元で apply
② app-base     … アプリごとに1回      … 管理者が手元で apply
③ Environments … アプリごとに1回      … gh コマンドで登録
④ app-runtime  … main への push ごと   … GitHub Actions（毎晩 0:00 JST に CodeBuild が destroy）
```

前提：AWS CLI のプロファイル（例 `dev-admin`）で `aws sso login` 済み、`gh auth login` 済み、Terraform 1.17.3。

> Terraform が SSO トークンを更新できずに失敗する場合は、AWS CLI の一時認証情報を環境変数で渡す：
> `eval "$(aws configure export-credentials --profile <profile> --format env)"; unset AWS_PROFILE`

## ① account（アカウントに1回）

[cloud/aws/account/README.md](../cloud/aws/account/README.md) を参照。既存の OIDC プロバイダーがある場合は再作成せずに import する。

## ② アプリの生成と app-base の apply

```bash
# app-hosting-kit のリポジトリで
scripts/new-app.sh hello                     # ../app-hello を生成
# reserved-names.txt に「hello  <owner>/app-hello」を追加し、バージョンを上げる（v1.1 など）

cd ../app-hello
gh repo create <owner>/app-hello --public --source . --push   # develop を push

# app-base の入力変数を app.yaml から生成する（--alert-email は夜間 destroy 失敗時の通知先）
python ../app-hosting-kit/scripts/app_config.py base-tfvars app.yaml \
  --repo <owner>/app-hello --alert-email <通知先> > ../app-hosting-kit/cloud/aws/app-base/hello.tfvars.json

# GitHub が immutable subject 形式（owner@ID/repo@ID）の sub を発行する場合は、その識別子を tfvars に追加する。
# 追加しないと IAM ロールの信頼条件に一致せず、デプロイが AssumeRoleWithWebIdentity で失敗する。
gh api repos/<owner>/app-hello/actions/oidc/customization/sub --jq .sub_claim_prefix   # 例: repo:owner@123/app-hello@456
#   → use_immutable_subject が true なら、"repo:" を除いた値を hello.tfvars.json の "github_repo_immutable" に設定する

cd ../app-hosting-kit/cloud/aws/app-base
# 初回は tfstate バケットが存在しないため、ローカル backend で作成してから S3 へ移行する
printf 'terraform {\n  backend "local" {}\n}\n' > backend_override.tf
AWS_PROFILE=<profile> terraform init
AWS_PROFILE=<profile> terraform plan  -var-file=hello.tfvars.json     # 追加のみ・変更0・削除0 を確認
AWS_PROFILE=<profile> terraform apply -var-file=hello.tfvars.json
BUCKET=$(terraform output -raw tf_state_bucket)
rm backend_override.tf
AWS_PROFILE=<profile> terraform init -migrate-state -backend-config="bucket=$BUCKET"
rm -f terraform.tfstate terraform.tfstate.backup  # S3 への移行を確認してから削除
```

- app-base のディレクトリは複数のアプリで共用するため、**対象アプリを切り替える際は必ず `init -reconfigure -backend-config="bucket=<対象アプリの tfstate バケット>"` を実行してから plan する**（tfstate の取り違え防止）。
- apply の出力 `github_deploy_role_arn`・`github_plan_role_arn`・`tf_state_bucket` を③で使う。
- 通知先に「AWS Notification - Subscription Confirmation」が届くので、リンクを開いて購読を確定する（未確定の間は通知が届かない）。

## ③ GitHub Environments の作成

GitHub Environment を指定したジョブの OIDC トークンは、sub クレームが `repo:<owner>/<repo>:environment:aws-prod` になります。
app-base の IAM ロールはこの Environment からのトークンのみを信頼します。
値はアカウント ID を含むため、公開リポジトリのログに出ないよう **Variables ではなく Secrets** に登録してください（v1.2 以降）。
**aws-prod はデプロイブランチを main に限定** してください（限定しないと、任意のブランチから本番用ロールを引き受けられる）。

```bash
R=<owner>/app-hello
# aws-prod：main ブランチのみ
gh api -X PUT repos/$R/environments/aws-prod \
  -F "deployment_branch_policy[protected_branches]=false" -F "deployment_branch_policy[custom_branch_policies]=true"
gh api -X POST repos/$R/environments/aws-prod/deployment-branch-policies -f name=main -f type=branch
gh secret set AWS_ROLE_ARN    --env aws-prod -R $R --body "<github_deploy_role_arn>"
gh secret set TF_STATE_BUCKET --env aws-prod -R $R --body "<tf_state_bucket>"

# aws-plan：PR の plan 用（読み取り専用ロール）
gh api -X PUT repos/$R/environments/aws-plan
gh secret set AWS_PLAN_ROLE_ARN --env aws-plan -R $R --body "<github_plan_role_arn>"
gh secret set TF_STATE_BUCKET   --env aws-plan -R $R --body "<tf_state_bucket>"
```

## ④ デプロイ

`develop` を `main` にマージ（または main に push）すると、`app-deploy.yml` が
ユニットテスト → 安全チェック → イメージ push・terraform apply → E2E テスト → 失敗時ロールバック を実行します。
毎晩 0:00 JST に CodeBuild（`<name>-nightly-destroy`）が app-runtime を destroy します。DynamoDB のデータは残ります。

## 静的アプリ（`runtime: static`）の場合

②〜④の代わりに次の手順で行う。①（account）は共通。`app-base`・`app-runtime` と Environment `aws-plan` は使わない。

```bash
scripts/new-app.sh --static hello      # ../app-hello を生成。reserved-names.txt にも追加する
cd ../app-hello
gh repo create <owner>/app-hello --public --source . --push

# 入力変数を app.yaml から生成する。github_repo_immutable は②と同じ方法で確認して追記する
python ../app-hosting-kit/scripts/app_config.py base-tfvars app.yaml \
  --repo <owner>/app-hello > ../app-hosting-kit/cloud/aws/app-static/hello.tfvars.json

cd ../app-hosting-kit/cloud/aws/app-static
# 初回は②と同じく、ローカル backend で apply してから S3 へ移行する（backend_override.tf → apply → init -migrate-state）
AWS_PROFILE=<profile> terraform plan  -var-file=hello.tfvars.json
AWS_PROFILE=<profile> terraform apply -var-file=hello.tfvars.json

R=<owner>/app-hello
gh api -X PUT repos/$R/environments/aws-prod \
  -F "deployment_branch_policy[protected_branches]=false" -F "deployment_branch_policy[custom_branch_policies]=true"
gh api -X POST repos/$R/environments/aws-prod/deployment-branch-policies -f name=main -f type=branch
# アカウント ID を含む値は Secrets、それ以外は Variables に登録する
terraform output -raw github_deploy_role_arn | gh secret set AWS_ROLE_ARN --env aws-prod -R $R
terraform output -raw site_bucket            | gh secret set SITE_BUCKET  --env aws-prod -R $R
gh variable set DISTRIBUTION_ID --env aws-prod -R $R --body "$(terraform output -raw distribution_id)"
gh variable set APP_URL         --env aws-prod -R $R --body "$(terraform output -raw app_url)"
```

- `main` への push で、ユニットテスト → ファイルの配置 → キャッシュの無効化 → ヘッダーの検証 → E2E テスト → 失敗時ロールバック を実行する。
- 対象アプリを切り替える際は、②と同じく必ず `init -reconfigure -backend-config="bucket=<対象アプリの tfstate バケット>"` を実行する。
- 完全に撤去するとき：tfstate バケットを state から外し（`terraform state rm` で `aws_s3_bucket.tfstate` と、その versioning・暗号化・公開ブロックの4つ）、
  `terraform destroy -var-file=hello.tfvars.json` を実行する。CloudFront の削除で URL は失われ、同じ URL には戻せない。最後に tfstate バケットを空にして削除する。

## アプリの廃止

1. Actions → Destroy (prod) で app-runtime を destroy する
2. app-base の DynamoDB テーブルには削除保護（`deletion_protection_enabled`）があるため、無効化してから `terraform destroy` する
3. アプリ名は `reserved-names.txt` に残す（同じ名前の再利用は事故の原因になる）
