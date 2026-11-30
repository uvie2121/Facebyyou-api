# Offline plan test with a mocked AWS provider: evaluates every expression,
# module wiring and the user_data template without AWS credentials.
#   terraform init -backend=false && terraform test

mock_provider "aws" {
  mock_data "aws_availability_zones" {
    defaults = { names = ["us-east-1a", "us-east-1b", "us-east-1c"] }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "708761843741" }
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


# Imported resources (imports.tf) cannot be read from a mock provider.
override_resource {
  target = module.data.aws_s3_bucket.uploads
}

override_resource {
  target = module.data.aws_s3_bucket_public_access_block.uploads
}

override_resource {
  target = module.data.aws_s3_bucket_server_side_encryption_configuration.uploads
}

override_resource {
  target = module.data.aws_s3_bucket_versioning.uploads
}

override_resource {
  target = module.data.aws_s3_bucket_lifecycle_configuration.uploads
}

override_resource {
  target = module.data.aws_s3_bucket_cors_configuration.uploads
}

override_resource {
  target = module.data.aws_dynamodb_table.this["users"]
}

override_resource {
  target = module.data.aws_dynamodb_table.this["analyses"]
}

override_resource {
  target = module.app.aws_secretsmanager_secret.app
}

override_resource {
  target = module.app.aws_cloudwatch_log_group.api
}

run "plan_dev" {
  command = plan

  assert {
    condition     = length(module.data.table_names) == 7
    error_message = "expected 7 DynamoDB tables"
  }

  assert {
    condition     = module.data.table_names["admin-users"] == "facebyyou-admin-users-dev"
    error_message = "table names must match app/core/config.py defaults"
  }
}

run "plan_dev_with_https" {
  command = plan

  variables {
    domain_name = "api-dev.example.com"
  }

  assert {
    condition     = startswith(output.api_url, "https://")
    error_message = "with a domain, the API must be served over HTTPS"
  }
}
