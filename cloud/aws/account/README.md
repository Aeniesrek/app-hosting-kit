# account — アカウント共通リソース

AWS アカウントに **1回だけ** apply する層です。全アプリが共有します。

| リソース | 用途 |
|---|---|
| GitHub OIDC プロバイダー | GitHub Actions の OIDC トークンを信頼するための登録。アカウントに1つしか作成できない |
| 予算アラート（AWS Budgets） | 料金はアカウント全体で集計されるため1つだけ置く |
| S3 バケット `account-tfstate-<アカウントID>` | この層の tfstate |

アプリの app-base を destroy してもこの層は残るため、他のアプリのデプロイに影響しません。
OIDC プロバイダーには `prevent_destroy` を付けています（削除すると全アプリがデプロイ不能になるため）。

## A. 新規アカウントで作成する

```bash
cd cloud/aws/account
# 1) 初回は tfstate バケットが存在しないため、ローカル backend で作成する
#    （backend_override.tf に `terraform { backend "local" {} }` を書けば main.tf を変更せずに済む）
terraform init
terraform apply -var "budget_email=<通知先>"
# 2) override を削除し、tfstate を S3 へ移行する
terraform init -migrate-state -backend-config="bucket=$(terraform output -raw tf_state_bucket)"
```

## B. 既存の OIDC プロバイダー・予算アラートを移管する（2026-12 時点の Aeniesrek アカウント）

現在の管理元は **電卓の bootstrap**（`aws-calc-tfstate-<ACCOUNT_ID>` の `bootstrap/terraform.tfstate`）です。
**再作成せず** `terraform import` でこの層の tfstate に取り込み、その後に電卓側の tfstate から外します
（再作成すると、その間すべてのアプリがデプロイできなくなる）。

```bash
cd cloud/aws/account
P=<profile>   # AWS CLI プロファイル（AWS_PROFILE で指定）
# <ACCOUNT_ID> は `aws sts get-caller-identity --query Account --output text` で確認する

# 1) ローカル backend で初期化し、既存リソースを import する
AWS_PROFILE=$P terraform init
AWS_PROFILE=$P terraform import aws_iam_openid_connect_provider.github \
  arn:aws:iam::<ACCOUNT_ID>:oidc-provider/token.actions.githubusercontent.com
AWS_PROFILE=$P terraform import 'aws_budgets_budget.monthly[0]' <ACCOUNT_ID>:aws-calc-monthly

# 2) plan を確認する：OIDC プロバイダー・予算は変更なし（または軽微な差分）、新規作成は tfstate バケット関連のみ
AWS_PROFILE=$P terraform plan -var "budget_email=<現在の通知先>" -var "budget_name=aws-calc-monthly"
#    → OIDC プロバイダーが replace（再作成）になっている場合は中止する
AWS_PROFILE=$P terraform apply -var "budget_email=<現在の通知先>" -var "budget_name=aws-calc-monthly"
AWS_PROFILE=$P terraform init -migrate-state -backend-config="bucket=$(terraform output -raw tf_state_bucket)"

# 3) 電卓の bootstrap の tfstate から除外する（AWS 上のリソースは削除されない）
#    ※ 除外しないと、電卓の bootstrap を destroy したときに OIDC プロバイダーと予算が削除される
cd <aws-calculator>/terraform/bootstrap
AWS_PROFILE=$P terraform state rm 'aws_iam_openid_connect_provider.github[0]' 'aws_budgets_budget.monthly[0]'
```

- 予算名（`aws-calc-monthly`）は、移管後に `budget_name` を既定値 `account-monthly` に変更してもよい（予算は再作成されるが影響はない）。
- `prevent_destroy` により、この層の `terraform destroy` はエラーで停止する。削除が必要な場合のみ外すこと。
