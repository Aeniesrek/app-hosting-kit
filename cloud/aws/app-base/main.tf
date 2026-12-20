# =============================================================================
# app-base：アプリ別の永続リソース。アプリごとに1回、管理者が手元から apply する（約束事 1章）
#   - 壊さない（destroyしない）リソースだけを置く
#   - tfstate 用 S3 / ECR / DynamoDB / CloudWatch Logs / IAM ロール / 夜間 destroy（CodeBuild）/ 失敗通知（SNS）
#   - アカウント共通リソース（GitHub OIDC プロバイダー・予算アラート）は ../account が管理する。ここでは参照のみ
#   - 入力変数は app.yaml から生成する：python scripts/app_config.py base-tfvars <app.yaml> --repo <owner/app-name>
#   - 状態ファイルは、ここで作る S3 に保存する（初回だけ手元に作り、あとで S3 へ移す。README 参照）
# =============================================================================

# Terraform のバージョン制約と、使用するプロバイダー（AWS）の指定。
#   "~> 6.0" ＝ 6.x の範囲なら OK（勝手に 7.0 にはしない）
terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # tfstate の保存先。app-runtime と同じ S3 バケットの別キーに置く。
  # key が「bootstrap/」なのは旧構成（aws-app-template の bootstrap）の tfstate を引き継ぐため。変更しないこと。
  # bucket は init 時に -backend-config="bucket=..." で渡す。
  # ※ 一番最初はこの S3 がまだ無いので、この backend ブロックを一時的に外して作る（README 参照）。
  backend "s3" {
    key          = "bootstrap/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    use_lockfile = true
  }
}

# プロバイダー設定（リージョン：東京）。
# default_tags ＝ このプロバイダーで作成する全リソースに付与するタグ。Project で所属アプリを識別できる。
provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project   = var.project
      ManagedBy = "terraform"
      Layer     = "app-base"
    }
  }
}

# 今ログインしている AWS アカウントの情報を調べる（作るのではなく、参照するだけ）。
data "aws_caller_identity" "current" {}

# アカウント ID（12桁）。S3 バケット名をグローバルで一意にするために使う。
locals {
  account_id = data.aws_caller_identity.current.account_id
}

# -----------------------------------------------------------------------------
# Terraform 状態ファイル保存用 S3（ロックは S3 ネイティブロック use_lockfile を使用）
# -----------------------------------------------------------------------------
# tfstate 用バケット。バケット名はグローバルで一意である必要があるため、末尾にアカウント ID を付ける。
resource "aws_s3_bucket" "tfstate" {
  bucket = "${var.project}-tfstate-${local.account_id}"
}

# バージョニング：上書き前の版を保持し、tfstate が破損しても以前の版に戻せるようにする。
resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

# 暗号化：保存するファイルを自動で暗号化する。
resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# 公開ブロック：うっかりインターネットに公開してしまう設定を、すべて禁止する。
resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# -----------------------------------------------------------------------------
# ECR（Dockerイメージ置き場）
# -----------------------------------------------------------------------------
# name ＝ ECR リポジトリ名。
# image_tag_mutability ＝ 同じタグ名でイメージを上書きしてよいか。
#   IMMUTABLE ＝ 上書き禁止。タグ（コミットID）と中身の対応が、後から変わらないことを保証する。
resource "aws_ecr_repository" "app" {
  name                 = var.project
  image_tag_mutability = "IMMUTABLE"

  image_scanning_configuration {
    scan_on_push = true # 脆弱性の基本スキャン（無料）
  }
}

# 古いイメージを自動削除するライフサイクルポリシー。
resource "aws_ecr_lifecycle_policy" "app" {
  repository = aws_ecr_repository.app.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "最新10個だけ残す（保管料の節約）"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}

