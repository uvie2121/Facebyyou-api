# Offline plan test with a mocked AWS provider (see envs/dev/tests).
#   terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b", "us-east-1c"] }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "111111111111" }
  }
  mock_data "aws_region" {
    defaults = { name = "us-east-1" }
  }
  mock_data "aws_ssm_parameter" {
    defaults = { value = "ami-0123456789abcdef0" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
}

# The committed tfvars still hold REPLACE_ME placeholders: they must be rejected.
run "placeholders_are_rejected" {
  command = plan

  expect_failures = [
    var.aws_account_id,
    var.domain_name,
    var.s3_cors_allowed_origins,
    var.app_config,
  ]
}

run "plan_prod" {
  command = plan

  variables {
    aws_account_id          = "111111111111"
    domain_name             = "api.example.com"
    s3_cors_allowed_origins = ["https://admin.example.com"]
    app_config = {
      BACKEND_CORS_ORIGINS = "https://admin.example.com"
    }
    alarm_email = "ops@example.com"
  }

  assert {
    condition     = length(module.data.table_names) == 7
    error_message = "expected 7 DynamoDB tables"
  }

  assert {
    condition     = module.data.table_names["users"] == "facebyyou-users-prod"
    error_message = "prod tables must be suffixed -prod"
  }
}

run "spot_is_rejected_in_prod" {
  command = plan

  variables {
    aws_account_id          = "111111111111"
    domain_name             = "api.example.com"
    s3_cors_allowed_origins = ["https://admin.example.com"]
    app_config              = { BACKEND_CORS_ORIGINS = "https://admin.example.com" }
    use_spot                = true
  }

  expect_failures = [var.use_spot]
}
