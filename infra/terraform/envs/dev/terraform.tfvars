# Dev / testing environment (AWS account 708761843741). No secrets here:
# secret values live in Secrets Manager and are set out-of-band.

aws_account_id = "708761843741"
aws_region     = "us-east-1"
environment    = "dev"

# Network: no NAT gateway (saves ~$33/month). Instances get a public IP in the
# public subnets; the security group still only admits traffic from the ALB.
vpc_cidr           = "10.20.0.0/16"
enable_nat_gateway = false
single_nat_gateway = true
enable_flow_logs   = false

# Compute: MediaPipe + 2 uvicorn workers need ~3 GB; t3.medium has 4 GB.
instance_type       = "t3.medium"
use_spot            = true # ~70% cheaper; an interrupted instance is replaced automatically
spot_instance_types = ["t3a.medium", "t2.medium"]
asg_min_size        = 1
asg_max_size        = 2
detailed_monitoring = false

# Ingress: no domain yet, so dev is plain HTTP on the load balancer address
# (output api_url). To enable HTTPS, set a hostname; if its Route53 zone is in
# this account, also set route53_zone_id.
domain_name     = null
route53_zone_id = null

# Data
deletion_protection     = false
s3_cors_allowed_origins = ["*"]
log_retention_days      = 14

# The dev secret already exists from the previous stack; it is imported (imports.tf).
app_secret_name = "facebyyou-dev-app-config"

app_config = {
  BACKEND_CORS_ORIGINS = "*"
  # Hosted AI model (NVIDIA API; URL + key are in the app secret). Switching
  # to Qwen or another model = change this + the URL/key; no code change.
  LLM_MODEL_NAME = "nvidia/nemotron-3.5-lightning-30b-a3b"
}

alarm_email = null # e.g. "devops@example.com"

# CI/CD: dev deploys from the `dev` GitHub environment; main-branch build jobs
# push images here; the production job may pull images here to promote them.
github_deploy_environment     = "dev"
github_allow_main_branch      = true
ecr_pull_trusted_environments = ["production"]
