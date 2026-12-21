# =============================================================================
# account：アカウント共通リソース。AWS アカウントに1回だけ、管理者が手元から apply する（約束事 1章）
#   - GitHub OIDC プロバイダー：アカウントに1つしか作成できない。各アプリの app-base はこれを参照する
#   - 予算アラート：料金はアカウント全体で判定されるので、ここに1つだけ置く
#   - アプリを廃止しても（app-base を destroy しても）この層は残る → 他のアプリが GitHub Actions から AWS に認証できなくなる事故を防ぐ
#
#   既存の OIDC プロバイダー（電卓の bootstrap が作成）は、再作成せず import して管理を移す（README 参照）。
#   作り直すと、その間すべてのアプリがデプロイできなくなる。
# =============================================================================

terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # tfstate の保存先。バケット名は init 時に -backend-config="bucket=..." で渡す。
  # ※ 一番最初はバケットがまだ無いので、この backend ブロックを一時的に外して作る（README 参照）。
  backend "s3" {
    key          = "account/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = "account"
      ManagedBy = "terraform"
      Layer     = "account"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
}

# -----------------------------------------------------------------------------
# この層の tfstate 用 S3 バケット
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "tfstate" {
  bucket = "account-tfstate-${local.account_id}"
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# -----------------------------------------------------------------------------
# GitHub OIDC プロバイダー
#   GitHub Actions が発行する OIDC トークンを信頼するための登録。アカウントに1つだけ。
#   prevent_destroy ＝ terraform destroy で消そうとしたら止める（全アプリの GitHub Actions が AWS に認証できなくなるため）。
# -----------------------------------------------------------------------------
resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]

  lifecycle {
    prevent_destroy = true
  }
}

# -----------------------------------------------------------------------------
# 予算アラート（アカウント全体の料金で判定）
#   月の料金が予算の 80% を超えたとき（実績）と、100% を超えそうなとき（予測）にメールが届く。
#   ※ 通知するだけで、課金を止めるわけではない。
# -----------------------------------------------------------------------------
resource "aws_budgets_budget" "monthly" {
  count = var.budget_enabled ? 1 : 0

  name         = var.budget_name
  budget_type  = "COST"
  limit_amount = tostring(var.budget_limit_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 80
    threshold_type             = "PERCENTAGE"
    notification_type          = "ACTUAL"
    subscriber_email_addresses = [var.budget_email]
  }

  notification {
    comparison_operator        = "GREATER_THAN"
    threshold                  = 100
    threshold_type             = "PERCENTAGE"
    notification_type          = "FORECASTED"
    subscriber_email_addresses = [var.budget_email]
  }
}