# -----------------------------------------------------------------------------
# DynamoDB（アプリのデータ）— 環境ごとに1テーブル。アプリをdestroyしてもデータは残る
# -----------------------------------------------------------------------------
# for_each ＝ environments の数だけテーブルを作る（今は prod の1つだけ）。
# each.key に環境名が入る → テーブル名は <project>-prod-data になる。
# 形は「pk + sk の汎用テーブル」1つだけ。どのアプリでも pk/sk の入れ方を工夫して使う
# （例：ブロック崩しは pk="SCORE"、sk="<点数>#<日時>" でランキング順に並べる）。
resource "aws_dynamodb_table" "data" {
  for_each = var.storage_enabled ? toset(var.environments) : toset([])

  name         = "${var.project}-${each.key}-data"
  billing_mode = "PAY_PER_REQUEST" # 使った分だけ課金
  # キー：pk（パーティションキー）と sk（ソートキー）。使い方はストレージアダプター（adapters/python）を参照。
  hash_key  = "pk"
  range_key = "sk"
  # 削除保護：Terraform や管理画面から、誤って消せないようにする。
  deletion_protection_enabled = true

  # キーに使う項目の型を宣言する（S ＝ 文字列）。キー以外の項目は事前の宣言がいらない。
  attribute {
    name = "pk"
    type = "S"
  }
  attribute {
    name = "sk"
    type = "S"
  }

  # TTL：expires_at（UNIX 時刻・秒）を過ぎた項目を DynamoDB が自動削除する（追加料金なし）。
  # expires_at はストレージアダプターが書き込み時に設定する（app.yaml の storage.ttl_days。0 なら設定しない）。
  ttl {
    attribute_name = "expires_at"
    enabled        = true
  }

  # PITR（ポイントインタイムリカバリ）：過去35日間の好きな時点に、データを巻き戻せるようにする。
  point_in_time_recovery {
    enabled = true
  }
}

# -----------------------------------------------------------------------------
# CloudWatch Logs — 環境ごとに1つ。
#   app-runtime 側に置くと夜間 destroy でログまで削除されるため、app-base に置く。
# -----------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "app" {
  for_each = toset(var.environments)

  name              = "/ecs/${var.project}-${each.key}"
  retention_in_days = var.log_retention_days
}

# -----------------------------------------------------------------------------
# ECS タスク用 IAM ロール
#   execution role = ECSがイメージ取得・ログ出力に使う
#   task role      = アプリ自身がDynamoDBへアクセスするのに使う
# -----------------------------------------------------------------------------
# ECS タスクのみが引き受けられる信頼ポリシー。
# この data は AWS に何かを作るのではなく、権限の文書（JSON）を組み立てるだけ。
data "aws_iam_policy_document" "ecs_tasks_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ecs-tasks.amazonaws.com"]
    }
  }
}

# ECS タスク実行ロール（イメージの取得・ログ出力に使用）。
resource "aws_iam_role" "ecs_execution" {
  name               = "${var.project}-ecs-execution"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

# AWS 管理ポリシー（ECR からのイメージ取得・CloudWatch Logs への書き込み）を付与する。
resource "aws_iam_role_policy_attachment" "ecs_execution" {
  role       = aws_iam_role.ecs_execution.name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonECSTaskExecutionRolePolicy"
}

# アプリケーション自身が使うタスクロール。
resource "aws_iam_role" "ecs_task" {
  name               = "${var.project}-ecs-task"
  assume_role_policy = data.aws_iam_policy_document.ecs_tasks_assume.json
}

# アプリに許可する操作は var.app_table_actions に並べたものだけ（最小権限）。
# 既定は「書く・1件読む・まとめて読む・テーブル情報を見る」。削除（DeleteItem）や全件読み（Scan）は許可していない。
resource "aws_iam_role_policy" "ecs_task_dynamodb" {
  count = var.storage_enabled ? 1 : 0
  name  = "dynamodb-app-data"
  role  = aws_iam_role.ecs_task.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = var.app_table_actions
      Resource = [for t in aws_dynamodb_table.data : t.arn]
    }]
  })
}

