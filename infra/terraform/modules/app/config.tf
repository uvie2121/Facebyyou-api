# Runtime configuration, secrets and log groups.
#
# - Non-secret settings: SSM parameters under /<prefix>/<env>/config/<KEY>.
# - Secrets: two Secrets Manager secrets created EMPTY. Terraform never sees
#   their values (nothing sensitive enters state); operators set them with
#   `aws secretsmanager put-secret-value` (docs/DEVOPS.md).
# - /<prefix>/<env>/image_tag: last known good release. Written by the deploy
#   pipeline, read by new instances at boot.
#
# facebyyou-deploy renders parameters + app secret into the container env file;
# secret keys win on collision.

locals {
  table_env_keys = {
    users         = "DYNAMODB_USERS_TABLE"
    analyses      = "DYNAMODB_ANALYSES_TABLE"
    sessions      = "DYNAMODB_SESSIONS_TABLE"
    images        = "DYNAMODB_IMAGES_TABLE"
    analytics     = "DYNAMODB_ANALYTICS_TABLE"
    "audit-logs"  = "DYNAMODB_AUDIT_TABLE"
    "admin-users" = "DYNAMODB_ADMIN_TABLE"
  }

  app_config = merge(
    {
      ENVIRONMENT      = var.environment
      DEBUG            = "false"
      LOG_LEVEL        = "INFO"
      AWS_REGION       = local.region
      S3_UPLOAD_BUCKET = var.uploads_bucket
    },
    { for k, env_key in local.table_env_keys : env_key => var.table_names[k] },
    var.app_config,
  )
}

resource "aws_ssm_parameter" "config" {
  for_each = local.app_config

  name  = "${local.param_prefix}/config/${each.key}"
  type  = "String"
  value = each.value
}

resource "aws_ssm_parameter" "image_tag" {
  name        = "${local.param_prefix}/image_tag"
  description = "Last known good API image tag (managed by the deploy pipeline)."
  type        = "String"
  value       = "none"

  lifecycle {
    ignore_changes = [value]
  }
}

resource "aws_secretsmanager_secret" "app" {
  name                    = coalesce(var.app_secret_name, "${local.name}/app-secrets")
  description             = "FaceByYou API secrets (JSON object of KEY: value): JWT_SECRET, LLM_API_URL, LLM_API_KEY, FIREBASE_WEB_API_KEY, MIXPANEL_PROJECT_TOKEN."
  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret" "firebase" {
  name                    = "${local.name}/firebase-admin"
  description             = "Firebase Admin service-account JSON, mounted read-only into the API container."
  recovery_window_in_days = var.secret_recovery_window_days
}

# --- Logs --------------------------------------------------------------------- #
resource "aws_cloudwatch_log_group" "api" {
  name              = "/${var.name_prefix}/${var.environment}/api"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "nginx" {
  name              = "/${var.name_prefix}/${var.environment}/nginx"
  retention_in_days = var.log_retention_days
}

resource "aws_cloudwatch_log_group" "system" {
  name              = "/${var.name_prefix}/${var.environment}/system"
  retention_in_days = var.log_retention_days
}

# CloudWatch agent config, fetched by instances at boot. The managed
# CloudWatchAgentServerPolicy can read parameters named AmazonCloudWatch-*.
resource "aws_ssm_parameter" "cw_agent" {
  name = "AmazonCloudWatch-${local.name}"
  type = "String"
  value = jsonencode({
    agent = { metrics_collection_interval = 60 }
    metrics = {
      namespace = "CWAgent"
      append_dimensions = {
        AutoScalingGroupName = "$${aws:AutoScalingGroupName}"
        InstanceId           = "$${aws:InstanceId}"
      }
      aggregation_dimensions = [["AutoScalingGroupName"]]
      metrics_collected = {
        mem  = { measurement = ["mem_used_percent"] }
        disk = { measurement = ["used_percent"], resources = ["/"] }
      }
    }
    logs = {
      logs_collected = {
        files = {
          collect_list = [
            {
              file_path       = "/var/log/nginx/access.log"
              log_group_name  = aws_cloudwatch_log_group.nginx.name
              log_stream_name = "{instance_id}/access"
            },
            {
              file_path       = "/var/log/nginx/error.log"
              log_group_name  = aws_cloudwatch_log_group.nginx.name
              log_stream_name = "{instance_id}/error"
            },
            {
              file_path       = "/var/log/facebyyou-bootstrap.log"
              log_group_name  = aws_cloudwatch_log_group.system.name
              log_stream_name = "{instance_id}/bootstrap"
            },
            {
              file_path       = "/var/log/messages"
              log_group_name  = aws_cloudwatch_log_group.system.name
              log_stream_name = "{instance_id}/messages"
            },
          ]
        }
      }
    }
  })
}
