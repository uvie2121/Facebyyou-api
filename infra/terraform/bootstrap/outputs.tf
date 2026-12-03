output "state_bucket" {
  description = "Terraform state bucket for this account (put it in envs/<env>/backend.hcl)."
  value       = aws_s3_bucket.state.bucket
}

output "github_oidc_provider_arn" {
  value = aws_iam_openid_connect_provider.github.arn
}

output "tf_plan_role_arn" {
  description = "Set as GitHub repo variable <ENV>_TF_PLAN_ROLE_ARN."
  value       = aws_iam_role.plan.arn
}

output "tf_apply_role_arn" {
  description = "Set as GitHub environment variable TF_APPLY_ROLE_ARN."
  value       = aws_iam_role.apply.arn
}
