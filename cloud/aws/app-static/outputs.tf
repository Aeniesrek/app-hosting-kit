# GitHub Environment（aws-prod）に登録する値（docs/setup-aws.md）

output "tf_state_bucket" {
  value = aws_s3_bucket.tfstate.bucket
}

output "github_deploy_role_arn" {
  description = "Secret AWS_ROLE_ARN"
  value       = aws_iam_role.github_deploy.arn
}

output "site_bucket" {
  description = "Secret SITE_BUCKET"
  value       = aws_s3_bucket.site.bucket
}

output "distribution_id" {
  description = "Variable DISTRIBUTION_ID"
  value       = aws_cloudfront_distribution.site.id
}

output "app_url" {
  description = "Variable APP_URL"
  value       = "https://${aws_cloudfront_distribution.site.domain_name}"
}
