# terraform test。モックプロバイダーを使い、実際の AWS には接続しない。

mock_provider "aws" {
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
}

variables {
  github_repo       = "example/app-hello"
  reserved_projects = ["aws-calc"]
}

run "defaults" {
  command = plan
  variables {
    project          = "hello"
    response_headers = { "Cross-Origin-Opener-Policy" = "same-origin" }
  }
  assert {
    condition     = aws_s3_bucket.site.bucket == "hello-site-123456789012"
    error_message = "配信用バケットの名前が <project>-site-<アカウントID> になっていない"
  }
  assert {
    condition     = aws_cloudfront_distribution.site.default_cache_behavior[0].viewer_protocol_policy == "redirect-to-https"
    error_message = "HTTP が HTTPS にリダイレクトされない"
  }
  assert {
    condition     = aws_s3_bucket_public_access_block.site.restrict_public_buckets && aws_s3_bucket_public_access_block.site.block_public_policy
    error_message = "配信用バケットが直接公開される可能性がある"
  }
  assert {
    condition     = length(aws_scheduler_schedule.nightly_stop) == 0 && length(aws_iam_role.nightly_stop) == 0
    error_message = "nightly_stop_enabled = false なのに夜間停止のリソースが作成される"
  }
}

run "headers_are_optional" {
  command = plan
  variables {
    project = "hello"
  }
}

run "nightly_stop_can_be_enabled" {
  command = plan
  variables {
    project              = "hello"
    nightly_stop_enabled = true
  }
  assert {
    condition     = length(aws_scheduler_schedule.nightly_stop) == 2
    error_message = "夜間停止のスケジュールが作成されない"
  }
}

run "rejects_reserved_project_name" {
  command = plan
  variables {
    project = "aws-calc"
  }
  expect_failures = [var.project]
}
