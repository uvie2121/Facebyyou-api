# Environment composition. envs/dev/main.tf and envs/prod/main.tf are kept
# identical; environments differ only in terraform.tfvars (and dev's imports.tf).
# CI checks that the two files do not drift (see .github/workflows/ci.yml).

locals {
  name_prefix = "facebyyou"
  name        = "${local.name_prefix}-${var.environment}"
}

module "network" {
  source = "../../modules/network"

  name               = local.name
  cidr_block         = var.vpc_cidr
  az_count           = 2
  enable_nat_gateway = var.enable_nat_gateway
  single_nat_gateway = var.single_nat_gateway
  enable_flow_logs   = var.enable_flow_logs
  log_retention_days = var.log_retention_days
}

module "data" {
  source = "../../modules/data"

  name_prefix            = local.name_prefix
  environment            = var.environment
  deletion_protection    = var.deletion_protection
  upload_expiration_days = var.upload_expiration_days
  cors_allowed_origins   = var.s3_cors_allowed_origins
}

module "app" {
  source = "../../modules/app"

  name_prefix        = local.name_prefix
  environment        = var.environment
  vpc_id             = module.network.vpc_id
  public_subnet_ids  = module.network.public_subnet_ids
  private_subnet_ids = module.network.private_subnet_ids

  instances_in_public_subnets = !var.enable_nat_gateway
  use_spot                    = var.use_spot
  spot_instance_types         = var.spot_instance_types

  instance_type        = var.instance_type
  asg_min_size         = var.asg_min_size
  asg_max_size         = var.asg_max_size
  asg_desired_capacity = var.asg_min_size
  detailed_monitoring  = var.detailed_monitoring

  domain_name             = var.domain_name
  route53_zone_id         = var.route53_zone_id
  alb_deletion_protection = var.deletion_protection

  table_names        = module.data.table_names
  table_arns         = module.data.table_arns
  uploads_bucket     = module.data.uploads_bucket
  uploads_bucket_arn = module.data.uploads_bucket_arn

  app_config                  = var.app_config
  app_secret_name             = var.app_secret_name
  secret_recovery_window_days = var.deletion_protection ? 30 : 7
  log_retention_days          = var.log_retention_days
}

module "monitoring" {
  source = "../../modules/monitoring"

  name                    = local.name
  environment             = var.environment
  alarm_email             = var.alarm_email
  alb_arn_suffix          = module.app.alb_arn_suffix
  target_group_arn_suffix = module.app.target_group_arn_suffix
  asg_name                = module.app.asg_name
  asg_min_size            = var.asg_min_size
  table_names             = module.data.table_names
  api_log_group           = module.app.api_log_group
}

module "github_deploy" {
  source = "../../modules/github_deploy"

  name                          = local.name
  environment                   = var.environment
  github_repo                   = var.github_repo
  github_environment            = var.github_deploy_environment
  allow_main_branch             = var.github_allow_main_branch
  ecr_repository_arn            = module.app.ecr_repository_arn
  image_tag_parameter_arn       = module.app.image_tag_parameter_arn
  service_tag                   = module.app.service_tag
  sns_topic_arn                 = module.monitoring.sns_topic_arn
  ecr_pull_trusted_environments = var.ecr_pull_trusted_environments
}
