# =============================================================================
# app-static：静的アプリ（app.yaml の runtime: static）用の永続リソース（約束事 1章・12章）
#   アプリごとに1回、管理者が手元から apply する。app-base / app-runtime は使わない。
#   - S3（非公開）+ CloudFront。CloudFront の既定の証明書（*.cloudfront.net）で HTTPS になる
#   - 時間課金のリソースを含まないため、夜間に destroy しない。URL は変わらない
#   - GitHub Actions に許可するのは、ファイルの配置とキャッシュの無効化だけ（インフラは変更できない）
#   入力変数は app.yaml から生成する：python scripts/app_config.py base-tfvars <app.yaml> --repo <owner/app-name>
# =============================================================================
terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # bucket は init 時に -backend-config="bucket=..." で渡す（初回の手順は docs/setup-aws.md）
  backend "s3" {
    key          = "static/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    use_lockfile = true
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
      Layer     = "app-static"
    }
  }
}

data "aws_caller_identity" "current" {}

locals {
  name       = "${var.project}-prod"
  account_id = data.aws_caller_identity.current.account_id
}

# -----------------------------------------------------------------------------
# tfstate 用 S3（app-base と同じ構成）
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "tfstate" {
  bucket = "${var.project}-tfstate-${local.account_id}"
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
# 配信用 S3。直接は公開せず、CloudFront からの読み取りだけを許可する
# -----------------------------------------------------------------------------
resource "aws_s3_bucket" "site" {
  bucket        = "${var.project}-site-${local.account_id}"
  force_destroy = true # 中身はデプロイで再配置できるため、撤去時はファイルごと削除する
}

resource "aws_s3_bucket_public_access_block" "site" {
  bucket                  = aws_s3_bucket.site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "site" {
  bucket = aws_s3_bucket.site.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "AllowCloudFrontRead"
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = "${aws_s3_bucket.site.arn}/*"
      Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.site.arn } }
    }]
  })
}

# -----------------------------------------------------------------------------
# CloudFront
# -----------------------------------------------------------------------------
resource "aws_cloudfront_origin_access_control" "site" {
  name                              = local.name
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

# app.yaml の static.headers を付ける。nosniff と HSTS は全アプリ共通。
resource "aws_cloudfront_response_headers_policy" "site" {
  name = local.name

  security_headers_config {
    content_type_options {
      override = true
    }
    strict_transport_security {
      access_control_max_age_sec = 31536000
      override                   = true
    }
  }

  dynamic "custom_headers_config" {
    for_each = length(var.response_headers) > 0 ? [1] : []
    content {
      dynamic "items" {
        for_each = var.response_headers
        content {
          header   = items.key
          value    = items.value
          override = true
        }
      }
    }
  }
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

resource "aws_cloudfront_distribution" "site" {
  enabled             = true
  comment             = local.name
  default_root_object = "index.html"
  http_version        = "http2and3"
  is_ipv6_enabled     = true
  price_class         = "PriceClass_200" # 日本を含む

  origin {
    origin_id                = "s3"
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
  }

  default_cache_behavior {
    target_origin_id           = "s3"
    viewer_protocol_policy     = "redirect-to-https"
    allowed_methods            = ["GET", "HEAD"]
    cached_methods             = ["GET", "HEAD"]
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.optimized.id
    response_headers_policy_id = aws_cloudfront_response_headers_policy.site.id
  }

  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  viewer_certificate {
    cloudfront_default_certificate = true
  }
}

# -----------------------------------------------------------------------------
# GitHub Actions のデプロイ用ロール（OIDC）。信頼条件は app-base と同じ
# -----------------------------------------------------------------------------
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com" # ../account が管理する
}

locals {
  github_subjects = compact([
    "repo:${var.github_repo}",
    var.github_repo_immutable == "" ? "" : "repo:${var.github_repo_immutable}",
  ])
}

data "aws_iam_policy_document" "github_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [data.aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # 指定した GitHub Environment（main ブランチに限定して運用する）のジョブのみ許可
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [for s in local.github_subjects : "${s}:environment:${var.deploy_environment}"]
    }
  }
}

resource "aws_iam_role" "github_deploy" {
  name                 = "${var.project}-github-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_assume.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "github_deploy" {
  name = "deploy-static-files"
  role = aws_iam_role.github_deploy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "ListSiteFiles"
        Effect   = "Allow"
        Action   = "s3:ListBucket"
        Resource = aws_s3_bucket.site.arn
      },
      {
        Sid      = "WriteSiteFiles"
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = "${aws_s3_bucket.site.arn}/*"
      },
      {
        Sid      = "InvalidateCache"
        Effect   = "Allow"
        Action   = ["cloudfront:CreateInvalidation", "cloudfront:GetInvalidation"]
        Resource = aws_cloudfront_distribution.site.arn
      },
    ]
  })
}

# -----------------------------------------------------------------------------
# 夜間の公開停止（app.yaml の schedule.nightly_stop: on のときだけ作成する）
#   EventBridge Scheduler が S3 の API を直接呼び、入口の index.html と health を削除する。
#   以降は URL を開いてもエラーになる。再開は Deploy (prod) の実行。URL は変わらない。
# -----------------------------------------------------------------------------
locals {
  nightly_stop_keys = var.nightly_stop_enabled ? toset(["index.html", "health"]) : toset([])
}

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "nightly_stop" {
  count              = var.nightly_stop_enabled ? 1 : 0
  name               = "${var.project}-nightly-stop"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

resource "aws_iam_role_policy" "nightly_stop" {
  count = var.nightly_stop_enabled ? 1 : 0
  name  = "delete-entry-files"
  role  = aws_iam_role.nightly_stop[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:DeleteObject"
      Resource = [for k in local.nightly_stop_keys : "${aws_s3_bucket.site.arn}/${k}"]
    }]
  })
}

resource "aws_scheduler_schedule" "nightly_stop" {
  for_each                     = local.nightly_stop_keys
  name                         = "${var.project}-nightly-stop-${replace(each.key, ".", "-")}"
  schedule_expression          = var.nightly_stop_schedule
  schedule_expression_timezone = "Asia/Tokyo"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = "arn:aws:scheduler:::aws-sdk:s3:deleteObject"
    role_arn = aws_iam_role.nightly_stop[0].arn
    input    = jsonencode({ Bucket = aws_s3_bucket.site.bucket, Key = each.key })

    retry_policy {
      maximum_retry_attempts       = 3
      maximum_event_age_in_seconds = 3600
    }
  }
}