# -----------------------------------------------------------------------------
# GitHub Actions → AWS の認証（OIDC：長期アクセスキーを使わない方式）
# -----------------------------------------------------------------------------
# GitHub Actions が発行する OIDC トークンを信頼するための登録（OIDC プロバイダー）。
# これにより、AWS のパスワード（アクセスキー）を GitHub に預けずに済む。
#
# 【注意】OIDC プロバイダーはアカウントに1つしか作成できないため、../account が管理する。
#   ここでは既にある登録を「探して使う」だけで、作りも消しもしない。
#   → account より先に app-base を apply すると data source の参照エラーで停止する（適用順序の誤りを検出）。
data "aws_iam_openid_connect_provider" "github" {
  url = "https://token.actions.githubusercontent.com"
}

locals {
  github_oidc_provider_arn = data.aws_iam_openid_connect_provider.github.arn
}

# GitHub の OIDC トークンの sub クレームの接頭辞。
# GitHubの新形式(immutable subject: owner@ID/repo@ID)と旧形式の両方を受け付ける（どちらも同じリポジトリ）。
locals {
  github_subjects = compact([
    "repo:${var.github_repo}",
    var.github_repo_immutable == "" ? "" : "repo:${var.github_repo_immutable}",
  ])
}

# GitHub Actions 用ロールの信頼ポリシー。
#   aud ＝ トークンの対象（audience）が sts.amazonaws.com であること
#   sub ＝ 指定したリポジトリの、指定した GitHub Environment で実行されたジョブであること
data "aws_iam_policy_document" "github_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # GitHub Environment「aws-prod」で実行されたジョブのみ許可（約束事 4章）。
    #   Environment を指定したジョブのトークンは sub が「…:environment:aws-prod」になる（ブランチ名は含まれない）。
    #   main 以外のブランチから使えないよう、Environment のデプロイブランチ制限で main に限定する（docs/setup-aws.md）。
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [for s in local.github_subjects : "${s}:environment:${var.deploy_environment}"]
    }
  }
}

# GitHub Actions のデプロイ用ロール。max_session_duration ＝ セッションの最大時間（3600秒）。
resource "aws_iam_role" "github_deploy" {
  name                 = "${var.project}-github-deploy"
  assume_role_policy   = data.aws_iam_policy_document.github_assume.json
  max_session_duration = 3600
}

# デプロイ用ロールの権限（最小権限）。
#   このアプリの app-runtime の作成・削除に必要な操作だけを許可する。
#   以前は PowerUserAccess（IAM 以外ほぼ何でもできる）だったが、
#   万一 GitHub 側が乗っ取られたときの被害を小さくするため、ここまで絞っている。
#   許可しない操作：tfstate バケットの他のキー（app-base の tfstate）の操作、DynamoDB のデータの読み取り・削除、
#                   ECR リポジトリ自体の削除、IAM ロールの作成、東京以外のリージョンの利用 など。
data "aws_iam_policy_document" "github_deploy" {
  # ① Docker イメージを ECR に push する
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"]
  }
  statement {
    sid = "EcrPushToAppRepository"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:InitiateLayerUpload",
      "ecr:UploadLayerPart",
      "ecr:CompleteLayerUpload",
      "ecr:PutImage",
      "ecr:BatchGetImage",
      "ecr:GetDownloadUrlForLayer",
      "ecr:DescribeImages",
      "ecr:DescribeRepositories",
      "ecr:ListTagsForResource",
      "ecr:GetLifecyclePolicy",
      "ecr:GetRepositoryPolicy",
    ]
    resources = [aws_ecr_repository.app.arn]
  }

  # ② tfstate（S3）の読み書き。各環境のプレフィックス（prod/ など）のみ。bootstrap/（app-base の tfstate）は対象外
  statement {
    sid       = "TfStateList"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.tfstate.arn]
  }
  statement {
    sid       = "TfStateReadWrite"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
    resources = [for env in var.environments : "${aws_s3_bucket.tfstate.arn}/${env}/*"]
  }

  # ③ app-base のリソースの参照（設定の読み取りのみ。データは読めない）
  dynamic "statement" {
    for_each = var.storage_enabled ? [1] : []
    content {
      sid       = "DescribeAppDataTables"
      actions   = ["dynamodb:Describe*", "dynamodb:ListTagsOfResource"]
      resources = [for t in aws_dynamodb_table.data : t.arn]
    }
  }
  # PassRole ＝ ECS タスクにロールを渡すための権限。
  # GitHub Actions はロールを作成できず、app-base が作成した2つのロールを渡すことだけができる。
  statement {
    sid       = "PassEcsRoles"
    actions   = ["iam:GetRole", "iam:ListRoleTags", "iam:PassRole"]
    resources = [aws_iam_role.ecs_execution.arn, aws_iam_role.ecs_task.arn]
  }
  # ECS と ALB の初回利用時に AWS が自動作成するサービスリンクロールの作成のみ許可する。
  statement {
    sid       = "ServiceLinkedRolesForEcsAndElb"
    actions   = ["iam:CreateServiceLinkedRole"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "iam:AWSServiceName"
      values   = ["ecs.amazonaws.com", "elasticloadbalancing.amazonaws.com"]
    }
  }

  # ④ app-runtime（VPC / ALB / ECS）の作成・削除。東京リージョンのみ。
  #   ec2:*Vpc* のような * は「その文字を含む操作すべて」という意味。
  statement {
    sid = "AppLayerInRegion"
    actions = [
      "ec2:Describe*",
      "ec2:*Vpc*",
      "ec2:*Subnet*",
      "ec2:*InternetGateway*",
      "ec2:*RouteTable*",
      "ec2:*Route",
      "ec2:*SecurityGroup*",
      "ec2:CreateTags",
      "ec2:DeleteTags",
      "ec2:DeleteNetworkInterface",
      "elasticloadbalancing:*",
      "ecs:*",
    ]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestedRegion"
      values   = [var.region]
    }
  }
}

