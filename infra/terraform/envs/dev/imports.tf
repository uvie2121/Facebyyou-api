# Bring the pre-existing dev resources (created by the previous flat Terraform
# stack, whose state is not in this repo) under this state without recreating
# them. Data-bearing resources only; the old EC2 instance, security group, IAM
# role/profile and deploy role are replaced and then removed by hand
# (docs/DEVOPS.md, "Cut over the existing dev environment").
#
# Gate before the first apply: `terraform plan` must show these as imports
# with NO destroy/replace. Remove this file after the first successful apply.

# --- Uploads bucket and its sub-resources --------------------------------- #
import {
  to = module.data.aws_s3_bucket.uploads
  id = "facebyyou-uploads-dev"
}

import {
  to = module.data.aws_s3_bucket_public_access_block.uploads
  id = "facebyyou-uploads-dev"
}

import {
  to = module.data.aws_s3_bucket_server_side_encryption_configuration.uploads
  id = "facebyyou-uploads-dev"
}

import {
  to = module.data.aws_s3_bucket_versioning.uploads
  id = "facebyyou-uploads-dev"
}

import {
  to = module.data.aws_s3_bucket_lifecycle_configuration.uploads
  id = "facebyyou-uploads-dev"
}

import {
  to = module.data.aws_s3_bucket_cors_configuration.uploads
  id = "facebyyou-uploads-dev"
}

# --- DynamoDB tables -------------------------------------------------------- #
# users and analyses were created by the previous Terraform stack.
import {
  to = module.data.aws_dynamodb_table.this["users"]
  id = "facebyyou-users-dev"
}

import {
  to = module.data.aws_dynamodb_table.this["analyses"]
  id = "facebyyou-analyses-dev"
}

# The other five tables were never in Terraform. If they exist in the account
# (check: aws dynamodb list-tables), uncomment the matching blocks so their data
# is kept; otherwise leave them commented and Terraform creates them.
#
# import {
#   to = module.data.aws_dynamodb_table.this["sessions"]
#   id = "facebyyou-sessions-dev"
# }
# import {
#   to = module.data.aws_dynamodb_table.this["images"]
#   id = "facebyyou-images-dev"
# }
# import {
#   to = module.data.aws_dynamodb_table.this["analytics"]
#   id = "facebyyou-analytics-dev"
# }
# import {
#   to = module.data.aws_dynamodb_table.this["audit-logs"]
#   id = "facebyyou-audit-logs-dev"
# }
# import {
#   to = module.data.aws_dynamodb_table.this["admin-users"]
#   id = "facebyyou-admin-users-dev"
# }

# --- App secret and API log group ------------------------------------------ #
import {
  to = module.app.aws_secretsmanager_secret.app
  id = "arn:aws:secretsmanager:us-east-1:708761843741:secret:facebyyou-dev-app-config-6GWtQ1"
}

import {
  to = module.app.aws_cloudwatch_log_group.api
  id = "/facebyyou/dev/api"
}
