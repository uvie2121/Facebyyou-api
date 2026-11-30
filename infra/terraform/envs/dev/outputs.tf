# Shared by envs/dev and envs/prod (kept identical).

output "api_url" {
  value = var.domain_name == null ? "http://${module.app.alb_dns_name}" : "https://${var.domain_name}"
}

output "alb_dns_name" {
  description = "Alias/CNAME target for domain_name when Route53 is not managed here."
  value       = module.app.alb_dns_name
}

output "certificate_validation_records" {
  value = module.app.certificate_validation_records
}

output "ecr_repository_url" {
  description = "GitHub environment variable ECR_REPOSITORY_URI."
  value       = module.app.ecr_repository_url
}

output "deploy_role_arn" {
  description = "GitHub environment variable AWS_DEPLOY_ROLE_ARN."
  value       = module.github_deploy.deploy_role_arn
}

output "ecr_pull_role_arn" {
  description = "dev only: GitHub repo variable DEV_ECR_PULL_ROLE_ARN (used to promote images to prod)."
  value       = module.github_deploy.ecr_pull_role_arn
}

output "alarm_topic_arn" {
  description = "GitHub environment variable SNS_TOPIC_ARN."
  value       = module.monitoring.sns_topic_arn
}

output "app_secret_arn" {
  value = module.app.app_secret_arn
}

output "firebase_secret_arn" {
  value = module.app.firebase_secret_arn
}

output "asg_name" {
  value = module.app.asg_name
}

output "dashboard" {
  value = "https://${var.aws_region}.console.aws.amazon.com/cloudwatch/home?region=${var.aws_region}#dashboards:name=${module.monitoring.dashboard_name}"
}

output "table_names" {
  value = module.data.table_names
}