resource "aws_iam_role_policy" "github_deploy" {
  name   = "deploy-least-privilege"
  role   = aws_iam_role.github_deploy.id
  policy = data.aws_iam_policy_document.github_deploy.json
}

# -----------------------------------------------------------------------------
# PR 用の読み取り専用ロール（terraform plan 用）
#   main への PR を作ると、CI が「マージしたら AWS で何が変わるか」を表示する。
#   変更はできず、アプリのデータや他のファイルの中身も読めない。
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "github_plan_assume" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.github_oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # GitHub Environment「aws-plan」で実行されたジョブのみ許可（フォークからの PR には OIDC トークンが発行されない）。
    #   読み取り専用ロールのため、Environment のブランチ制限はかけない（PR のブランチから使用するため）。
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = [for s in local.github_subjects : "${s}:environment:${var.plan_environment}"]
    }
  }
}

resource "aws_iam_role" "github_plan" {
  name                 = "${var.project}-github-plan"
  assume_role_policy   = data.aws_iam_policy_document.github_plan_assume.json
  max_session_duration = 3600
}

# AWS 管理ポリシー ReadOnlyAccess を付与する。
resource "aws_iam_role_policy_attachment" "github_plan_readonly" {
  role       = aws_iam_role.github_plan.name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# ただし「データの中身」は見せない（Deny は Allow より強い）。
#   - DynamoDB のアプリのデータ
#   - S3 のオブジェクト（各環境の tfstate は plan に必要なため除外）
data "aws_iam_policy_document" "github_plan_deny_data" {
  statement {
    sid       = "DenyReadingTableItems"
    effect    = "Deny"
    actions   = ["dynamodb:GetItem", "dynamodb:BatchGetItem", "dynamodb:Query", "dynamodb:Scan"]
    resources = ["*"]
  }
  statement {
    sid           = "DenyReadingObjectsExceptEnvState"
    effect        = "Deny"
    actions       = ["s3:GetObject*"]
    not_resources = [for env in var.environments : "${aws_s3_bucket.tfstate.arn}/${env}/*"]
  }
}

resource "aws_iam_role_policy" "github_plan_deny_data" {
  name   = "deny-data-reads"
  role   = aws_iam_role.github_plan.id
  policy = data.aws_iam_policy_document.github_plan_deny_data.json
}

# -----------------------------------------------------------------------------
# 夜間の自動 destroy（AWS 側で実行）
#   毎晩決まった時刻に、AWS の時刻指定（EventBridge Scheduler）が CodeBuild を起動し、
#   CodeBuild がアプリの main ブランチの app.yaml から kit_version を読み取り、
#   そのバージョンの app-hosting-kit（cloud/aws/app-runtime）で terraform destroy を実行する。
#
#   なぜ GitHub ではなく AWS で？
#     GitHub の予約実行は、数時間遅れたり、公開リポジトリで60日間更新がないと自動で止まったりする。
#     止まると ALB とコンテナが動き続けて課金が続くので、確実に動く AWS 側に任せる。
#   失敗したら alert_email にメールが届く。
# -----------------------------------------------------------------------------
locals {
  nightly_destroy_name = "${var.project}-nightly-destroy"
}

# CodeBuild の実行ログ。
resource "aws_cloudwatch_log_group" "nightly_destroy" {
  name              = "/codebuild/${local.nightly_destroy_name}"
  retention_in_days = var.log_retention_days
}

# CodeBuild 用のサービスロール。
data "aws_iam_policy_document" "codebuild_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "nightly_destroy" {
  name               = local.nightly_destroy_name
  assume_role_policy = data.aws_iam_policy_document.codebuild_assume.json
}

