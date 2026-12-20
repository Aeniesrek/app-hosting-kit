# 安全装置のテスト（terraform test）。
# mock_provider ＝ モックの AWS プロバイダー。実際の AWS には接続せず、課金も発生しない。
# 「既存アプリの名前（aws-calc）や不正な名前を指定したら、AWS に触る前に止まる」ことを確かめる。

mock_provider "aws" {
  # モックが返す値。AZ が2つ以上ないとサブネットの plan ができないため指定する。
  mock_data "aws_availability_zones" {
    defaults = {
      names = ["ap-northeast-1a", "ap-northeast-1c", "ap-northeast-1d"]
    }
  }
  # IAM ロールは ARN の形式が正しくないと plan できないため指定する。
  mock_data "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::123456789012:role/mock"
    }
  }
}

variables {
  image_tag         = "test"
  reserved_projects = ["aws-calc", "calculator"] # デプロイワークフローが「他のアプリの名前」として渡す想定
}

# 正しい名前なら、計画（plan）まで進めること。
run "accepts_new_project_name" {
  command = plan
  variables {
    project = "breakout"
  }
}

# 電卓の名前は使えないこと（電卓の環境を上書きする事故の防止）。
run "rejects_reserved_project_name" {
  command = plan
  variables {
    project = "aws-calc"
  }
  expect_failures = [var.project]
}

# 大文字や記号を含む名前は使えないこと。
run "rejects_invalid_project_name" {
  command = plan
  variables {
    project = "Breakout_App"
  }
  expect_failures = [var.project]
}

# storage_enabled = false（app.yaml の storage.enabled: false）でも plan できること。
run "works_without_storage" {
  command = plan
  variables {
    project         = "hello"
    storage_enabled = false
  }
  assert {
    condition     = length(data.aws_dynamodb_table.data) == 0
    error_message = "storage_enabled=false なのに DynamoDB テーブルを参照している"
  }
}
