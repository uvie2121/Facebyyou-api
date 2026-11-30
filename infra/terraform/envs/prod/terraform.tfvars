# Production environment (its own AWS account). No secrets here: secret values
# live in Secrets Manager and are set out-of-band. Every REPLACE_ME must be
# filled in before the first plan (variable validation enforces it).

aws_account_id = "REPLACE_ME"
aws_region     = "us-east-1"
environment    = "prod"

# Network: one NAT gateway per AZ so an AZ outage does not cut egress.
vpc_cidr           = "10.30.0.0/16"
enable_nat_gateway = true
single_nat_gateway = false
enable_flow_logs   = true

# Compute: at least two instances across two AZs; scales on CPU.
instance_type       = "t3.large"
use_spot            = false
asg_min_size        = 2
asg_max_size        = 6
detailed_monitoring = true

domain_name     = "api.REPLACE_ME.com"
route53_zone_id = null

# Data: deletion protection on tables and ALB, 30-day secret recovery.
deletion_protection = true
# Native mobile apps do not send an Origin header, so S3 CORS only matters for
# browser clients (e.g. an admin web app). List exact origins.
s3_cors_allowed_origins = ["https://REPLACE_ME.example.com"]
log_retention_days      = 90

app_config = {
  BACKEND_CORS_ORIGINS = "https://REPLACE_ME.example.com"
  LLM_MODEL_NAME       = "qwen2.5:latest"
}

alarm_email = "REPLACE_ME@example.com"

# CI/CD: only jobs in the protected `production` GitHub environment can deploy.
github_deploy_environment     = "production"
github_allow_main_branch      = false
ecr_pull_trusted_environments = []
