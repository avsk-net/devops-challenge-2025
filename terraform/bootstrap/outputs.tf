output "state_bucket" {
  value       = aws_s3_bucket.state.id
  description = "Use as the bucket in terraform/environments/backends/*.hcl."
}

output "deploy_role_arn" {
  value       = aws_iam_role.deploy.arn
  description = "Set as the AWS_DEPLOY_ROLE_ARN variable on the GitHub production environment."
}