# 権限は GitHub Actions のデプロイ用ロールと同じ（このアプリの app-runtime の作成・削除に必要な操作のみ）。
resource "aws_iam_role_policy" "nightly_destroy_app" {
  name   = "destroy-app-layer"
  role   = aws_iam_role.nightly_destroy.id
  policy = data.aws_iam_policy_document.github_deploy.json
}

# 自身のロググループへの書き込み権限。
resource "aws_iam_role_policy" "nightly_destroy_logs" {
  name = "write-own-logs"
  role = aws_iam_role.nightly_destroy.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents"]
      Resource = "${aws_cloudwatch_log_group.nightly_destroy.arn}:*"
    }]
  })
}

# CodeBuild ＝ 指定した手順（buildspec）をマネージドなビルド環境で実行するサービス。
#   使った分（分単位）だけ課金。毎晩数分なので、月に数十円程度。
resource "aws_codebuild_project" "nightly_destroy" {
  name          = local.nightly_destroy_name
  description   = "毎晩 prod のアプリ層を terraform destroy する（課金停止の保険）"
  service_role  = aws_iam_role.nightly_destroy.arn
  build_timeout = 30 # 分。これを超えたら失敗扱い

  artifacts {
    type = "NO_ARTIFACTS" # 成果物は作らない
  }

  environment {
    compute_type = "BUILD_GENERAL1_SMALL" # 最小（最安）のビルド環境
    image        = "aws/codebuild/amazonlinux-x86_64-standard:5.0"
    type         = "LINUX_CONTAINER"
  }

  logs_config {
    cloudwatch_logs {
      group_name = aws_cloudwatch_log_group.nightly_destroy.name
    }
  }

  # 実行する手順。Terraform を公式サイトから取ってきて（改ざんがないか確認してから）、
  # app.yaml が指す app-hosting-kit のバージョンで destroy する（kit_version を上げても app-base の再 apply は不要）。
  #   -lock-timeout=15m ＝ GitHub Actions のデプロイ実行中は、state lock の解放を最大15分待ってから destroy する。
  source {
    type      = "NO_SOURCE"
    buildspec = <<-EOT
      version: 0.2
      phases:
        install:
          commands:
            - curl -fsSL -o terraform.zip https://releases.hashicorp.com/terraform/${var.terraform_version}/terraform_${var.terraform_version}_linux_amd64.zip
            - curl -fsSL -o SHA256SUMS https://releases.hashicorp.com/terraform/${var.terraform_version}/terraform_${var.terraform_version}_SHA256SUMS
            - grep "_linux_amd64.zip" SHA256SUMS | sed "s/terraform_.*_linux_amd64.zip/terraform.zip/" | sha256sum -c -
            - unzip -o terraform.zip -d /usr/local/bin
        build:
          commands:
            - git clone --depth 1 --branch main https://github.com/${var.github_repo}.git app
            - KIT_REF=$(awk '/^kit_version:/ {print $2}' app/app.yaml | tr -d "\"'")
            - test -n "$KIT_REF"
            - git clone --depth 1 --branch "$KIT_REF" https://github.com/${var.kit_repo}.git kit
            - cd kit/cloud/aws/app-runtime
            - terraform init -input=false -backend-config="bucket=${aws_s3_bucket.tfstate.bucket}"
            - terraform destroy -auto-approve -input=false -lock-timeout=15m -var "project=${var.project}" -var "image_tag=unused" -var "storage_enabled=${var.storage_enabled}"
    EOT
  }
}

