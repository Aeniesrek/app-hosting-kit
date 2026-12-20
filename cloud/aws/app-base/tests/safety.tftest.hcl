# validation（安全チェック）のテスト（terraform test）。モックプロバイダーを使い、実際の AWS には接続しない。

mock_provider "aws" {
  # モックが返す値。ポリシードキュメントは正しい JSON でないと plan できないため指定する。
  mock_data "aws_iam_policy_document" {
    defaults = {
      json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}"
    }
  }
  mock_data "aws_caller_identity" {
    defaults = {
      account_id = "123456789012"
    }
  }
  mock_data "aws_iam_openid_connect_provider" {
    defaults = {
      arn = "arn:aws:iam::123456789012:oidc-provider/token.actions.githubusercontent.com"
    }
  }
}

variables {
  github_repo       = "example/app-breakout"
  alert_email       = "test@example.com"
  reserved_projects = ["aws-calc", "calculator"] # app_config.py が「他のアプリの名前」として渡す想定
}

# 未使用のアプリ名なら plan でき、夜間 destroy のプロジェクト名が <project>-nightly-destroy になること。
run "accepts_new_project_name" {
  command = plan
  variables {
    project = "breakout"
  }
  assert {
    condition     = aws_codebuild_project.nightly_destroy.name == "breakout-nightly-destroy"
    error_message = "夜間 destroy の名前が <project>-nightly-destroy になっていない"
  }
}

# 他のアプリが使っている名前は拒否する（取り違え防止）。
run "rejects_reserved_project_name" {
  command = plan
  variables {
    project = "aws-calc"
  }
  expect_failures = [var.project]
}

# storage_enabled = false（app.yaml の storage.enabled: false）なら、テーブルとテーブル用の権限を作成しない。
run "storage_can_be_disabled" {
  command = plan
  variables {
    project         = "hello"
    storage_enabled = false
  }
  assert {
    condition     = length(aws_dynamodb_table.data) == 0 && length(aws_iam_role_policy.ecs_task_dynamodb) == 0
    error_message = "storage_enabled = false なのにテーブルまたはテーブル用の権限が作成される"
  }
}
