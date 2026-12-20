# apply の最後に表示される値。terraform output でいつでも見られる。

output "tf_state_bucket" {
  description = "GitHubのRepository variable TF_STATE_BUCKET に設定する"
  value       = aws_s3_bucket.tfstate.bucket
}

output "github_deploy_role_arn" {
  description = "GitHubのRepository variable AWS_ROLE_ARN に設定する"
  value       = aws_iam_role.github_deploy.arn
}

output "github_plan_role_arn" {
  description = "GitHubのRepository variable AWS_PLAN_ROLE_ARN に設定する（PRでのplan表示用）"
  value       = aws_iam_role.github_plan.arn
}

output "ecr_repository_url" {
  value = aws_ecr_repository.app.repository_url
}

output "data_tables" {
  description = "アプリのデータ用テーブル（prod 層がコンテナの環境変数 APP_TABLE_NAME に渡す）"
  value       = { for k, t in aws_dynamodb_table.data : k => t.name }
}

output "project" {
  description = "GitHubのRepository variable PROJECT に設定する"
  value       = var.project
}

output "log_groups" {
  value = { for k, g in aws_cloudwatch_log_group.app : k => g.name }
}

output "nightly_destroy_project" {
  description = "夜間 destroy の CodeBuild プロジェクト名（手動で試すとき: aws codebuild start-build --project-name <この値>）"
  value       = aws_codebuild_project.nightly_destroy.name
}