# EventBridge Scheduler 用のロール。CodeBuild の起動のみ許可。
data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "nightly_destroy_scheduler" {
  name               = "${local.nightly_destroy_name}-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

resource "aws_iam_role_policy" "nightly_destroy_scheduler" {
  name = "start-nightly-destroy"
  role = aws_iam_role.nightly_destroy_scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "codebuild:StartBuild"
      Resource = aws_codebuild_project.nightly_destroy.arn
    }]
  })
}

# 毎晩の時刻指定。schedule_expression_timezone で、日本時間のまま書ける。
#   cron(分 時 日 月 曜日 年)。? は「指定しない」、* は「毎」。
resource "aws_scheduler_schedule" "nightly_destroy" {
  name                         = local.nightly_destroy_name
  schedule_expression          = var.nightly_destroy_schedule
  schedule_expression_timezone = "Asia/Tokyo"
  state                        = var.nightly_destroy_enabled ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF" # 時刻ぴったりに動かす
  }

  # 起動する相手：CodeBuild の StartBuild（AWS の操作を直接呼び出す「ユニバーサルターゲット」）
  target {
    arn      = "arn:aws:scheduler:::aws-sdk:codebuild:startBuild"
    role_arn = aws_iam_role.nightly_destroy_scheduler.arn
    input    = jsonencode({ ProjectName = aws_codebuild_project.nightly_destroy.name })

    retry_policy {
      maximum_retry_attempts       = 3
      maximum_event_age_in_seconds = 3600
    }
  }
}

# 失敗したときのメール通知。
#   SNS ＝ 通知サービス。メール購読は作成直後に確認メールが届き、リンクを押すまで有効にならない。
resource "aws_sns_topic" "alerts" {
  name = "${var.project}-alerts"
}

resource "aws_sns_topic_subscription" "alerts_email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# 夜間 destroy の CodeBuild が失敗・中断・タイムアウトしたイベントを検知する EventBridge ルール。
resource "aws_cloudwatch_event_rule" "nightly_destroy_failed" {
  name = "${local.nightly_destroy_name}-failed"
  event_pattern = jsonencode({
    source        = ["aws.codebuild"]
    "detail-type" = ["CodeBuild Build State Change"]
    detail = {
      "build-status" = ["FAILED", "FAULT", "STOPPED", "TIMED_OUT"]
      "project-name" = [aws_codebuild_project.nightly_destroy.name]
    }
  })
}

resource "aws_cloudwatch_event_target" "nightly_destroy_failed" {
  rule = aws_cloudwatch_event_rule.nightly_destroy_failed.name
  arn  = aws_sns_topic.alerts.arn

  # 通知メールの本文を整形する。<status> などにイベントの値が入る。
  input_transformer {
    input_paths = {
      status = "$.detail.build-status"
      build  = "$.detail.build-id"
    }
    input_template = "\"【${var.project}】夜間の自動destroyが失敗しました（<status>）。prod が動いたままの可能性があります。CodeBuild のログを確認するか、GitHub の Destroy (prod) を手動で実行してください。ビルドID: <build>\""
  }
}

# EventBridge が SNS にメールを頼めるよう許可する。
data "aws_iam_policy_document" "alerts_topic" {
  statement {
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "ArnEquals"
      variable = "aws:SourceArn"
      values   = [aws_cloudwatch_event_rule.nightly_destroy_failed.arn]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts_topic.json
}
