output "tf_state_bucket" {
  description = "この層の tfstate バケット（init の -backend-config=\"bucket=...\" に使う）"
  value       = aws_s3_bucket.tfstate.bucket
}

output "github_oidc_provider_arn" {
  description = "GitHub OIDC プロバイダーの ARN。各アプリの app-base は URL で参照する"
  value       = aws_iam_openid_connect_provider.github.arn
}
