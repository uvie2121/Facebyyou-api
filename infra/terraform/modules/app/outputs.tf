output "alb_dns_name" {
  description = "Point domain_name here (CNAME/alias) if Route53 is not managed by Terraform."
  value       = aws_lb.api.dns_name
}

output "alb_arn_suffix" {
  value = aws_lb.api.arn_suffix
}

output "target_group_arn_suffix" {
  value = aws_lb_target_group.api.arn_suffix
}

output "asg_name" {
  value = aws_autoscaling_group.api.name
}

output "ecr_repository_url" {
  value = aws_ecr_repository.api.repository_url
}

output "ecr_repository_arn" {
  value = aws_ecr_repository.api.arn
}

output "image_tag_parameter_arn" {
  value = aws_ssm_parameter.image_tag.arn
}

output "service_tag" {
  value = local.service_tag
}

output "api_log_group" {
  value = aws_cloudwatch_log_group.api.name
}

output "app_secret_arn" {
  value = aws_secretsmanager_secret.app.arn
}

output "firebase_secret_arn" {
  value = aws_secretsmanager_secret.firebase.arn
}

output "certificate_validation_records" {
  description = "Create these DNS records when route53_zone_id is not set."
  value = [for o in flatten(aws_acm_certificate.api[*].domain_validation_options) : {
    name  = o.resource_record_name
    type  = o.resource_record_type
    value = o.resource_record_value
  }]
}
