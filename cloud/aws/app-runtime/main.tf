# =============================================================================
# app-runtime：アプリ別の実行環境。デプロイ時に apply し、夜間に destroy する層（約束事 1章）
#   app-base で作成した ECR・DynamoDB・IAM ロールは名前で参照する（削除しない）
#   入力値は app.yaml からデプロイワークフローが TF_VAR_* で渡す。アプリのリポジトリには Terraform を置かない
#   tfstate は各アプリの S3 バケット（<project>-tfstate-<アカウントID>）の prod/terraform.tfstate
# =============================================================================

# Terraform のバージョン制約（app-base と同じ）と tfstate の保存先。
terraform {
  required_version = ">= 1.10, < 2.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.0"
    }
  }

  # backend ＝ tfstate の保存先。app-base で作成した S3 バケットに置く。
  #   key          ＝ バケット内のオブジェクトキー
  #   encrypt      ＝ 暗号化して保存
  #   use_lockfile ＝ S3 のネイティブロックで同時実行による tfstate の競合を防ぐ
  # bucket は init 時に -backend-config="bucket=..." で渡す
  backend "s3" {
    key          = "prod/terraform.tfstate"
    region       = "ap-northeast-1"
    encrypt      = true
    use_lockfile = true
  }
}

# プロバイダー設定（東京リージョン）。作成する全リソースにタグを付与する。
provider "aws" {
  region = var.region
  default_tags {
    tags = {
      Project     = var.project
      Environment = local.env
      ManagedBy   = "terraform"
    }
  }
}

# リソース名の接頭辞。name は <project>-prod になる。
locals {
  env  = "prod"
  name = "${var.project}-${local.env}"
}

# --- app-base 層のリソースを参照 --------------------------------------------
# data ＝ 既存リソースを名前で参照し、URL や ARN を取得する。
# app-base で作った物を、ここから使うためのつなぎ役。prod を destroy しても、これらは消えない。
data "aws_ecr_repository" "app" {
  name = var.project
}

# DynamoDB テーブル（app.yaml の storage.enabled が false なら参照しない）
data "aws_dynamodb_table" "data" {
  count = var.storage_enabled ? 1 : 0
  name  = "${var.project}-${local.env}-data"
}

data "aws_iam_role" "ecs_execution" {
  name = "${var.project}-ecs-execution"
}

data "aws_iam_role" "ecs_task" {
  name = "${var.project}-ecs-task"
}

# --- アプリ層 -----------------------------------------------------------------
# modules/ のモジュールを呼び出して構成する。= の右側がモジュールへの入力値。
# module.network.vpc_id のように、モジュールの出力を次のモジュールの入力に渡している。

# VPC とサブネットを2つの AZ に作成する。
module "network" {
  source   = "../modules/network"
  name     = local.name
  az_count = 2
}

# ALB。証明書の ARN を渡すと HTTPS になる（未指定なら HTTP のみ）。
module "alb" {
  source          = "../modules/alb"
  name            = local.name
  vpc_id          = module.network.vpc_id
  subnet_ids      = module.network.public_subnet_ids
  certificate_arn = var.certificate_arn
  # アプリとの約束：このポートで待ち受け、このURLで 200 を返す
  target_port       = var.container_port
  health_check_path = var.health_check_path
}

# ECS Fargate サービス。
module "app" {
  source                = "../modules/ecs_service"
  name                  = local.name
  region                = var.region
  vpc_id                = module.network.vpc_id
  subnet_ids            = module.network.public_subnet_ids
  alb_security_group_id = module.alb.security_group_id
  target_group_arn      = module.alb.target_group_arn
  # どのイメージを動かすか。タグ（: の後ろ）には GitHub のコミットID が入る。
  image              = "${data.aws_ecr_repository.app.repository_url}:${var.image_tag}"
  execution_role_arn = data.aws_iam_role.ecs_execution.arn
  task_role_arn      = data.aws_iam_role.ecs_task.arn
  log_group_name     = "/ecs/${local.name}" # app-base で作成済み
  desired_count      = var.desired_count
  use_spot           = var.use_spot
  container_port     = var.container_port
  cpu                = var.cpu
  memory             = var.memory

  # コンテナに渡す環境変数（約束事 5章）。
  #   app-hosting-kit が設定する値（APP_*・PORT・AWS_REGION）は app.yaml の env: で上書きできない（merge の順序）。
  #   APP_STORAGE は旧形式のアプリ（アダプター導入前の breakout）向けの互換。新しいアプリは APP_CLOUD を見る。
  environment = merge(var.app_environment, {
    APP_NAME     = var.project
    APP_CLOUD    = "aws"
    APP_VERSION  = var.image_tag
    APP_TTL_DAYS = tostring(var.ttl_days)
    PORT         = tostring(var.container_port)
    AWS_REGION   = var.region
    }, var.storage_enabled ? {
    APP_STORAGE    = "dynamodb"
    APP_TABLE_NAME = data.aws_dynamodb_table.data[0].name
  } : {})

  # ALBのリスナーができてからサービスを作る（順序を守らないと作成エラーになる）
  depends_on = [module.alb]
}
