data "aws_caller_identity" "current" {}
data "aws_region" "current" {}

locals {
  name         = "${var.name_prefix}-${var.environment}"
  account_id   = data.aws_caller_identity.current.account_id
  region       = data.aws_region.current.name
  param_prefix = "/${var.name_prefix}/${var.environment}"
  repo_root    = "${path.module}/../../../.."

  # Tag used by SSM Run Command (deploys) and IAM conditions to target this fleet.
  service_tag = "${var.name_prefix}-api"
}
